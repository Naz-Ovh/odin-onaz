package jsonrpc

import "base:runtime"

// Portable WebSocket JSON-RPC transport core: request/response id
// matching, batch handling and the bounded subscription notification
// queue. Frames come either from a caller-supplied Ws_Frame_Source
// (portable, works on js_wasm32) or from the native socket leaves in
// ws_socket.odin / ws_socket_js.odin.

// Ws_Frame_Source is a low-level text-frame adapter for a Ws_Transport. The
// production transport uses onaz:net/ws directly; this lets embedders and
// offline tests supply their own frame source (for example an in-memory
// script). send_text sends one text frame; recv_text returns the next text
// frame allocated with allocator (owned by the caller, deleted after use).
Ws_Frame_Source :: struct {
	user:      rawptr,
	send_text: proc(user: rawptr, text: string) -> Error,
	recv_text: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, Error),
}

// WS_TRANSPORT_DEFAULT is the zero Ws_Transport_Options value.
WS_TRANSPORT_DEFAULT :: Ws_Transport_Options{}

// Ws_Transport is a WebSocket JSON-RPC transport over one connection. All
// requests share the connection; responses are matched by JSON-RPC id and
// subscription notifications received while waiting for a response are
// queued in a bounded queue. The connection is opened lazily on first use;
// no threads are started, the caller drives every read via typed calls or
// subscription_next. Create with ws_transport_init or
// ws_transport_init_frames and release with ws_transport_destroy or
// client_destroy.
Ws_Transport :: struct {
	state: ^Ws_State,
}

// ws_state_new allocates a Ws_State with allocator, options and an
// empty bounded notification queue (storage is allocated lazily on
// first push). Shared by ws_transport_init_frames here and the native
// socket constructor in ws_socket.odin; nil on allocation failure.
@(private)
ws_state_new :: proc(options: Ws_Transport_Options, allocator: runtime.Allocator) -> ^Ws_State {
	state := new(Ws_State, allocator)
	if state == nil {
		return nil
	}
	state.allocator = allocator
	state.options = options
	state.raw_subscription_ids = true
	state.queue = subscription_queue_init(options.queue_capacity, allocator)
	return state
}

// ws_transport_init_frames creates a WebSocket transport backed by a custom
// Ws_Frame_Source instead of a network socket. It uses the same request /
// response matching, bounded notification queue and subscription API. This
// constructor is portable: frame sources work on native and js_wasm32.
@(require_results)
ws_transport_init_frames :: proc(source: Ws_Frame_Source, options := WS_TRANSPORT_DEFAULT, allocator := context.allocator) -> Ws_Transport {
	state := ws_state_new(options, allocator)
	if state == nil {
		return {}
	}
	state.use_io = true
	state.io = source
	return Ws_Transport{state = state}
}

// ws_transport_destroy closes the connection, releases queued notifications
// and options storage and leaves the zero transport. Safe on nil.
ws_transport_destroy :: proc(t: ^Ws_Transport) {
	if t == nil || t.state == nil {
		return
	}
	state := t.state
	ws_socket_conn_destroy(state)
	subscription_queue_destroy(&state.queue)
	if state.io_destroy != nil {
		state.io_destroy(state.io.user, state.allocator)
	}
	if len(state.url) > 0 {
		delete(state.url, state.allocator)
	}
	ws_state_release(state)
	t.state = nil
}

@(private, require_results)
ws_state_send_text :: proc(state: ^Ws_State, text: string) -> Error {
	if state.use_io {
		if state.io.send_text == nil {
			return Transport_Error.Not_Configured
		}
		return state.io.send_text(state.io.user, text)
	}
	return ws_socket_send_text(state, text)
}

@(private, require_results)
ws_state_recv_text :: proc(state: ^Ws_State, allocator: runtime.Allocator) -> ([]u8, Error) {
	if state.use_io {
		if state.io.recv_text == nil {
			return nil, Transport_Error.Not_Configured
		}
		return state.io.recv_text(state.io.user, allocator)
	}
	return ws_socket_recv_text(state, allocator)
}

@(private)
Ws_Message_Kind :: enum {
	Response,
	Notification,
}

@(private, require_results)
ws_classify_message :: proc(data: string) -> (Ws_Message_Kind, bool) {
	if !validate_whole_json(data) {
		return .Response, false
	}
	start := skip_ws(data, 0)
	if start >= len(data) {
		return .Response, false
	}
	if data[start] == '[' {
		return .Response, true
	}
	if data[start] != '{' {
		return .Response, false
	}
	_, has_method := find_field_span(data, start, "method")
	_, has_id := find_field_span(data, start, "id")
	if has_method && !has_id {
		return .Notification, true
	}
	if has_id {
		return .Response, true
	}
	return .Response, false
}

@(private, require_results)
ws_request_is_batch :: proc(data: string) -> bool {
	start := skip_ws(data, 0)
	return start < len(data) && data[start] == '['
}

@(private, require_results)
ws_request_id :: proc(data: string) -> (u64, bool) {
	start := skip_ws(data, 0)
	if start >= len(data) {
		return 0, false
	}
	if data[start] == '[' {
		i := skip_ws(data, start + 1)
		if i >= len(data) || data[i] == ']' {
			return 0, false
		}
		val_end, vok := scan_value(data, i, 0)
		if !vok {
			return 0, false
		}
		return ws_request_id(data[i:val_end])
	}
	if data[start] != '{' {
		return 0, false
	}
	id_span, has_id := find_field_span(data, start, "id")
	if !has_id {
		return 0, false
	}
	return parse_u64_raw(data[id_span.start:id_span.end])
}

@(private, require_results)
ws_response_id :: proc(data: string) -> (u64, bool) {
	start := skip_ws(data, 0)
	if start >= len(data) || data[start] != '{' {
		return 0, false
	}
	id_span, has_id := find_field_span(data, start, "id")
	if !has_id {
		return 0, false
	}
	raw := data[id_span.start:id_span.end]
	if raw == "null" {
		return 0, false
	}
	return parse_u64_raw(raw)
}

@(private, require_results)
ws_queue_notification_frame :: proc(state: ^Ws_State, data: string) -> Error {
	sub_id, result_raw, perr := parse_notification_id(data, state.notification_method, state.raw_subscription_ids, state.allocator)
	if perr != nil {
		return perr
	}
	qerr := subscription_queue_push(&state.queue, Subscription_Notification{sub_id = sub_id, result_raw = result_raw}, state.allocator)
	if qerr != nil {
		delete(sub_id, state.allocator)
		delete(result_raw, state.allocator)
		return qerr
	}
	return nil
}

@(require_results)
ws_transport_send :: proc(t: Ws_Transport, request_bytes: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	state := t.state
	if state == nil {
		return nil, Transport_Error.Not_Configured
	}
	request_text := string(request_bytes)
	if err := ws_state_send_text(state, request_text); err != nil {
		return nil, err
	}
	batch := ws_request_is_batch(request_text)
	req_id, has_req_id := ws_request_id(request_text)
	if !batch && !has_req_id {
		return nil, Decode_Error.Invalid_Id
	}
	for {
		frame, rerr := ws_state_recv_text(state, allocator)
		if rerr != nil {
			return nil, rerr
		}
		data := string(frame)
		mkind, ok := ws_classify_message(data)
		if !ok {
			delete(frame, allocator)
			return nil, Decode_Error.Invalid_Envelope
		}
		switch mkind {
		case .Notification:
			perr := ws_queue_notification_frame(state, data)
			delete(frame, allocator)
			if perr != nil {
				return nil, perr
			}
		case .Response:
			if !batch {
				rid, id_ok := ws_response_id(data)
				if !id_ok || rid != req_id {
					delete(frame, allocator)
					return nil, Decode_Error.Invalid_Id
				}
			}
			return frame, nil
		}
	}
}
