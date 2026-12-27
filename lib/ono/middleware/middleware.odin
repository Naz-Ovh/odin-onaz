package middleware

import "onaz:ono/middleware/access_log"
import "onaz:ono/middleware/metrics"
import "onaz:ono/middleware/secure_headers"
import compress "onaz:ono/middleware/compress"
import "onaz:ono/middleware/idempotency"
import "onaz:ono/middleware/cache"
import "onaz:ono/middleware/proxy"
import "onaz:ono/middleware/session"

cors :: Cors{app_options = true}
timing :: Timing{}
zstd :: Zstd{app_options = true}

Session :: session.Config
Proxy :: proxy.Config
Proxy_Request :: proxy.Proxy_Request
Proxy_Response :: proxy.Proxy_Response
Cache :: cache.Config
Idempotency :: idempotency.Config
Compress :: compress.Config
Secure_Headers :: secure_headers.Config
Access_Log :: access_log.Config
Metrics :: metrics.Config
