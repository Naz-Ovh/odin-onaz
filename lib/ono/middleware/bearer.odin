package middleware


import "core:crypto"
import "core:mem"
import "core:strings"

// Bearer configures token authentication against tokens or check, taken from from (default: the
// Authorization header with scheme Bearer). Fails: 401 when missing or wrong, 400 when malformed,
// 500 on arena failure. A wrong setting becomes an app_error at start. See: Basic, Jwt
Bearer :: struct {
	tokens: []string, // Accepted tokens. Empty needs check. An empty token is an app_error.
	from:   Token_From, // Where the token comes from. Zero value: Authorization header, scheme "Bearer".
	check:  proc(r: ^Request, token: string) -> bool, // Also accepts a token it approves. Nil uses tokens only.
	realm:  string, // Challenge realm. Empty sends no realm. Wrong characters or over 256 bytes: app_error.
	skip:   Skip, // Passes the request on when true. Nil never skips.
}

@(private)
Bearer_Data :: struct {
	from:         Token_From,
	tokens:       [][32]u8,
	short_tokens: [][33]u8,
	short:        bool,
	token_width:  int,
	check:        proc(r: ^Request, token: string) -> bool,
	skip:         Skip,
	missing:      Static_Header,
	invalid:      Static_Header,
	malformed:    Static_Header,
}

// bearer_prepare validates sources and prepares the fixed challenges and token digests.
@(require_results)
bearer_prepare :: proc(cfg: Bearer, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Bearer_Data)
	if d == nil {
		return p
	}
	f, problem := token_from_check(cfg.from)
	if len(problem) > 0 {
		return Prepared{problem = problem}
	}
	for ch in transmute([]u8)cfg.realm {
		if ch < 0x20 || ch >= 0x7f || ch == '"' || ch == '\\' {
			return Prepared{problem = "invalid Bearer realm"}
		}
	}
	if len(cfg.realm) > 256 {
		return Prepared{problem = "Bearer realm is too long"}
	}
	if len(cfg.tokens) == 0 && cfg.check == nil {
		return Prepared{problem = "Bearer needs tokens or check"}
	}
	base := "Bearer"
	if len(cfg.realm) > 0 {
		err: mem.Allocator_Error
		base, err = strings.concatenate({"Bearer realm=\"", cfg.realm, "\""}, env.allocator)
		if err != nil {
			return Prepared{problem = "out of memory"}
		}
	}
	separator := " " if len(cfg.realm) == 0 else ", "
	invalid, err := strings.concatenate({base, separator, "error=\"invalid_token\""}, env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	malformed: string
	malformed, err = strings.concatenate({base, separator, "error=\"invalid_request\""}, env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	ok: bool
	d.missing, ok = static_header("WWW-Authenticate", base, env.allocator)
	if !ok {
		return Prepared{problem = "invalid challenge or out of memory"}
	}
	d.invalid, ok = static_header("WWW-Authenticate", invalid, env.allocator)
	if !ok {
		return Prepared{problem = "invalid challenge or out of memory"}
	}
	d.malformed, ok = static_header("WWW-Authenticate", malformed, env.allocator)
	if !ok {
		return Prepared{problem = "invalid challenge or out of memory"}
	}
	d.short = true
	for token in cfg.tokens {
		if len(token) == 0 { return Prepared{problem = "an accepted token is empty"} }
		if len(token) > 32 { d.short = false }
	}
	if d.short {
		d.short_tokens, err = make([][33]u8, len(cfg.tokens), env.allocator)
		if err != nil { return Prepared{problem = "out of memory"} }
		d.token_width = 1
		for token, i in cfg.tokens {
			d.short_tokens[i][0] = u8(len(token))
			copy(d.short_tokens[i][1:], token)
			d.token_width = max(d.token_width, len(token) + 1)
		}
	} else {
		d.tokens, err = make([][32]u8, len(cfg.tokens), env.allocator)
		if err != nil { return Prepared{problem = "out of memory"} }
		for token, i in cfg.tokens { d.tokens[i] = basic_digest(token) }
	}
	kept, from_ok := token_from_clone(f, env.allocator)
	if !from_ok {
		return Prepared{problem = "out of memory"}
	}
	d.from, d.check, d.skip = kept, cfg.check, cfg.skip
	return Prepared{data = d}
}

// bearer_matches compares a token against the list in constant time, short or hashed.
@(private, require_results)
bearer_matches :: #force_inline proc(d: ^Bearer_Data, r: ^Request, token: string) -> bool {
	matched := 0
	if d.short {
		token_buf: [33]u8
		token_buf[0] = u8(len(token)) if len(token) <= 32 else 255
		if len(token) <= 32 { copy(token_buf[1:], token) }
		for &accepted in d.short_tokens {
			matched |= crypto.compare_constant_time(token_buf[:d.token_width], accepted[:d.token_width])
		}
	} else {
		digest := basic_digest(token)
		for &accepted in d.tokens {
			matched |= crypto.compare_constant_time(digest[:], accepted[:])
		}
	}
	if d.check != nil && d.check(r, token) {
		matched = 1
	}
	return matched != 0
}

// bearer_run obtains one token and distinguishes missing, malformed and invalid credentials.
bearer_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Bearer_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	token, state := token_read(c, d.from)
	if state != .Ok {
		switch state {
		case .None:
			_ = header_static(c, d.missing)
			return Http_Error{status = 401, message = "Unauthorized"}
		case .Malformed:
			_ = header_static(c, d.malformed)
			return Http_Error{status = 400, message = "Malformed token"}
		case .Out_Of_Memory:
			return Http_Error{status = 500, message = "out of memory"}
		case .Ok:
		}
	}
	if !bearer_matches(d, c, token) {
		_ = header_static(c, d.invalid)
		return Http_Error{status = 401, message = "Unauthorized"}
	}
	return next(c)
}
