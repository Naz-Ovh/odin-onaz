package ono

import "core:strconv"
import "core:time"
import compress "onaz:compress/zstd"

CORS_ALLOW_METHODS :: "GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS"
ZSTD_MIN_BYTES :: 256

// cors_middleware adds CORS headers and answers OPTIONS preflight requests.
cors_middleware :: proc(c: ^Ctx($S)) -> Res {
	_ = header(c, "Access-Control-Allow-Origin", "*")
	_ = header(c, "Access-Control-Allow-Methods", CORS_ALLOW_METHODS)
	_ = header(c, "Access-Control-Allow-Headers", "Content-Type, Authorization")
	if c.method == "OPTIONS" {
		_ = header(c, "Access-Control-Max-Age", "86400")
		return empty(204)
	}
	return next(c)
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

// zstd_middleware compresses Body responses when the client accepts zstd.
zstd_middleware :: proc(c: ^Ctx($S)) -> Res {
	r := next(c)
	body, is_body := r.(Body)
	if !is_body || len(body.data) < ZSTD_MIN_BYTES {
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
	packed, zerr := compress.compress(body.data, compress.DEFAULT_LEVEL, false, c.arena)
	if zerr != .None || len(packed) >= len(body.data) {
		return r
	}
	_ = header(c, "Content-Encoding", "zstd")
	_ = header(c, "Vary", "Accept-Encoding")
	return Body{
		status = body.status,
		content_type = body.content_type,
		data = packed,
		location = body.location,
	}
}

// zstd is an alias for zstd_middleware.
zstd :: proc(c: ^Ctx($S)) -> Res {
	return zstd_middleware(c)
}
