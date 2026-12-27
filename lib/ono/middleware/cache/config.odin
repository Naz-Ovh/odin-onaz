package cache

import "onaz:ono/request"

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip
Request :: request.Request

// Config configures the response cache. The zero value keeps GET 200 answers for 60 seconds
// in 4 MiB per loop, each up to 1 MiB, and sends X-Cache. Negative limits are an app_error.
Config :: struct {
	skip:            Skip, // Passes the request to the handler without caching when true. Nil never skips.
	max_age_seconds: int, // Lifetime of a kept answer in seconds. 0 = 60. A response max-age can shorten it.
	max_bytes:       int, // Stored answers per loop, in bytes. 0 = 4 MiB.
	max_entry_bytes: int, // Largest answer kept, in bytes. 0 = 1 MiB. Clamped to max_bytes.
	key:             proc(r: ^Request) -> string, // Extra key text, added to method, host, path, query and encoding. Nil adds none.
	vary:            []string, // Request header names that join the key. Nil joins none beyond the encoding.
	statuses:        []u16, // Answer codes that may be stored. Empty = {200}.
	share_private:   bool, // Cache requests with Authorization or Cookie (their values stay in the key) when true.
	no_x_cache:      bool, // Sends no X-Cache header when true.
}
