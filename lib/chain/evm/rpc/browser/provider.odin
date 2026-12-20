#+build js
package evm_rpc_browser

import rpc "onaz:chain/evm/rpc"

// Provider_State is the stable heap state registered under one JS channel.
Provider_State :: struct {
	core:   Adapter_Core,
	handle: u32,
}

// Provider_Adapter forwards JSON-RPC requests to an injected EIP-1193
// provider (globalThis.ethereum or a host-supplied provider). The zero value
// is inert; init allocates state and destroy releases it. Move-only.
Provider_Adapter :: struct {
	state: ^Provider_State,
}

// provider_adapter_init opens a provider channel. It returns
// Transport_Error.Not_Configured when the host has no injected provider.
@(require_results)
provider_adapter_init :: proc(
	options := Adapter_Options{},
	allocator := context.allocator,
) -> (Provider_Adapter, rpc.Error) {
	state := new(Provider_State, allocator)
	if state == nil {
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state^ = Provider_State{}
	if err := adapter_core_init(&state.core, .Provider, options, allocator); err != nil {
		free(state, allocator)
		return {}, err
	}
	handle := bridge_provider_open(state.core.max_response_bytes, i32(state.core.capacity))
	if handle == 0 {
		adapter_core_destroy(&state.core)
		free(state, allocator)
		return {}, rpc.Transport_Error.Not_Configured
	}
	if !route_register(handle, .Provider, state) {
		bridge_channel_close(handle)
		adapter_core_destroy(&state.core)
		free(state, allocator)
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state.handle = handle
	return Provider_Adapter{state = state}, nil
}

// provider_adapter_destroy unregisters the JS channel and releases storage;
// late provider promises are discarded by the host. Safe on a zero adapter
// and after a deferred release from a fail-all callback.
provider_adapter_destroy :: proc(a: ^Provider_Adapter) {
	if a == nil || a.state == nil {
		return
	}
	state := a.state
	if !adapter_core_request_destroy(&state.core) {
		a.state = nil
		return
	}
	a.state = nil
	provider_state_release(state)
}

@(private)
provider_state_release :: proc(state: ^Provider_State) {
	alloc := state.core.allocator
	if state.handle != 0 {
		_ = route_unregister(state.handle, .Provider)
		bridge_channel_close(state.handle)
		state.handle = 0
	}
	adapter_core_destroy(&state.core)
	free(state, alloc)
}

// provider_adapter_pending returns the number of in-flight requests.
@(require_results)
provider_adapter_pending :: proc(a: ^Provider_Adapter) -> int {
	if a == nil || a.state == nil {
		return 0
	}
	return rpc.async_session_len(&a.state.core.session)
}

// provider_adapter_begin builds owned request bytes with async_begin and hands
// them to the provider host, releasing them once consumed.
@(require_results)
provider_adapter_begin :: proc(
	a: ^Provider_Adapter,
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
	return provider_adapter_submit(state, id, request)
}

// provider_adapter_begin_builder is provider_adapter_begin with typed writers.
@(require_results)
provider_adapter_begin_builder :: proc(
	a: ^Provider_Adapter,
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
	return provider_adapter_submit(state, id, request)
}

// provider_adapter_cancel drops a pending id and discards its late reply.
// EIP-1193 has no request abort, so the provider promise keeps running.
provider_adapter_cancel :: proc(a: ^Provider_Adapter, id: u64) -> bool {
	if a == nil || a.state == nil {
		return false
	}
	state := a.state
	if !rpc.async_cancel(&state.core.session, id) {
		return false
	}
	bridge_provider_cancel(state.handle, id)
	return true
}

@(private, require_results)
provider_adapter_submit :: proc(state: ^Provider_State, id: u64, request: []u8) -> (u64, rpc.Error) {
	// The JS host parses the request synchronously before returning; ownership
	// stays in Odin and is released here on every path.
	defer delete(request, state.core.allocator)
	body_len, body_len_ok := adapter_len_i32(len(request))
	if !body_len_ok {
		_ = rpc.async_cancel(&state.core.session, id)
		return 0, rpc.Decode_Error.Overflow
	}
	status := bridge_provider_start(state.handle, id, raw_data(request), body_len)
	if status == BRIDGE_OK {
		return id, nil
	}
	_ = rpc.async_cancel(&state.core.session, id)
	return 0, rpc.Error(bridge_status_to_error(status))
}

@(private)
provider_state_deliver :: proc(state: ^Provider_State, id: u64, status: i32, response: string) {
	if status == BRIDGE_OK {
		_ = adapter_deliver_complete(&state.core, id, response)
		return
	}
	_ = adapter_deliver_failure(&state.core, id, bridge_status_to_error(status))
}
