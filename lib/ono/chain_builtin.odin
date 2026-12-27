package ono

// One short procedure for each built-in middleware: it gives the middleware the rest of the chain.
// The middleware itself is in onaz:ono/middleware. The compiler inlines these.

import "onaz:ono/middleware"
import access_log_core "onaz:ono/middleware/access_log"
import cache_core "onaz:ono/middleware/cache"
import compress_core "onaz:ono/middleware/compress"
import idempotency_core "onaz:ono/middleware/idempotency"
import metrics_core "onaz:ono/middleware/metrics"
import secure_headers_core "onaz:ono/middleware/secure_headers"
import session_core "onaz:ono/middleware/session"

// access_log_run invokes logging with the application chain.
access_log_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return access_log_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// basic_run invokes Basic authentication with the application chain.
basic_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.basic_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// bearer_run invokes Bearer authentication with the application chain.
bearer_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.bearer_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// cache_run invokes the cache with the application chain.
cache_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return cache_core.run(c, data,
		#force_inline proc(c: ^Ctx(S)) -> Res { return next(c) },
		#force_inline proc(c: ^Ctx(S)) -> bool { return late_request_waiting(c) },
	)
}

// cache_purge drops the answers of the response caches of the app whose path starts with prefix.
// It may be called from any thread; each loop applies the request on its next cache lookup.
cache_purge :: proc(a: ^App($S), prefix: string) {
	mw_purge_app(a, prefix)
}

// compress_run invokes compression with the application chain.
compress_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return compress_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// cors_run invokes CORS with the application chain.
cors_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.cors_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// csrf_run invokes the CSRF check with the application chain.
csrf_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.csrf_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// etag_run invokes the ETag middleware with the application chain.
etag_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.etag_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// idempotency_run invokes the idempotency middleware with the application chain.
idempotency_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return idempotency_core.run(c, data,
		#force_inline proc(c: ^Ctx(S)) -> Res { return next(c) },
		#force_inline proc(c: ^Ctx(S)) -> bool { return late_request_waiting(c) },
	)
}

// ip_filter_run invokes the address filter with the application chain.
ip_filter_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.ip_filter_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// jwt_run invokes JWT verification with the application chain.
jwt_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.jwt_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// language_run invokes language selection with the application chain.
language_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.language_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// metrics_run invokes metrics with the application chain.
metrics_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return metrics_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// rate_run invokes the rate limiter with the application chain.
rate_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.rate_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// request_id_run invokes the request ID middleware with the application chain.
request_id_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.request_id_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// secure_headers_run invokes security headers with the application chain.
secure_headers_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return secure_headers_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// session_run invokes sessions with the application chain.
session_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return session_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// timeout_run invokes the time limit with the application chain.
timeout_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.timeout_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// timing_run invokes timing with the application chain.
timing_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.timing_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// zstd_run invokes compression with the application chain.
zstd_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.zstd_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}
