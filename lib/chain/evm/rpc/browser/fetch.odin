#+build js
package evm_rpc_browser

import rpc "onaz:chain/evm/rpc"

// Fetch_State is the stable heap state registered under one JS channel handle.
Fetch_State :: struct {
	core:   Adapter_Core,
	url:    string,
	handle: u32,
}

// Fetch_Adapter posts JSON-RPC requests with browser fetch(). The zero value
// is inert; init allocates state and destroy releases it. Move-only.
Fetch_Adapter :: struct {
	state: ^Fetch_State,
}

// fetch_adapter_init clones url and opens a JS fetch channel bounded by
// options.capacity pending requests and options.max_response_bytes.
@(require_results)
fetch_adapter_init :: proc(
	url: string,
	options := Adapter_Options{},
	allocator := context.allocator,
) -> (Fetch_Adapter, rpc.Error) {
	if len(url) == 0 {
		return {}, rpc.Transport_Error.Not_Configured
	}
	url_len, url_len_ok := adapter_len_i32(len(url))
	if !url_len_ok {
		return {}, rpc.Decode_Error.Overflow
	}
	state := new(Fetch_State, allocator)
	if state == nil {
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state^ = Fetch_State{}
	if err := adapter_core_init(&state.core, .Fetch, options, allocator); err != nil {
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
	handle := bridge_fetch_open(
		raw_data(cloned),
		url_len,
		state.core.max_response_bytes,
		i32(state.core.capacity),
	)
	if handle == 0 {
		adapter_delete_string(state.url, allocator)
		adapter_core_destroy(&state.core)
		free(state, allocator)
		return {}, rpc.Transport_Error.Not_Configured
	}
	if !route_register(handle, .Fetch, state) {
		bridge_channel_close(handle)
		adapter_delete_string(state.url, allocator)
		adapter_core_destroy(&state.core)
		free(state, allocator)
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state.handle = handle
	return Fetch_Adapter{state = state}, nil
}

// fetch_adapter_destroy aborts in-flight fetches, unregisters the JS channel
// and releases adapter storage. Safe on a zero adapter and after a deferred
// release from a fail-all callback.
fetch_adapter_destroy :: proc(a: ^Fetch_Adapter) {
	if a == nil || a.state == nil {
		return
	}
	state := a.state
	if !adapter_core_request_destroy(&state.core) {
		a.state = nil
		return
	}
	a.state = nil
	fetch_state_release(state)
}

@(private)
fetch_state_release :: proc(state: ^Fetch_State) {
	alloc := state.core.allocator
	if state.handle != 0 {
		_ = route_unregister(state.handle, .Fetch)
		bridge_channel_close(state.handle)
		state.handle = 0
	}
	adapter_delete_string(state.url, alloc)
	adapter_core_destroy(&state.core)
	free(state, alloc)
}

// fetch_adapter_pending returns the number of in-flight requests.
@(require_results)
fetch_adapter_pending :: proc(a: ^Fetch_Adapter) -> int {
	if a == nil || a.state == nil {
		return 0
	}
	return rpc.async_session_len(&a.state.core.session)
}

// fetch_adapter_begin builds owned request bytes with async_begin, hands them
// to the JS fetch host, and releases them once the host consumed them.
@(require_results)
fetch_adapter_begin :: proc(
	a: ^Fetch_Adapter,
	method: string,
	params_json_raw := "",
) -> (u64, rpc.Error) {
	if a == nil || a.state == nil {
		return 0, rpc.Transport_Error.Not_Configured
	}
	state := a.state
	id, request, err := rpc.async_begin(&state.core.session, method, params_json_raw, state.core.allocator)
	if err != nil {
		return 0, err
	}
	return fetch_adapter_submit(state, id, request)
}

// fetch_adapter_begin_builder is fetch_adapter_begin with typed param writers.
@(require_results)
fetch_adapter_begin_builder :: proc(
	a: ^Fetch_Adapter,
	method: string,
	user: rawptr,
	build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	if a == nil || a.state == nil {
		return 0, rpc.Transport_Error.Not_Configured
	}
	state := a.state
	id, request, err := rpc.async_begin_builder(&state.core.session, method, user, build, state.core.allocator)
	if err != nil {
		return 0, err
	}
	return fetch_adapter_submit(state, id, request)
}

// fetch_adapter_cancel drops a pending id and aborts its browser fetch. It
// returns false when id was not pending; late replies stay stale.
fetch_adapter_cancel :: proc(a: ^Fetch_Adapter, id: u64) -> bool {
	if a == nil || a.state == nil {
		return false
	}
	state := a.state
	if !rpc.async_cancel(&state.core.session, id) {
		return false
	}
	bridge_fetch_cancel(state.handle, id)
	return true
}

@(private, require_results)
fetch_adapter_submit :: proc(state: ^Fetch_State, id: u64, request: []u8) -> (u64, rpc.Error) {
	// The JS host copies or consumes request bytes synchronously before
	// returning; ownership stays in Odin and is released here on every path.
	defer delete(request, state.core.allocator)
	body_len, body_len_ok := adapter_len_i32(len(request))
	if !body_len_ok {
		_ = rpc.async_cancel(&state.core.session, id)
		return 0, rpc.Decode_Error.Overflow
	}
	status := bridge_fetch_start(state.handle, id, raw_data(request), body_len)
	if status == BRIDGE_OK {
		return id, nil
	}
	_ = rpc.async_cancel(&state.core.session, id)
	return 0, rpc.Error(bridge_status_to_error(status))
}

@(private)
fetch_state_deliver :: proc(state: ^Fetch_State, id: u64, status: i32, response: string) {
	if status == BRIDGE_OK {
		_ = adapter_deliver_complete(&state.core, id, response)
		return
	}
	_ = adapter_deliver_failure(&state.core, id, bridge_status_to_error(status))
}
