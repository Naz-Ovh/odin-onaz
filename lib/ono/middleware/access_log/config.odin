package access_log

import "onaz:ono/request"

Skip :: request.Skip

Config :: struct {
	format:       Format,
	fields:       Fields,
	only_slow_ms: int,
	only_failed:  bool,
	output:       proc(lines: []u8),
	skip:         Skip,
}
