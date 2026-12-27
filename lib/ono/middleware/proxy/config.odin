package proxy

import "onaz:net/http/upstream"

// Config configures the reverse proxy middleware. The zero value has no target, which is a
// setup error. Targets are `http://host:port`, `http://[::1]:80` or `unix:/path`; `https` is
// refused at startup. The zero timeout and limit fields take the upstream client defaults.
Config :: struct {
	targets:                []string, // Targets: "http://host:port", "http://[::1]:80" or "unix:/path". Required, 1 to 65535.
	strip_prefix:           string, // Path prefix removed before sending, at a segment boundary. Empty removes nothing.
	add_prefix:             string, // Path prefix put in front of the encoded path. Empty adds nothing.
	host:                   string, // Outgoing Host. Empty = the target host; "keep" = the client Host; other text is that Host.
	connect_timeout_ms:     int, // Milliseconds from start until the request is on a connection. 0 = the upstream default (5000). Negative turns it off.
	answer_timeout_seconds: int, // Longest silence while the target owes bytes, in seconds. 0 = 30. Negative turns it off.
	max_idle:               int, // Kept (idle) connections per target and loop. 0 = 16 (upstream default).
	max_connections:        int, // Open connections per target and loop. 0 = 256 (upstream default).
	on_request:             proc(r: ^Request, up: ^Proxy_Request), // May change method, path (with query) and headers before sending. Nil changes nothing.
	on_response:            proc(r: ^Request, down: ^Proxy_Response), // May change status and headers before they reach the client. Nil changes nothing.
	skip:                   Skip, // Passes the request to the next handler when true. Nil never skips.
}

// Proxy_Request is what on_request sees: the outgoing method, path with query, and headers.
Proxy_Request :: struct {
	method:  string,
	path:    string,
	headers: [dynamic]Header_Pair,
}

// Proxy_Response is what on_response sees: the answer status and headers before they go out.
Proxy_Response :: struct {
	status:  u16,
	headers: [dynamic]Header_Pair,
}

// Host_Mode says where the outgoing Host header comes from.
Host_Mode :: enum u8 {
	Target,
	Keep,
	Fixed,
}

// Data is the prepared state of one proxy middleware.
Data :: struct {
	targets:          []string,
	strip_prefix:     string,
	add_prefix:       string,
	strip_len:        int,
	add_len:          int,
	strip_ends_slash: bool,
	add_ends_slash:   bool,
	add_depth:        int,
	host_mode:        Host_Mode,
	host:             string,
	connect_timeout_ms: int,
	answer_timeout_ms:  int,
	max_idle:           int,
	max_connections:    int,
	on_request:         proc(r: ^Request, up: ^Proxy_Request),
	on_response:        proc(r: ^Request, down: ^Proxy_Response),
	skip:               Skip,
	loop_slot:          int,
}

// Req is the part of one proxied request that needs only the Request, never the chain context.
Req :: struct {
	d:            ^Data,
	req:          ^Request,
	up:           Proxy_Request,
	down:         Proxy_Response,
	x:            upstream.Exchange,
	resp_base:    int,
	bodyless:     bool,
	has_length:   bool,
	down_applied: bool,
	peer_buf:     [64]u8,
}
