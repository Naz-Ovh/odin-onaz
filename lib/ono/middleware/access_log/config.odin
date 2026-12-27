package access_log

import "onaz:ono/request"

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip

// Config configures the access log middleware. The zero value logs the default fields as text
// to standard output, one fixed buffer per loop. Settings are copied at registration.
Config :: struct {
	format:       Format, // Text (0) key=value lines, or Json objects.
	fields:       Fields, // Facts to log. Empty = Time, Method, Path, Status, Bytes, Duration, Address.
	only_slow_ms: int, // Keeps requests at least this many milliseconds. 0 keeps all. Negative is an app_error.
	only_failed:  bool, // Keeps only status 400 or more when true. With only_slow_ms, slow or failed is kept.
	output:       proc(lines: []u8), // Receives complete lines. Nil writes to standard output.
	skip:         Skip, // Leaves the request unlogged when true. Nil never skips.
}
