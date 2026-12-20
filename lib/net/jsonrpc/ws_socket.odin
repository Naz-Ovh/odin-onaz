#+build !js
package jsonrpc

import "base:runtime"
import "core:strings"
import "onaz:net/ws"

// Native socket WebSocket state and options. On JS targets net/ws needs
// raw sockets, which browsers do not provide, so ws_socket_js.odin
// defines inert stub versions of these symbols whose socket sends fail
// with Unsupported_Transport. The frame-source path
// (ws_transport_init_frames in ws_transport.odin) is portable and works
// on every target.

// Ws_Transport_Options configures a Ws_Transport. connect holds the
// onaz:net/ws Connect_Options (including connect/read/write timeouts and max
// message size); queue_capacity bounds the pending subscription notification
// queue (DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY when <= 0).
Ws_Transport_Options :: struct {
	connect:        ws.Connect_Options,
	queue_capacity: int,
}

// Ws_State is the heap-owned native socket connection, options and
// notification queue behind a Ws_Transport.
Ws_State :: struct {
	url:       string,
	options:   Ws_Transport_Options,
	allocator: runtime.Allocator,
	conn:      ws.Conn,
	connected: bool,
	queue:     Subscription_Queue,
	io:        Ws_Frame_Source,
	use_io:    bool,
	notification_method: string,
	io_destroy: proc(user: rawptr, allocator: runtime.Allocator),
	raw_subscription_ids: bool,
}

// ws_transport_init creates a WebSocket transport for a ws:// or wss://
// URL. The url is cloned and the connection is dialed lazily on first send.
@(require_results)
ws_transport_init :: proc(url: string, options := WS_TRANSPORT_DEFAULT, allocator := context.allocator) -> Ws_Transport {
	state := ws_state_new(options, allocator)
	if state == nil {
		return {}
	}
	if len(url) > 0 {
		cloned, cerr := strings.clone(url, allocator)
		if cerr != nil {
			ws_state_release(state)
			return {}
		}
		state.url = cloned
	}
	return Ws_Transport{state = state}
}

@(private, require_results)
ws_error_to_transport :: proc(err: ws.Error) -> Error {
	switch err {
	case .None:
		return nil
	case .Out_Of_Memory:
		return Decode_Error.Allocation_Failed
	case .Transport, .TLS, .Handshake, .Protocol, .Too_Large, .Closed, .UTF8,
	     .Bad_Url, .Unsupported_Scheme, .Need_More, .Buffer_Too_Small:
		return Transport_Error.Ws_Failed
	}
	return Transport_Error.Ws_Failed
}

@(private, require_results)
ws_state_ensure_connected :: proc(state: ^Ws_State) -> Error {
	if state.use_io {
		return nil
	}
	if state.connected {
		return nil
	}
	if len(state.url) == 0 {
		return Transport_Error.Not_Configured
	}
	conn, werr := ws.connect(state.url, state.options.connect, state.allocator)
	if werr != .None {
		return ws_error_to_transport(werr)
	}
	state.conn = conn
	state.connected = true
	return nil
}

// ws_socket_send_text sends one text frame over the native socket,
// dialing lazily. Called by the portable dispatcher when use_io is false.
@(private, require_results)
ws_socket_send_text :: proc(state: ^Ws_State, text: string) -> Error {
	if err := ws_state_ensure_connected(state); err != nil {
		return err
	}
	werr := ws.send_text(&state.conn, text)
	if werr != .None {
		return ws_error_to_transport(werr)
	}
	return nil
}

// ws_socket_recv_text receives one text frame over the native socket.
// Called by the portable dispatcher when use_io is false.
@(private, require_results)
ws_socket_recv_text :: proc(state: ^Ws_State, allocator: runtime.Allocator) -> ([]u8, Error) {
	if err := ws_state_ensure_connected(state); err != nil {
		return nil, err
	}
	msg, werr := ws.recv(&state.conn, allocator)
	if werr != .None {
		return nil, ws_error_to_transport(werr)
	}
	switch msg.kind {
	case .Text:
		return msg.data, nil
	case .Close, .Binary:
		if len(msg.data) > 0 {
			delete(msg.data, allocator)
		}
		return nil, Transport_Error.Ws_Failed
	}
	return nil, Transport_Error.Ws_Failed
}

// ws_socket_conn_destroy closes the native connection unless the state
// is backed by a frame source. Called by ws_transport_destroy.
@(private)
ws_socket_conn_destroy :: proc(state: ^Ws_State) {
	if !state.use_io {
		ws.conn_destroy(&state.conn)
	}
}

// ws_state_release frees a heap Ws_State with its own allocator. Called
// by ws_transport_destroy; the JS counterpart never frees its shared
// inert state.
@(private)
ws_state_release :: proc(state: ^Ws_State) {
	free(state, state.allocator)
}
