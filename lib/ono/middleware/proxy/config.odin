package proxy

import "onaz:net/http/upstream"

// Config configures the reverse proxy middleware. The zero value has no target, which is a
// setup error. Targets are `http://host:port`, `http://[::1]:80` or `unix:/path`; `https` is
// refused at startup. The zero timeout and limit fields take the upstream client defaults.
Config :: struct {
	targets:                []string,
	strip_prefix:           string,
	add_prefix:             string,
	host:                   string, // empty: the host of the target; "keep": what the client sent
	connect_timeout_ms:     int,
	answer_timeout_seconds: int,
	max_idle:               int,
	max_connections:        int,
	on_request:             proc(r: ^Request, up: ^Proxy_Request),
	on_response:            proc(r: ^Request, down: ^Proxy_Response),
	skip:                   Skip,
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
