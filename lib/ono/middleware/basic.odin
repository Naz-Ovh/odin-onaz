package middleware


import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/base64"
import "core:strings"

// Basic_User is one accepted login of Basic. The texts are copied at registration.
Basic_User :: struct {
	name:     string, // Accepted user name.
	password: string, // Its password, in clear only in this settings value.
}

// Basic configures HTTP Basic login. Pass it to use, group or a route call.
// Fails: requests without valid credentials answer 401 with a WWW-Authenticate challenge.
// Settings are checked once at registration; a wrong setting becomes an app_error at start.
// See: basic_user, Bearer
Basic :: struct {
	users: []Basic_User, // Accepted logins. Empty needs check.
	realm: string, // Challenge realm, quoted. Empty sends an empty realm. Wrong characters or over 256 bytes: app_error.
	check: proc(r: ^Request, name, password: string) -> bool, // Also accepts a login it approves. Nil uses users only.
	skip:  Skip, // Passes the request on when true. Nil never skips.
}

@(private)
Basic_Digest :: struct {
	name, password: [32]u8,
}

@(private)
Basic_Short_User :: struct {
	name: [33]u8,
	password: [33]u8,
}

@(private)
Basic_Data :: struct {
	users:     []Basic_Digest,
	short_users: []Basic_Short_User,
	short: bool,
	name_width: int,
	password_width: int,
	check:     proc(r: ^Request, name, password: string) -> bool,
	skip:      Skip,
	challenge: Static_Header,
}


// basic_user returns the authenticated name, or an empty string when there is none.

// basic_finish stores the identity for the rest of the chain, then restores the outer one.
@(private)
basic_finish :: #force_inline proc(c: ^$C, name: string, $next: proc(c: ^C) -> Res) -> Res {
	head, has := value(c, ^Basic_Identity)
	if !has || head == nil {
		created, err := new(Basic_Identity, c.arena)
		if err != nil || !set_value(c, created) {
			return Http_Error{status = 500, message = "cannot store identity"}
		}
		head = created
	}
	prev := head.top
	head.top = name
	res := next(c)
	if _, is_later := res.(Later); !is_later && !c._stream_open {
		head.top = prev
	}
	return res
}

// basic_digest makes fixed-size values for constant-time comparison.
basic_digest :: proc(s: string) -> (digest: [32]u8) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]u8)s)
	sha2.final(&ctx, digest[:])
	return
}

// basic_prepare validates the realm and prepares the challenge and user digests.
@(require_results)
basic_prepare :: proc(cfg: Basic, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Basic_Data)
	if d == nil {
		return p
	}
	for ch in transmute([]u8)cfg.realm {
		if ch < 0x20 || ch >= 0x7f || ch == '"' || ch == '\\' {
			return Prepared{problem = "invalid Basic realm"}
		}
	}
	if len(cfg.realm) > 256 {
		return Prepared{problem = "Basic realm is too long"}
	}
	if len(cfg.users) == 0 && cfg.check == nil {
		return Prepared{problem = "Basic needs users or check"}
	}
	challenge, err := strings.concatenate({"Basic realm=\"", cfg.realm, "\", charset=\"UTF-8\""}, env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	ok: bool
	d.challenge, ok = static_header("WWW-Authenticate", challenge, env.allocator)
	if !ok {
		return Prepared{problem = "invalid Basic challenge or out of memory"}
	}
	d.short = true
	for user in cfg.users {
		if len(user.name) > 32 || len(user.password) > 32 { d.short = false }
	}
	if d.short {
		d.short_users, err = make([]Basic_Short_User, len(cfg.users), env.allocator)
		if err != nil { return Prepared{problem = "out of memory"} }
		d.name_width, d.password_width = 1, 1
		for user, i in cfg.users {
			d.short_users[i].name[0] = u8(len(user.name))
			d.short_users[i].password[0] = u8(len(user.password))
			copy(d.short_users[i].name[1:], user.name)
			copy(d.short_users[i].password[1:], user.password)
			d.name_width = max(d.name_width, len(user.name) + 1)
			d.password_width = max(d.password_width, len(user.password) + 1)
		}
	} else {
		d.users, err = make([]Basic_Digest, len(cfg.users), env.allocator)
		if err != nil { return Prepared{problem = "out of memory"} }
		for user, i in cfg.users {
			d.users[i] = {basic_digest(user.name), basic_digest(user.password)}
		}
	}
	d.check, d.skip = cfg.check, cfg.skip
	return Prepared{data = d}
}

// basic_credentials decodes one Basic Authorization header into name and password.
@(private, require_results)
basic_credentials :: #force_inline proc(r: ^Request) -> (name, password: string, ok: bool) {
	token, tok_ok := parse_bearer_token(req_header(r, "Authorization"), "Basic")
	if !tok_ok || len(token) > 8192 {
		return "", "", false
	}
	decoded, err := base64.decode(token, allocator = r.arena, options = {.Strict})
	if err != nil {
		return "", "", false
	}
	colon := -1
	for ch, i in decoded {
		if ch < 0x20 || ch == 0x7f {
			return "", "", false
		}
		if ch == ':' && colon < 0 {
			colon = i
		}
	}
	if colon < 0 {
		return "", "", false
	}
	return string(decoded[:colon]), string(decoded[colon + 1:]), true
}

// basic_matches checks credentials against the list in constant time, short or hashed.
@(private, require_results)
basic_matches :: #force_inline proc(d: ^Basic_Data, r: ^Request, name, password: string) -> bool {
	matched := 0
	if d.short {
		name_buf, password_buf: [33]u8
		name_buf[0] = u8(len(name)) if len(name) <= 32 else 255
		password_buf[0] = u8(len(password)) if len(password) <= 32 else 255
		if len(name) <= 32 { copy(name_buf[1:], name) }
		if len(password) <= 32 { copy(password_buf[1:], password) }
		for &user in d.short_users {
			matched |= crypto.compare_constant_time(name_buf[:d.name_width], user.name[:d.name_width]) &
				crypto.compare_constant_time(password_buf[:d.password_width], user.password[:d.password_width])
		}
	} else {
		name_hash, password_hash := basic_digest(name), basic_digest(password)
		for &user in d.users {
			matched |= crypto.compare_constant_time(name_hash[:], user.name[:]) &
				crypto.compare_constant_time(password_hash[:], user.password[:])
		}
	}
	if d.check != nil && d.check(r, name, password) {
		matched = 1
	}
	return matched != 0
}

// basic_run decodes and checks credentials before entering the rest of the chain.
basic_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Basic_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	name, password, ok := basic_credentials(c)
	if !ok {
		_ = header_static(c, d.challenge)
		return Http_Error{status = 401, message = "Unauthorized"}
	}
	if !basic_matches(d, c, name, password) {
		_ = header_static(c, d.challenge)
		return Http_Error{status = 401, message = "Unauthorized"}
	}
	return basic_finish(c, name, next)
}
