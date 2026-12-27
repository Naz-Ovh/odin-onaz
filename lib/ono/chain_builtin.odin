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

// Internal: access_log_run invokes logging with the application chain.
access_log_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return access_log_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: basic_run invokes Basic authentication with the application chain.
basic_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.basic_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: bearer_run invokes Bearer authentication with the application chain.
bearer_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.bearer_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: cache_run invokes the cache with the application chain.
cache_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return cache_core.run(c, data,
		#force_inline proc(c: ^Ctx(S)) -> Res { return next(c) },
		#force_inline proc(c: ^Ctx(S)) -> bool { return late_request_waiting(c) },
	)
}

// cache_purge drops the kept answers of the app's response caches whose path starts with prefix.
// Each loop applies it on its next cache lookup. Mounted apps are included.
// Thread: may be called from any thread. Memory: prefix is copied into a fixed purge log entry.
// See: middleware.Cache
cache_purge :: proc(a: ^App($S), prefix: string) {
	mw_purge_app(a, prefix)
}

// Internal: compress_run invokes compression with the application chain.
compress_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return compress_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: cors_run invokes CORS with the application chain.
cors_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.cors_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: csrf_run invokes the CSRF check with the application chain.
csrf_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.csrf_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: etag_run invokes the ETag middleware with the application chain.
etag_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.etag_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: idempotency_run invokes the idempotency middleware with the application chain.
idempotency_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return idempotency_core.run(c, data,
		#force_inline proc(c: ^Ctx(S)) -> Res { return next(c) },
		#force_inline proc(c: ^Ctx(S)) -> bool { return late_request_waiting(c) },
	)
}

// Internal: ip_filter_run invokes the address filter with the application chain.
ip_filter_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.ip_filter_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: jwt_run invokes JWT verification with the application chain.
jwt_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.jwt_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: language_run invokes language selection with the application chain.
language_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.language_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: metrics_run invokes metrics with the application chain.
metrics_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return metrics_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: rate_run invokes the rate limiter with the application chain.
rate_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.rate_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: request_id_run invokes the request ID middleware with the application chain.
request_id_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.request_id_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: secure_headers_run invokes security headers with the application chain.
secure_headers_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return secure_headers_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: session_run invokes sessions with the application chain.
session_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return session_core.run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: timeout_run invokes the time limit with the application chain.
timeout_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.timeout_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: timing_run invokes timing with the application chain.
timing_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.timing_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// Internal: zstd_run invokes compression with the application chain.
zstd_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.zstd_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}
