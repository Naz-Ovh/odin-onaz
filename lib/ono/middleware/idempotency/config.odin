package idempotency

import "onaz:ono/request"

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
}
