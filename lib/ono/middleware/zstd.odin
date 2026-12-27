package middleware

// Zstd configures the response compression middleware. The zero value compresses a Body of at
// least 256 bytes, at the zstd default level, for a client that accepts zstd.
Zstd :: struct {
	skip:        Skip, // Skips compression for a request when true. Nil never skips.
	min_bytes:   int, // Smallest body to compress, in bytes. 0 = 256.
	level:       int, // zstd level. 0 = the zstd package default level.
	app_options: bool, // Internal setting of the zstd constant: take the settings from App_Options.zstd.
}


import compress "onaz:compress/zstd"

// ZSTD_MIN_BYTES is the smallest body Zstd compresses when min_bytes is 0.
ZSTD_MIN_BYTES :: 256

// Zstd_Data is the prepared state of the compression middleware.
@(private)
Zstd_Data :: struct {
	skip:      Skip,
	min_bytes: int,
	level:     int,
	encoding:  Static_Header,
}

// zstd_prepare fills the defaults and builds the Content-Encoding header.
zstd_prepare :: proc(cfg: Zstd, env: ^Prepare_Env) -> Prepared {
	cfg := cfg
	if cfg.app_options {
		cfg = (cast(^Zstd)env.zstd_options)^
		cfg.app_options = false
	}
	d, p := prepared_new(env, Zstd_Data)
	if d == nil {
		return p
	}
	d.skip = cfg.skip
	d.min_bytes = cfg.min_bytes if cfg.min_bytes > 0 else ZSTD_MIN_BYTES
	d.level = cfg.level if cfg.level != 0 else compress.DEFAULT_LEVEL
	ok: bool
	if d.encoding, ok = static_header("Content-Encoding", "zstd", env.allocator); !ok {
		return Prepared{problem = "out of memory"}
	}
	return Prepared{data = d}
}

// zstd_run sets the compression hook only for a client that accepts zstd, so other requests pay nothing.
zstd_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Zstd_Data)(data)
	if (d.skip == nil || !d.skip(c)) && accepts_zstd(req_header(c, "Accept-Encoding")) {
		_ = on_answer(c, zstd_answer, d)
	}
	return next(c)
}

// zstd_answer compresses the body of the final answer when that makes sense.
@(private)
zstd_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	d := (^Zstd_Data)(data)
	body, is_body := res.(Body)
	if !is_body || len(body.data) < d.min_bytes || body.status == 204 || body.status == 304 {
		return
	}
	if has_resp_header(r, "Content-Encoding") {
		return
	}
	packed, zerr := compress.compress(body.data, d.level, false, r.arena)
	if zerr != .None || len(packed) >= len(body.data) {
		return
	}
	_ = header_static(r, d.encoding)
	add_vary(r, "Accept-Encoding")
	body.data = packed
	res^ = body
}

@(private)
accepts_zstd :: proc(encoding: string) -> bool {
	i := 0
	for i < len(encoding) {
		j := i
		for j < len(encoding) && encoding[j] != ',' {
			j += 1
		}
		token := trim_ows(encoding[i:j])
		if len(token) >= 4 && eq_ci_ascii(token[:4], "zstd") && zstd_token_ok(token[4:]) {
			return true
		}
		if j >= len(encoding) {
			break
		}
		i = j + 1
	}
	return false
}

// zstd_token_ok reads what follows the name in an Accept-Encoding entry: nothing, or parameters whose
// q value is not zero.
@(private)
zstd_token_ok :: proc(tail: string) -> bool {
	rest := trim_ows(tail)
	if len(rest) == 0 {
		return true
	}
	if rest[0] != ';' {
		return false
	}
	qpos := -1
	for k in 1 ..< len(rest) {
		if rest[k] == 'q' || rest[k] == 'Q' {
			qpos = k
			break
		}
	}
	if qpos < 0 {
		return true
	}
	rest = rest[qpos + 1:]
	for len(rest) > 0 && (rest[0] == ' ' || rest[0] == '=') {
		rest = rest[1:]
	}
	has_digit := false
	for k in 0 ..< len(rest) {
		ch := rest[k]
		if ch == ';' || ch == ' ' || ch == '\t' {
			break
		}
		if ch >= '0' && ch <= '9' {
			has_digit = true
			if ch != '0' {
				return true
			}
		}
	}
	return !has_digit
}

