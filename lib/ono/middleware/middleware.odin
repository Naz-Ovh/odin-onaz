package middleware

import "onaz:ono/middleware/access_log"
import "onaz:ono/middleware/metrics"
import "onaz:ono/middleware/secure_headers"
import compress "onaz:ono/middleware/compress"
import "onaz:ono/middleware/idempotency"
import "onaz:ono/middleware/cache"
import "onaz:ono/middleware/proxy"
import "onaz:ono/middleware/session"

// cors is the ready-made Cors value that takes its settings from App_Options.cors.
cors :: Cors{app_options = true}

// timing is the ready-made Timing value with both headers on.
timing :: Timing{}

// zstd is the ready-made Zstd value that takes its settings from App_Options.zstd.
zstd :: Zstd{app_options = true}

// Session configures the session middleware. See session.Config for its fields and defaults.
Session :: session.Config

// Proxy configures the reverse proxy middleware. See proxy.Config for its fields and defaults.
Proxy :: proxy.Config

// Proxy_Request is what a Proxy on_request hook sees and may change.
Proxy_Request :: proxy.Proxy_Request

// Proxy_Response is what a Proxy on_response hook sees and may change.
Proxy_Response :: proxy.Proxy_Response

// Cache configures the response cache middleware. See cache.Config for its fields.
Cache :: cache.Config

// Idempotency configures the idempotency middleware. See idempotency.Config for its fields.
Idempotency :: idempotency.Config

// Compress configures the compression middleware. See compress.Config for its fields.
Compress :: compress.Config

// Secure_Headers configures the security headers middleware. See secure_headers.Config.
Secure_Headers :: secure_headers.Config

// Access_Log configures the access log middleware. See access_log.Config for its fields.
Access_Log :: access_log.Config

// Metrics configures the Prometheus metrics middleware. See metrics.Config for its fields.
Metrics :: metrics.Config
