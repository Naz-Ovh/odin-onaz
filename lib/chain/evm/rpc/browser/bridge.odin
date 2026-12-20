#+build js
package evm_rpc_browser

import "base:runtime"
import rpc "onaz:chain/evm/rpc"

// Minimal JS bridge ABI. The checked-in host.js installs module
// "onaz_rpc_bridge" and calls the exported onaz_rpc_browser_* procedures.
// Every Odin runtime entry called from JS receives the default context
// pointer as its hidden trailing argument.

foreign import bridge_lib "onaz_rpc_bridge"

foreign bridge_lib {
	bridge_fetch_open :: proc "contextless" (
		url_ptr: rawptr,
		url_len: i32,
		max_response_bytes: u64,
		capacity: i32,
	) -> u32 ---
	bridge_ws_open :: proc "contextless" (
		url_ptr: rawptr,
		url_len: i32,
		max_response_bytes: u64,
		capacity: i32,
		max_pending_bytes: u64,
	) -> u32 ---
	bridge_provider_open :: proc "contextless" (max_response_bytes: u64, capacity: i32) -> u32 ---
	bridge_channel_close :: proc "contextless" (handle: u32) ---
	bridge_fetch_start :: proc "contextless" (handle: u32, request_id: u64, body_ptr: rawptr, body_len: i32) -> i32 ---
	bridge_fetch_cancel :: proc "contextless" (handle: u32, request_id: u64) ---
	bridge_ws_start :: proc "contextless" (handle: u32, request_id: u64, body_ptr: rawptr, body_len: i32) -> i32 ---
	bridge_ws_cancel :: proc "contextless" (handle: u32, request_id: u64) ---
	bridge_provider_start :: proc "contextless" (handle: u32, request_id: u64, body_ptr: rawptr, body_len: i32) -> i32 ---
	bridge_provider_cancel :: proc "contextless" (handle: u32, request_id: u64) ---
}

@(private)
BRIDGE_OK :: i32(0)
@(private)
BRIDGE_HTTP_FAILED :: i32(1)
@(private)
BRIDGE_HTTP_STATUS :: i32(2)
@(private)
BRIDGE_RESPONSE_TOO_LARGE :: i32(3)
@(private)
BRIDGE_WS_FAILED :: i32(4)
@(private)
BRIDGE_CUSTOM_FAILED :: i32(5)
@(private)
BRIDGE_NOT_CONFIGURED :: i32(6)
@(private)
BRIDGE_QUEUE_FULL :: i32(7)

@(private, require_results)
bridge_status_to_error :: proc(status: i32) -> rpc.Transport_Error {
	switch status {
	case BRIDGE_OK:
		return .None
	case BRIDGE_HTTP_FAILED:
		return .Http_Failed
	case BRIDGE_HTTP_STATUS:
		return .Http_Status
	case BRIDGE_RESPONSE_TOO_LARGE:
		return .Response_Too_Large
	case BRIDGE_WS_FAILED:
		return .Ws_Failed
	case BRIDGE_CUSTOM_FAILED:
		return .Custom_Failed
	case BRIDGE_NOT_CONFIGURED:
		return .Not_Configured
	case BRIDGE_QUEUE_FULL:
		return .Subscription_Queue_Full
	case:
		return .Custom_Failed
	}
}

@(private)
Route_Kind :: enum u8 {
	Fetch,
	Ws,
	Provider,
}

@(private)
Route_Entry :: struct {
	handle: u32,
	kind:   Route_Kind,
	state:  rawptr,
}

@(private)
route_entries: [dynamic]Route_Entry

@(private)
route_allocator: runtime.Allocator

@(private, require_results)
route_alloc :: proc() -> runtime.Allocator {
	if route_allocator.procedure == nil {
		route_allocator = runtime.default_context().allocator
	}
	return route_allocator
}

@(private, require_results)
route_register :: proc(handle: u32, kind: Route_Kind, state: rawptr) -> bool {
	if handle == 0 || state == nil {
		return false
	}
	for entry in route_entries {
		if entry.handle == handle {
			return false
		}
	}
	alloc := route_alloc()
	if route_entries.allocator.procedure == nil {
		route_entries.allocator = alloc
	}
	if _, err := append(&route_entries, Route_Entry{handle = handle, kind = kind, state = state}); err != nil {
		return false
	}
	return true
}

@(private)
route_unregister :: proc(handle: u32, kind: Route_Kind) -> bool {
	if handle == 0 {
		return false
	}
	for i in 0 ..< len(route_entries) {
		if route_entries[i].handle == handle && route_entries[i].kind == kind {
			last := len(route_entries) - 1
			route_entries[i] = route_entries[last]
			_ = pop(&route_entries)
			if len(route_entries) == 0 {
				delete(route_entries)
				route_entries = nil
			}
			return true
		}
	}
	return false
}

@(private, require_results)
route_find :: proc(handle: u32) -> (Route_Kind, rawptr, bool) {
	if handle == 0 {
		return .Fetch, nil, false
	}
	for entry in route_entries {
		if entry.handle == handle {
			return entry.kind, entry.state, true
		}
	}
	return .Fetch, nil, false
}

@(export, link_name="onaz_rpc_browser_alloc")
browser_alloc_bytes :: proc (size: i32) -> rawptr {
	if size <= 0 {
		return nil
	}
	data, err := make([]u8, int(size), context.allocator)
	if err != nil {
		return nil
	}
	return raw_data(data)
}

@(export, link_name="onaz_rpc_browser_free")
browser_free_bytes :: proc (ptr: rawptr, size: i32) {
	if ptr == nil || size <= 0 {
		return
	}
	// Base and size match a prior browser_alloc_bytes call from the same host.
	data := ([^]u8)(ptr)[:int(size)]
	delete(data, context.allocator)
}

@(export, link_name="onaz_rpc_browser_deliver")
browser_deliver_response :: proc (
	handle: u32,
	request_id: u64,
	status: i32,
	ptr: rawptr,
	len: i32,
) {
	if len < 0 {
		return
	}
	if len > 0 && ptr == nil {
		return
	}
	data: []u8
	owned := ptr != nil && len > 0
	if owned {
		// JS allocated this transfer buffer with browser_alloc_bytes.
		data = ([^]u8)(ptr)[:int(len)]
	}
	defer if owned {
		delete(data, context.allocator)
	}
	kind, state, found := route_find(handle)
	if !found {
		return
	}
	response := string(data)
	switch kind {
	case .Fetch:
		fetch_state_deliver((^Fetch_State)(state), request_id, status, response)
	case .Provider:
		provider_state_deliver((^Provider_State)(state), request_id, status, response)
	case .Ws:
		// WebSocket frames use onaz_rpc_browser_ws_frame.
	}
}

@(export, link_name="onaz_rpc_browser_ws_frame")
browser_ws_frame :: proc (handle: u32, ptr: rawptr, len: i32) {
	if len < 0 {
		return
	}
	if len > 0 && ptr == nil {
		return
	}
	data: []u8
	owned := ptr != nil && len > 0
	if owned {
		// JS allocated this transfer buffer with browser_alloc_bytes.
		data = ([^]u8)(ptr)[:int(len)]
	}
	defer if owned {
		delete(data, context.allocator)
	}
	kind, state, found := route_find(handle)
	if !found || kind != .Ws {
		return
	}
	ws_state_frame((^Ws_State)(state), string(data))
}

@(export, link_name="onaz_rpc_browser_ws_closed")
browser_ws_closed :: proc (handle: u32, status: i32) {
	kind, state, found := route_find(handle)
	if !found || kind != .Ws {
		return
	}
	ws_state_closed((^Ws_State)(state), bridge_status_to_error(status))
}
