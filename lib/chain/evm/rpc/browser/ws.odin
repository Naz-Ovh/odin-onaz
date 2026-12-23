#+build js
package evm_rpc_browser

import rpc "onaz:chain/evm/rpc"
import "onaz:net/jsonrpc"

// Ws_State is the stable heap state registered under one JS WebSocket handle.
// Opt-in subscription builds add the notification callback fields; default
// builds keep the original state layout and behavior.
when WS_SUBSCRIPTIONS_ENABLED {
	Ws_State :: struct {
		core:                   Adapter_Core,
		url:                    string,
		handle:                 u32,
		notification_user:      rawptr,
		on_notification:        Ws_Notification_Proc,
		max_notification_bytes: u64,
	}
} else {
	Ws_State :: struct {
		core:   Adapter_Core,
		url:    string,
		handle: u32,
	}
}

// Ws_Adapter sends JSON-RPC requests over one browser WebSocket and forwards
// raw response frames to Odin. It reconnects lazily after close/error. The
// zero value is inert; init allocates state and destroy releases it.
Ws_Adapter :: struct {
	state: ^Ws_State,
}

// ws_adapter_init clones url and opens the initial JS WebSocket channel.
// Invalid URLs and missing WebSocket support return Ws_Failed.
@(require_results)
ws_adapter_init :: proc(
	url: string,
	options := Adapter_Options{},
	allocator := context.allocator,
) -> (Ws_Adapter, rpc.Error) {
	if len(url) == 0 {
		return {}, rpc.Transport_Error.Not_Configured
	}
	url_len, url_len_ok := adapter_len_i32(len(url))
	if !url_len_ok {
		return {}, rpc.Decode_Error.Overflow
	}
	state := new(Ws_State, allocator)
	if state == nil {
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state^ = Ws_State{}
	if err := adapter_core_init(&state.core, .Ws, options, allocator); err != nil {
		free(state, allocator)
		return {}, err
	}
	cloned, ok := adapter_clone_string(url, allocator)
	if !ok {
		adapter_core_destroy(&state.core)
		free(state, allocator)
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state.url = cloned
	handle := bridge_ws_open(
		raw_data(cloned),
		url_len,
		state.core.max_response_bytes,
		i32(state.core.capacity),
		state.core.max_pending_bytes,
	)
	if handle == 0 {
		adapter_delete_string(state.url, allocator)
		adapter_core_destroy(&state.core)
		free(state, allocator)
		return {}, rpc.Transport_Error.Ws_Failed
	}
	if !route_register(handle, .Ws, state) {
		bridge_channel_close(handle)
		adapter_delete_string(state.url, allocator)
		adapter_core_destroy(&state.core)
		free(state, allocator)
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state.handle = handle
	return Ws_Adapter{state = state}, nil
}

// ws_adapter_destroy closes the JS socket, releases listeners and storage.
// Safe on a zero adapter and after a deferred release from a fail-all callback.
ws_adapter_destroy :: proc(a: ^Ws_Adapter) {
	if a == nil || a.state == nil {
		return
	}
	state := a.state
	if !adapter_core_request_destroy(&state.core) {
		a.state = nil
		return
	}
	a.state = nil
	ws_state_release(state)
}

@(private)
ws_state_release :: proc(state: ^Ws_State) {
	alloc := state.core.allocator
	if state.handle != 0 {
		_ = route_unregister(state.handle, .Ws)
		bridge_channel_close(state.handle)
		state.handle = 0
	}
	adapter_delete_string(state.url, alloc)
	adapter_core_destroy(&state.core)
	free(state, alloc)
}

// ws_adapter_pending returns the number of in-flight requests.
@(require_results)
ws_adapter_pending :: proc(a: ^Ws_Adapter) -> int {
	if a == nil || a.state == nil {
		return 0
	}
	return rpc.async_session_len(&a.state.core.session)
}

// ws_adapter_begin builds owned request bytes and hands them to the JS
// WebSocket host, which decodes and queues/sends them synchronously.
@(require_results)
ws_adapter_begin :: proc(
	a: ^Ws_Adapter,
	method: string,
	params_json_raw := "",
) -> (u64, rpc.Error) {
	if a == nil || a.state == nil {
		return 0, rpc.Transport_Error.Not_Configured
	}
	state := a.state
	if err := ws_adapter_ensure_channel(state); err != nil {
		return 0, err
	}
	id, request, err := rpc.async_begin(&state.core.session, method, params_json_raw, state.core.allocator)
	if err != nil {
		return 0, err
	}
	return ws_adapter_submit(state, id, request)
}

// ws_adapter_begin_builder is ws_adapter_begin with typed param writers.
@(require_results)
ws_adapter_begin_builder :: proc(
	a: ^Ws_Adapter,
	method: string,
	user: rawptr,
	build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	if a == nil || a.state == nil {
		return 0, rpc.Transport_Error.Not_Configured
	}
	state := a.state
	if err := ws_adapter_ensure_channel(state); err != nil {
		return 0, err
	}
	id, request, err := rpc.async_begin_builder(&state.core.session, method, user, build, state.core.allocator)
	if err != nil {
		return 0, err
	}
	return ws_adapter_submit(state, id, request)
}

// ws_adapter_cancel drops a pending id and removes an unsent queued frame.
// Already-sent requests cannot be recalled; their late reply stays stale.
ws_adapter_cancel :: proc(a: ^Ws_Adapter, id: u64) -> bool {
	if a == nil || a.state == nil {
		return false
	}
	state := a.state
	if !rpc.async_cancel(&state.core.session, id) {
		return false
	}
	if state.handle != 0 {
		bridge_ws_cancel(state.handle, id)
	}
	return true
}

@(private, require_results)
ws_adapter_ensure_channel :: proc(state: ^Ws_State) -> rpc.Error {
	if state.handle != 0 {
		return nil
	}
	url_len, url_len_ok := adapter_len_i32(len(state.url))
	if !url_len_ok {
		return rpc.Decode_Error.Overflow
	}
	handle := bridge_ws_open(
		raw_data(state.url),
		url_len,
		state.core.max_response_bytes,
		i32(state.core.capacity),
		state.core.max_pending_bytes,
	)
	if handle == 0 {
		return rpc.Transport_Error.Ws_Failed
	}
	if !route_register(handle, .Ws, state) {
		bridge_channel_close(handle)
		return rpc.Decode_Error.Allocation_Failed
	}
	state.handle = handle
	return nil
}

@(private, require_results)
ws_adapter_submit :: proc(state: ^Ws_State, id: u64, request: []u8) -> (u64, rpc.Error) {
	// The JS host decodes and queues or sends the text synchronously before
	// returning; ownership stays in Odin and is released here on every path.
	defer delete(request, state.core.allocator)
	body_len, body_len_ok := adapter_len_i32(len(request))
	if !body_len_ok {
		_ = rpc.async_cancel(&state.core.session, id)
		return 0, rpc.Decode_Error.Overflow
	}
	status := bridge_ws_start(state.handle, id, raw_data(request), body_len)
	if status == BRIDGE_OK {
		return id, nil
	}
	_ = rpc.async_cancel(&state.core.session, id)
	return 0, rpc.Error(bridge_status_to_error(status))
}

@(private)
ws_state_fail_channel :: proc(state: ^Ws_State, transport_err: rpc.Transport_Error) {
	// Close and unregister the JS channel before any failure callback runs;
	// callbacks may safely reconnect the adapter.
	handle := state.handle
	if handle != 0 {
		bridge_channel_close(handle)
		_ = route_unregister(handle, .Ws)
		state.handle = 0
	}
	status := transport_err
	if status == .None {
		status = .Ws_Failed
	}
	adapter_fail_all(&state.core, status)
}

@(private)
ws_state_frame :: proc(state: ^Ws_State, frame: string) {
	if !jsonrpc.validate_whole_json(frame) {
		ws_state_fail_channel(state, .Ws_Failed)
		return
	}
	start := jsonrpc.skip_ws(frame, 0)
	if start >= len(frame) || frame[start] != '{' {
		ws_state_fail_channel(state, .Ws_Failed)
		return
	}
	id_span, has_id := jsonrpc.find_field_span(frame, start, "id")
	if !has_id {
		// Only a well-formed JSON-RPC notification (string method, no
		// result/error) without an id is ignored. Other id-less objects are
		// malformed frames and close the channel.
		method_span, has_method := jsonrpc.find_field_span(frame, start, "method")
		if !has_method {
			ws_state_fail_channel(state, .Ws_Failed)
			return
		}
		method_end, method_ok := jsonrpc.scan_string(frame, method_span.start)
		if !method_ok || method_end != method_span.end {
			ws_state_fail_channel(state, .Ws_Failed)
			return
		}
		_, has_result := jsonrpc.find_field_span(frame, start, "result")
		_, has_error := jsonrpc.find_field_span(frame, start, "error")
		when WS_SUBSCRIPTIONS_ENABLED {
			if ws_subscription_notify_enabled(state) {
				method_raw := frame[method_span.start:method_span.end]
				if ws_subscription_method_is_eth(method_raw, state.core.allocator) {
					ws_subscription_deliver(state, frame)
					return
				}
			}
		}
		if has_result || has_error {
			ws_state_fail_channel(state, .Ws_Failed)
			return
		}
		return
	}
	id, ok := jsonrpc.parse_u64_raw(frame[id_span.start:id_span.end])
	if !ok {
		ws_state_fail_channel(state, .Ws_Failed)
		return
	}
	_, has_result := jsonrpc.find_field_span(frame, start, "result")
	_, has_error := jsonrpc.find_field_span(frame, start, "error")
	if has_result == has_error {
		// A response must have exactly one of result or error.
		ws_state_fail_channel(state, .Ws_Failed)
		return
	}
	_ = adapter_deliver_complete(&state.core, id, frame)
}

@(private)
ws_state_closed :: proc(state: ^Ws_State, transport_err: rpc.Transport_Error) {
	if state.handle != 0 {
		_ = route_unregister(state.handle, .Ws)
		state.handle = 0
	}
	status := transport_err
	if status == .None {
		status = .Ws_Failed
	}
	adapter_fail_all(&state.core, status)
}
