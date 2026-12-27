package ono

// Built-in middleware called from a middleware of your own, with settings chosen for each request.

import jwt "onaz:crypto/jwt"
import "onaz:ono/middleware"

// cors_with applies explicit CORS settings for this one request, then runs the rest of the chain.
// Fails: 500 for invalid settings. A nil context returns nil. Settings are prepared per request, so
// use with a middleware.Cors (prepared once) is faster. Other *_with calls below work the same way.
// See: middleware.Cors, timing_with, zstd_with
cors_with :: proc(c: ^Ctx($S), cfg: middleware.Cors) -> Res {
	if c == nil {
		return nil
	}
	options: App_Options
	if c._root != nil {
		options = c._root.options
	}
	env := Prepare_Env{allocator = c.arena, cors_options = &options.cors, zstd_options = &options.zstd}
	p := middleware.cors_prepare(cfg, &env)
	if len(p.problem) > 0 {
		return Http_Error{status = 500, message = "invalid CORS settings"}
	}
	return cors_run(c, p.data)
}

// jwt_auth_middleware verifies a JWT with cfg for this request, then runs the rest of the chain.
// Fails: 401 for a missing or unverifiable token, 500 for invalid settings or no arena memory.
// A nil context returns nil. Prefer middleware.Jwt in use, which prepares its settings once.
// See: middleware.Jwt, Jwt_Keys
jwt_auth_middleware :: proc(c: ^Ctx($S), cfg: middleware.Jwt) -> Res {
	if c == nil {
		return nil
	}
	if cfg.keys == nil && cfg.from == (Token_From{}) && !cfg.optional && cfg.check == nil && cfg.skip == nil {
		header_name := cfg.header_name if len(cfg.header_name) > 0 else "Authorization"
		token, ok := parse_bearer_token(req_header(c, header_name), cfg.scheme)
		if !ok {
			return middleware.jwt_reject(c, cfg.scheme)
		}
		opts := cfg.verify_options
		if opts == (jwt.Verify_Options{}) {
			opts = jwt.DEFAULT_VERIFY_OPTIONS
		}
		if len(token) > (max(int) - 512) / 2 {
			return middleware.jwt_reject(c, cfg.scheme)
		}
		buf, err := make([]u8, max(middleware.JWT_MIN_BUFFER, len(token) * 2 + 512), c.arena)
		if err != nil {
			return Http_Error{status = 500, message = "out of memory"}
		}
		hdr, claims, payload, verr := jwt.verify_into(token, cfg.algorithm, cfg.key, buf, opts)
		if verr != .None {
			return middleware.jwt_reject(c, cfg.scheme)
		}
		c.jwt_header, c.jwt_claims, c.jwt_payload, c.jwt_verified = hdr, claims, payload, true
		return next(c)
	}
	options: App_Options
	env := Prepare_Env{allocator = c.arena, cors_options = &options.cors, zstd_options = &options.zstd}
	prepared := middleware.jwt_prepare(cfg, &env)
	if prepared.data == nil {
		return Http_Error{status = 500, message = "invalid JWT settings"}
	}
	return jwt_run(c, prepared.data)
}

// timing_with applies explicit timing settings for this one request. It prepares them per request.
// Fails: 500 for invalid settings. A nil context returns nil. See: middleware.Timing, cors_with
timing_with :: proc(c: ^Ctx($S), cfg: middleware.Timing) -> Res {
	if c == nil {
		return nil
	}
	options: App_Options
	env := Prepare_Env{allocator = c.arena, cors_options = &options.cors, zstd_options = &options.zstd}
	p := middleware.timing_prepare(cfg, &env)
	if len(p.problem) > 0 {
		return Http_Error{status = 500, message = "invalid timing settings"}
	}
	return timing_run(c, p.data)
}

// zstd_with applies explicit compression settings for this one request. It prepares them per request.
// Fails: 500 for invalid settings. A nil context returns nil. See: middleware.Zstd, cors_with
zstd_with :: proc(c: ^Ctx($S), cfg: middleware.Zstd) -> Res {
	if c == nil {
		return nil
	}
	options: App_Options
	if c._root != nil {
		options = c._root.options
	}
	env := Prepare_Env{allocator = c.arena, cors_options = &options.cors, zstd_options = &options.zstd}
	p := middleware.zstd_prepare(cfg, &env)
	if len(p.problem) > 0 {
		return Http_Error{status = 500, message = "invalid zstd settings"}
	}
	return zstd_run(c, p.data)
}
