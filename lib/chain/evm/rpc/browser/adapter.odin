#+build js
package evm_rpc_browser

import "base:runtime"
import rpc "onaz:chain/evm/rpc"

// Adapter_Event_Proc receives one terminal event. result and err are borrowed
// for the callback only; clone result or error_destroy(err) to keep them.
// Do not destroy the adapter from inside its callback.
Adapter_Event_Proc :: proc(user: rawptr, event: Adapter_Event)

// Adapter_Event describes one completed or failed request. On success err is
// nil and result is the raw JSON result text. On failure result is empty and
// err carries the transport, RPC or decode failure.
Adapter_Event :: struct {
	id:     u64,
	result: string,
	err:    rpc.Error,
}

// Adapter_Options configures a browser adapter. capacity and
// max_response_bytes default to the Async_Session defaults when zero.
// max_pending_bytes bounds WebSocket outbound queued or buffered bytes
// (DEFAULT_BROWSER_PENDING_BYTES when zero); fetch and provider copies are
// synchronous and do not queue in the host.
Adapter_Options :: struct {
	capacity:           int,
	max_response_bytes: u64,
	max_pending_bytes:  u64,
	user:               rawptr,
	on_event:           Adapter_Event_Proc,
}

// DEFAULT_BROWSER_PENDING_BYTES bounds WebSocket bytes held by the host.
DEFAULT_BROWSER_PENDING_BYTES :: u64(4 * 1024 * 1024)

@(private)
Adapter_Kind :: enum u8 {
	Fetch,
	Ws,
	Provider,
}

@(private)
Adapter_Core :: struct {
	session:            rpc.Async_Session,
	allocator:          runtime.Allocator,
	user:               rawptr,
	on_event:           Adapter_Event_Proc,
	kind:               Adapter_Kind,
	capacity:           int,
	max_response_bytes: u64,
	max_pending_bytes:  u64,
	fanout_depth:       int,
	destroy_requested:  bool,
}

@(private, require_results)
adapter_len_i32 :: proc(length: int) -> (i32, bool) {
	if length < 0 || u64(length) > u64(max(i32)) {
		return 0, false
	}
	return i32(length), true
}

@(private, require_results)
adapter_core_init :: proc(
	core: ^Adapter_Core,
	kind: Adapter_Kind,
	options: Adapter_Options,
	allocator: runtime.Allocator,
) -> rpc.Error {
	limit := options.max_response_bytes
	if limit == 0 {
		limit = rpc.DEFAULT_MAX_RESPONSE_BYTES
	}
	pending_limit := options.max_pending_bytes
	if pending_limit == 0 {
		pending_limit = DEFAULT_BROWSER_PENDING_BYTES
	}
	// Byte lengths cross the JS bridge and Odin callbacks as i32. Reject
	// options that cannot fit before allocating or opening a JS channel.
	if limit > u64(max(i32)) || pending_limit > u64(max(i32)) {
		return rpc.Decode_Error.Overflow
	}
	session, err := rpc.async_session_init(options.capacity, allocator, limit)
	if err != nil {
		return err
	}
	core^ = Adapter_Core{
		session            = session,
		allocator          = allocator,
		user               = options.user,
		on_event           = options.on_event,
		kind               = kind,
		capacity           = rpc.async_session_capacity(&session),
		max_response_bytes = limit,
		max_pending_bytes  = pending_limit,
	}
	return nil
}

@(private)
adapter_core_destroy :: proc(core: ^Adapter_Core) {
	rpc.async_session_destroy(&core.session)
}

@(private)
adapter_emit :: proc(core: ^Adapter_Core, id: u64, result: string, err: rpc.Error) {
	alloc := core.allocator
	user := core.user
	callback := core.on_event
	if callback != nil {
		callback(user, Adapter_Event{id = id, result = result, err = err})
	}
	if len(result) > 0 {
		delete(result, alloc)
	}
	err_copy := err
	rpc.error_destroy(&err_copy, alloc)
}

// adapter_deliver_complete feeds a borrowed response through async_complete.
// Stale ids are ignored without a callback; a pending id is always consumed.
@(private, require_results)
adapter_deliver_complete :: proc(core: ^Adapter_Core, id: u64, response: string) -> bool {
	result, err := rpc.async_complete(&core.session, id, response, core.allocator)
	if err == rpc.Transport_Error.Not_Found {
		return false
	}
	adapter_emit(core, id, result, err)
	return true
}

// adapter_deliver_failure consumes a pending id through async_fail. Stale ids
// are ignored and report false.
@(private, require_results)
adapter_deliver_failure :: proc(core: ^Adapter_Core, id: u64, transport_err: rpc.Transport_Error) -> bool {
	status := transport_err
	if status == .None {
		status = .Custom_Failed
	}
	failed_id_err: rpc.Error = status
	failed := rpc.async_fail(&core.session, id, failed_id_err)
	if failed == rpc.Transport_Error.Not_Found {
		return false
	}
	adapter_emit(core, id, "", failed)
	return true
}

// adapter_core_request_destroy returns true when the caller may release state
// immediately. During fail-all fan-out it defers release because callbacks may
// destroy the adapter; the wrapper is zeroed immediately and the fan-out
// finalizes the heap state after its last callback.
@(private, require_results)
adapter_core_request_destroy :: proc(core: ^Adapter_Core) -> bool {
	if core.fanout_depth > 0 {
		core.destroy_requested = true
		return false
	}
	return true
}

@(private)
adapter_release_deferred :: proc(core: ^Adapter_Core) {
	// Adapter_Core is the first field of every adapter state, so the state
	// address equals the core address; the matching kind selects its release.
	switch core.kind {
	case .Fetch:
		fetch_state_release((^Fetch_State)(core))
	case .Ws:
		ws_state_release((^Ws_State)(core))
	case .Provider:
		provider_state_release((^Provider_State)(core))
	}
}

// adapter_fail_all fails every id pending when fan-out starts without any
// allocation. Ids are monotonic, so newly issued reentrant requests have
// id >= limit_id and are preserved. The deferred release keeps core alive if a
// callback destroys its adapter, then delivers every old failure first.
@(private)
adapter_fail_all :: proc(core: ^Adapter_Core, transport_err: rpc.Transport_Error) {
	limit_id := core.session.next_id
	if limit_id == 0 {
		limit_id = 1
	}
	core.fanout_depth += 1
	defer {
		core.fanout_depth -= 1
		if core.fanout_depth == 0 && core.destroy_requested {
			adapter_release_deferred(core)
		}
	}
	for {
		victim: u64 = 0
		found := false
		count := core.session.count
		for i in 0 ..< count {
			id := core.session.pending[i]
			if id != 0 && id < limit_id {
				victim = id
				found = true
				break
			}
		}
		if !found {
			break
		}
		_ = adapter_deliver_failure(core, victim, transport_err)
	}
}

@(private, require_results)
adapter_clone_string :: proc(value: string, allocator: runtime.Allocator) -> (string, bool) {
	if len(value) == 0 {
		return "", true
	}
	out, err := make([]u8, len(value), allocator)
	if err != nil {
		return "", false
	}
	copy(out, value)
	return string(out), true
}

@(private)
adapter_delete_string :: proc(value: string, allocator: runtime.Allocator) {
	if len(value) > 0 {
		delete(value, allocator)
	}
}
