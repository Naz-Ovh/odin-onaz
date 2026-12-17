package ono

import "core:strconv"
import "core:time"
import compress "onaz:compress/zstd"

CORS_ALLOW_METHODS :: "GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS"
CORS_ALLOW_HEADERS :: "Content-Type, Authorization"
CORS_DEFAULT_MAX_AGE :: "86400"
ZSTD_MIN_BYTES :: 256

@(private)
cors_resolve_origin :: proc(origin: string, cfg: Cors_Config) -> (allow: string, vary_origin: bool) {
	if len(cfg.allow_origins) == 0 {
		if !cfg.allow_credentials {
			return "*", false
		}
		return origin, true
	}
	for allowed in cfg.allow_origins {
		if allowed == "*" {
			if cfg.allow_credentials {
				return origin, true
			}
			return "*", false
		}
		if len(origin) > 0 && origin == allowed {
			return origin, true
		}
	}
	return "", true
}

// cors_with applies CORS headers using an explicit Cors_Config and answers
// OPTIONS preflight requests with 204.
cors_with :: proc(c: ^Ctx($S), cfg: Cors_Config) -> Res {
	if c == nil {
		return nil
	}
	origin := req_header(c, "Origin")
	allow_origin, vary_origin := cors_resolve_origin(origin, cfg)
	if vary_origin {
		append_vary(c, "Origin")
	}
	if len(allow_origin) > 0 {
		_ = header(c, "Access-Control-Allow-Origin", allow_origin)
		if cfg.allow_credentials {
			_ = header(c, "Access-Control-Allow-Credentials", "true")
		}
		methods := cfg.allow_methods if len(cfg.allow_methods) > 0 else CORS_ALLOW_METHODS
		headers := cfg.allow_headers if len(cfg.allow_headers) > 0 else CORS_ALLOW_HEADERS
		_ = header(c, "Access-Control-Allow-Methods", methods)
		_ = header(c, "Access-Control-Allow-Headers", headers)
		if len(cfg.expose_headers) > 0 {
			_ = header(c, "Access-Control-Expose-Headers", cfg.expose_headers)
		}
		if c.method == "OPTIONS" {
			if cfg.max_age == 0 {
				_ = header(c, "Access-Control-Max-Age", CORS_DEFAULT_MAX_AGE)
			} else if cfg.max_age > 0 {
				val := strconv.write_int(c._max_age_buf[:], i64(cfg.max_age), 10)
				_ = header(c, "Access-Control-Max-Age", val)
			}
			return empty(204)
		}
	} else if c.method == "OPTIONS" {
		return empty(204)
	}
	return next(c)
}

// cors_middleware adds CORS headers using App_Options.cors (wildcard default)
// and answers OPTIONS preflight requests.
cors_middleware :: proc(c: ^Ctx($S)) -> Res {
	cfg: Cors_Config
	if c != nil && c._root != nil {
		cfg = c._root.options.cors
	}
	return cors_with(c, cfg)
}

// cors is an alias for cors_middleware.
cors :: proc(c: ^Ctx($S)) -> Res {
	return cors_middleware(c)
}

// timing_middleware records elapsed handling time in microseconds.
timing_middleware :: proc(c: ^Ctx($S)) -> Res {
	start := time.tick_now()
	r := next(c)
	micros := i64(time.duration_microseconds(time.tick_since(start)))
	if micros < 0 {
		micros = 0
	}
	value := strconv.write_int(c._timing_buf[:], micros, 10)
	_ = header(c, "X-Response-Time-Us", value)
	return r
}

// timing is an alias for timing_middleware.
timing :: proc(c: ^Ctx($S)) -> Res {
	return timing_middleware(c)
}

@(private)
accepts_zstd :: proc(encoding: string) -> bool {
	i := 0
	for i < len(encoding) {
		j := i
		for j < len(encoding) && encoding[j] != ',' {
			j += 1
		}
		token := encoding[i:j]
		start := 0
		for start < len(token) && (token[start] == ' ' || token[start] == '\t') {
			start += 1
		}
		end := len(token)
		for end > start && (token[end - 1] == ' ' || token[end - 1] == '\t') {
			end -= 1
		}
		token = token[start:end]
		if len(token) >= 4 && eq_ci_ascii(token[:4], "zstd") {
			rest := token[4:]
			disabled := false
			for len(rest) > 0 && (rest[0] == ' ' || rest[0] == '\t') {
				rest = rest[1:]
			}
			if len(rest) == 0 {
				return true
			}
			if rest[0] == ';' {
				qpos := -1
				for k in 1 ..< len(rest) {
					if rest[k] == 'q' || rest[k] == 'Q' {
						qpos = k
						break
					}
				}
				if qpos >= 0 {
					rest = rest[qpos + 1:]
					for len(rest) > 0 && (rest[0] == ' ' || rest[0] == '=') {
						rest = rest[1:]
					}
					has_digit := false
					has_nonzero := false
					for k in 0 ..< len(rest) {
						ch := rest[k]
						if ch == ';' || ch == ' ' || ch == '\t' {
							break
						}
						if ch >= '0' && ch <= '9' {
							has_digit = true
							if ch != '0' {
								has_nonzero = true
								break
							}
						}
					}
					if has_digit && !has_nonzero {
						disabled = true
					}
				}
			}
			if !disabled {
				return true
			}
		}
		if j >= len(encoding) {
			break
		}
		i = j + 1
	}
	return false
}

// zstd_with compresses Body responses using an explicit Zstd_Config when the
// client accepts zstd.
zstd_with :: proc(c: ^Ctx($S), cfg: Zstd_Config) -> Res {
	r := next(c)
	body, is_body := r.(Body)
	min_bytes := cfg.min_bytes if cfg.min_bytes > 0 else ZSTD_MIN_BYTES
	if !is_body || len(body.data) < min_bytes {
		return r
	}
	if body.status == 204 || body.status == 304 {
		return r
	}
	if ctx_has_header(c, "Content-Encoding") {
		return r
	}
	if !accepts_zstd(req_header(c, "Accept-Encoding")) {
		return r
	}
	level := cfg.level if cfg.level != 0 else compress.DEFAULT_LEVEL
	packed, zerr := compress.compress(body.data, level, false, c.arena)
	if zerr != .None || len(packed) >= len(body.data) {
		return r
	}
	_ = header(c, "Content-Encoding", "zstd")
	append_vary(c, "Accept-Encoding")
	return Body{
		status = body.status,
		content_type = body.content_type,
		data = packed,
		location = body.location,
	}
}

// zstd_middleware compresses Body responses using App_Options.zstd when the
// client accepts zstd.
zstd_middleware :: proc(c: ^Ctx($S)) -> Res {
	cfg: Zstd_Config
	if c != nil && c._root != nil {
		cfg = c._root.options.zstd
	}
	return zstd_with(c, cfg)
}

// zstd is an alias for zstd_middleware.
zstd :: proc(c: ^Ctx($S)) -> Res {
	return zstd_middleware(c)
}
