package cache

import "onaz:ono/request"

Skip :: request.Skip
Request :: request.Request

Config :: struct {
	skip:            Skip,
	max_age_seconds: int,
	max_bytes:       int,
	max_entry_bytes: int,
	key:             proc(r: ^Request) -> string,
	vary:            []string,
	statuses:        []u16,
	share_private:   bool,
	no_x_cache:      bool,
}
