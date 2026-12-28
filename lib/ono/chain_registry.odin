package ono

import "onaz:ono/middleware"
import access_log_core "onaz:ono/middleware/access_log"
import cache_core "onaz:ono/middleware/cache"
import compress_core "onaz:ono/middleware/compress"
import idempotency_core "onaz:ono/middleware/idempotency"
import metrics_core "onaz:ono/middleware/metrics"
import proxy_core "onaz:ono/middleware/proxy"
import secure_headers_core "onaz:ono/middleware/secure_headers"
import session_core "onaz:ono/middleware/session"

// The list of middleware that use, group and the route procedures accept. To add one: put its
// config type in the union and one `case` in mw_prepare_one, both in alphabetical order. See README.md.

// Middleware is one thing that use, group, route, get and the like take: a plain procedure, or the
// config of a built-in middleware (its prepare procedure checks it once, at startup).
Middleware :: union($State: typeid) {
	proc(c: ^Ctx(State)) -> Res,
	middleware.Access_Log,
	middleware.Basic,
	middleware.Bearer,
	Async_Middleware(State),
	Blocking_Middleware(State),
	middleware.Body_Limit,
	middleware.Cache,
	Compose(State),
	middleware.Compress,
	middleware.Cors,
	middleware.Csrf,
	middleware.Etag,
	middleware.Idempotency,
	middleware.Ip_Filter,
	middleware.Jwt,
	middleware.Language,
	middleware.Metrics,
	middleware.Proxy,
	middleware.Rate,
	middleware.Request_Id,
	middleware.Secure_Headers,
	middleware.Session,
	middleware.Timeout,
	middleware.Timing,
	middleware.Zstd,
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
	case middleware.Access_Log:
		return mw_add(root, out, "access_log", access_log_run, access_log_core.prepare(v, env))
	case middleware.Basic:
		return mw_add(root, out, "basic", basic_run, middleware.basic_prepare(v, env))
	case middleware.Bearer:
		return mw_add(root, out, "bearer", bearer_run, middleware.bearer_prepare(v, env))
	case Async_Middleware(S):
		return blocking_mw_add(root, out, env, v.handler, true, "async")
	case Blocking_Middleware(S):
		return blocking_mw_add(root, out, env, v.handler)
	case middleware.Body_Limit:
		root._body_limits = true
		return mw_add(root, out, "body_limit", body_limit_run, middleware.body_limit_prepare(v, env))
	case middleware.Cache:
		return mw_add(root, out, "cache", cache_run, cache_core.prepare(v, env))
	case Compose(S):
		return compose_add(root, v, out)
	case middleware.Compress:
		return mw_add(root, out, "compress", compress_run, compress_core.prepare(v, env))
	case middleware.Cors:
		return mw_add(root, out, "cors", cors_run, middleware.cors_prepare(v, env))
	case middleware.Csrf:
		return mw_add(root, out, "csrf", csrf_run, middleware.csrf_prepare(v, env))
	case middleware.Etag:
		return mw_add(root, out, "etag", etag_run, middleware.etag_prepare(v, env))
	case middleware.Idempotency:
		return mw_add(root, out, "idempotency", idempotency_run, idempotency_core.prepare(v, env))
	case middleware.Ip_Filter:
		return mw_add(root, out, "ip_filter", ip_filter_run, middleware.ip_filter_prepare(v, env))
	case middleware.Jwt:
		return mw_add(root, out, "jwt", jwt_run, middleware.jwt_prepare(v, env))
	case middleware.Language:
		return mw_add(root, out, "language", language_run, middleware.language_prepare(v, env))
	case middleware.Metrics:
		return mw_add(root, out, "metrics", metrics_run, metrics_core.prepare(v, env))
	case middleware.Proxy:
		return mw_add(root, out, "proxy", proxy_run, proxy_core.prepare(v, env))
	case middleware.Rate:
		return mw_add(root, out, "rate", rate_run, middleware.rate_prepare(v, env))
	case middleware.Request_Id:
		return mw_add(root, out, "request_id", request_id_run, middleware.request_id_prepare(v, env))
	case middleware.Secure_Headers:
		return mw_add(root, out, "secure_headers", secure_headers_run, secure_headers_core.prepare(v, env))
	case middleware.Session:
		return mw_add(root, out, "session", session_run, session_core.prepare(v, env))
	case middleware.Timeout:
		return mw_add(root, out, "timeout", timeout_run, middleware.timeout_prepare(v, env))
	case middleware.Timing:
		return mw_add(root, out, "timing", timing_run, middleware.timing_prepare(v, env))
	case middleware.Zstd:
		return mw_add(root, out, "zstd", zstd_run, middleware.zstd_prepare(v, env))
	}
	return true
}
