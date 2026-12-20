#+build js
package jsonrpc

import "base:runtime"

// JS stub for the native HTTP transport: net/http needs core:os and raw
// sockets, neither of which exists in a browser. The type and lifecycle
// procs keep the native API shape so portable callers compile. Init is
// inert (no allocation, borrowed url, shared zero state) and sends fail
// with Unsupported_Transport. Use Mock_Transport or Custom_Transport
// on JS.
Http_State :: struct {
	allocator: runtime.Allocator,
}

// Http_Header is the portable header shape used only by the JS stub
// transport (native builds use http.Header in transport_http.odin).
Http_Header :: struct {
	name:  string,
	value: string,
}

// Http_Transport on JS carries a borrowed url and the inert state; see
// http_transport_init.
Http_Transport :: struct {
	url:       string,
	headers:   []Http_Header,
	state:     ^Http_State,
	owned_url: bool,
}

// js_http_state is the single inert state shared by every JS HTTP
// transport. It is never freed and never mutated after initialization.
@(private)
js_http_state := Http_State{}

// http_transport_init on JS is inert: it allocates nothing, borrows url
// (owned_url stays false), and points at the shared zero state. Sends
// on the returned transport return Unsupported_Transport, distinct from
// the Not_Configured returned for a zero transport that was never
// initialized.
http_transport_init :: proc(url: string, allocator := context.allocator) -> Http_Transport {
	_ = allocator
	return Http_Transport{
		url       = url,
		state     = &js_http_state,
		owned_url = false,
	}
}

// http_transport_destroy on JS zeroes the transport. The shared inert
// state and the borrowed url are never freed. Safe on a zero transport.
http_transport_destroy :: proc(t: ^Http_Transport, allocator := context.allocator) {
	_ = allocator
	if t == nil {
		return
	}
	t^ = {}
}

// http_transport_send on JS: a never-initialized zero transport gets
// Not_Configured (matching native empty-url behaviour); an initialized
// one gets Unsupported_Transport, since socket HTTP is unavailable in
// browsers. Never a fake success.
@(require_results)
http_transport_send :: proc(t: Http_Transport, request_bytes: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = request_bytes
	_ = allocator
	if t.state == nil {
		return nil, Transport_Error.Not_Configured
	}
	return nil, Transport_Error.Unsupported_Transport
}
