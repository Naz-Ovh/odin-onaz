#+build js
package jsonrpc

import "base:runtime"

// JS stubs for the native socket WebSocket transport: browsers have no
// raw TCP/TLS sockets, so net/ws cannot run here. ws_transport_init is
// inert (no allocation, no cloned url, no queue storage) and socket
// sends fail with Unsupported_Transport. The portable frame-source
// transport (ws_transport_init_frames in ws_transport.odin) is fully
// functional on JS via a caller-supplied Ws_Frame_Source.

// Ws_Connect_Options is the JS stub replacement for ws.Connect_Options:
// socket connect tuning does not exist on this target. The field is kept
// so Ws_Transport_Options has the same shape as native builds.
Ws_Connect_Options :: struct {}

// Ws_Transport_Options configures a Ws_Transport on JS. queue_capacity
// bounds the pending subscription notification queue
// (DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY when <= 0); connect is inert.
Ws_Transport_Options :: struct {
	connect:        Ws_Connect_Options,
	queue_capacity: int,
}

// Ws_State on JS holds the frame-source adapter (when
// ws_transport_init_frames was used) and the notification queue. There
// is no native connection to own.
Ws_State :: struct {
	url:       string,
	options:   Ws_Transport_Options,
	allocator: runtime.Allocator,
	queue:     Subscription_Queue,
	io:        Ws_Frame_Source,
	use_io:    bool,
	notification_method: string,
	io_destroy: proc(user: rawptr, allocator: runtime.Allocator),
	raw_subscription_ids: bool,
}

// js_ws_state is the single inert state returned by ws_transport_init on
// JS. It is never freed and never mutated after initialization, so a
// socket transport stays a zero transport that reports
// Unsupported_Transport on send instead of Not_Configured.
@(private)
js_ws_state := Ws_State{}

// ws_transport_init on JS allocates nothing: it returns the shared inert
// state without cloning url or initializing a queue. The options are
// unused on this target.
@(require_results)
ws_transport_init :: proc(url: string, options := WS_TRANSPORT_DEFAULT, allocator := context.allocator) -> Ws_Transport {
	_ = url
	_ = options
	_ = allocator
	return Ws_Transport{state = &js_ws_state}
}

// ws_socket_send_text on JS always fails: no socket WebSocket exists in
// browsers. Explicit unsupported result, never a fake success.
@(private, require_results)
ws_socket_send_text :: proc(state: ^Ws_State, text: string) -> Error {
	_ = state
	_ = text
	return Transport_Error.Unsupported_Transport
}

// ws_socket_recv_text on JS always fails for the same reason as send.
@(private, require_results)
ws_socket_recv_text :: proc(state: ^Ws_State, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = state
	_ = allocator
	return nil, Transport_Error.Unsupported_Transport
}

// ws_socket_conn_destroy is a no-op on JS: there is no connection.
@(private)
ws_socket_conn_destroy :: proc(state: ^Ws_State) {
	_ = state
}

// ws_state_release frees a heap Ws_State. The shared inert JS state is
// never freed.
@(private)
ws_state_release :: proc(state: ^Ws_State) {
	if state == &js_ws_state {
		return
	}
	free(state, state.allocator)
}
