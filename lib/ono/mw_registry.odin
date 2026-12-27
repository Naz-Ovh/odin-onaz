package ono

// The list of middleware that use, group and the route procedures accept. To add one: put its
// config type in the union and one `case` in mw_prepare_one, both in alphabetical order. See README.md.

// Middleware is one thing that use, group, route, get and the like take: a plain procedure, or the
// config of a built-in middleware (its prepare procedure checks it once, at startup).
Middleware :: union($State: typeid) {
	proc(c: ^Ctx(State)) -> Res,
	Access_Log_Config,
	Basic_Config,
	Bearer_Config,
	Body_Limit_Config,
	Cache_Config,
	Compose(State),
	Compress_Config,
	Cors_Config,
	Csrf_Config,
	Etag_Config,
	Idempotency_Config,
	Ip_Filter_Config,
	Jwt_Config,
	Language_Config,
	Metrics_Config,
	Rate_Config,
	Request_Id_Config,
	Secure_Headers_Config,
	Session_Config,
	Timing_Config,
	Zstd_Config,
}

// mw_prepare_one prepares one middleware and appends its entries to out. It notes a problem for
// app_error and returns false. The built-in lines call mw_add with the prepared data of the config.
@(private)
mw_prepare_one :: proc(root: ^App($S), mw: Middleware(S), env: ^Prepare_Env, out: ^[dynamic]Chain_Entry(S)) -> bool {
	switch v in mw {
	case nil:
		return true
	case proc(c: ^Ctx(S)) -> Res:
		return mw_add_plain(root, out, v)
	case Access_Log_Config:
		return mw_add(root, out, "access_log", access_log_run, access_log_prepare(v, env))
	case Basic_Config:
		return mw_add(root, out, "basic", basic_run, basic_prepare(v, env))
	case Bearer_Config:
		return mw_add(root, out, "bearer", bearer_run, bearer_prepare(v, env))
	case Body_Limit_Config:
		root._body_limits = true
		return mw_add(root, out, "body_limit", body_limit_run, body_limit_prepare(v, env))
	case Cache_Config:
		return mw_add(root, out, "cache", cache_run, cache_prepare(v, env))
	case Compose(S):
		return compose_add(root, v, out)
	case Compress_Config:
		return mw_add(root, out, "compress", compress_run, compress_prepare(v, env))
	case Cors_Config:
		return mw_add(root, out, "cors", cors_run, cors_prepare(v, env))
	case Csrf_Config:
		return mw_add(root, out, "csrf", csrf_run, csrf_prepare(v, env))
	case Etag_Config:
		return mw_add(root, out, "etag", etag_run, etag_prepare(v, env))
	case Idempotency_Config:
		return mw_add(root, out, "idempotency", idempotency_run, idempotency_prepare(v, env))
	case Ip_Filter_Config:
		return mw_add(root, out, "ip_filter", ip_filter_run, ip_filter_prepare(v, env))
	case Jwt_Config:
		return mw_add(root, out, "jwt", jwt_run, jwt_prepare(v, env))
	case Language_Config:
		return mw_add(root, out, "language", language_run, language_prepare(v, env))
	case Metrics_Config:
		return mw_add(root, out, "metrics", metrics_run, metrics_prepare(v, env))
	case Rate_Config:
		return mw_add(root, out, "rate", rate_run, rate_prepare(v, env))
	case Request_Id_Config:
		return mw_add(root, out, "request_id", request_id_run, request_id_prepare(v, env))
	case Secure_Headers_Config:
		return mw_add(root, out, "secure_headers", secure_headers_run, secure_headers_prepare(v, env))
	case Session_Config:
		return mw_add(root, out, "session", session_run, session_prepare(v, env))
	case Timing_Config:
		return mw_add(root, out, "timing", timing_run, timing_prepare(v, env))
	case Zstd_Config:
		return mw_add(root, out, "zstd", zstd_run, zstd_prepare(v, env))
	}
	return true
}
