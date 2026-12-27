package idempotency

import "onaz:ono/request"
import rstore "onaz:ono/middleware/redis_store"

Skip :: request.Skip
Request :: request.Request

Config :: struct {
	skip:             Skip,
	header:           string,
	required:         bool,
	lifetime_seconds: int,
	max_bytes:        int,
	methods:          []string,
	scope:            proc(r: ^Request) -> string,
	redis:            ^rstore.Store, // nil keeps the shared memory store.
}
