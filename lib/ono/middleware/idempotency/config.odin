package idempotency

import "onaz:ono/request"
import rstore "onaz:ono/middleware/redis_store"

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip
Request :: request.Request

// Config configures idempotency: the first answer of a keyed request is kept and replayed for
// repeats with the same key. Settings are copied at registration. See the package README for
// the replay, 409 and 422 rules and which answers are never kept.
Config :: struct {
	skip:             Skip, // Passes the request on unwatched when true. Nil never skips.
	header:           string, // Key header name. Empty = "Idempotency-Key". A bad name is an app_error.
	required:         bool, // Refuses a watched request without the key with 400 when true.
	lifetime_seconds: int, // How long a completed entry is kept, in seconds. 0 = 86400.
	max_bytes:        int, // Shared memory limit of the store, in bytes. 0 = 4 MiB.
	methods:          []string, // HTTP methods that are watched. Empty = POST only.
	scope:            proc(r: ^Request) -> string, // Extra key text, such as the user. Nil uses Authorization and Cookie.
	redis:            ^rstore.Store, // Shared store. Nil keeps the answers in this server's memory.
}
