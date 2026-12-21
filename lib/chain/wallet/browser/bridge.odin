#+build js
package wallet_browser

import "base:runtime"

// Minimal JS bridge ABI. host.js installs import module "onaz_wallet_bridge"
// and calls the exported onaz_wallet_browser_* procs. Every JS-to-Odin entry
// receives the hidden default context pointer as its trailing argument.

foreign import wallet_bridge_lib "onaz_wallet_bridge"

foreign wallet_bridge_lib {
	bridge_wallet_open :: proc "contextless" (
		database_ptr: rawptr,
		database_len: i32,
		slot_ptr:     rawptr,
		slot_len:     i32,
		max_bytes:    u64,
	) -> u32 ---
	bridge_wallet_close :: proc "contextless" (handle: u32) ---
	bridge_wallet_load :: proc "contextless" (handle: u32, op_id: u64) -> i32 ---
	bridge_wallet_save :: proc "contextless" (
		handle:            u32,
		op_id:             u64,
		blob_ptr:          rawptr,
		blob_len:          i32,
		expected_revision: u64,
	) -> i32 ---
}

@(private)
Route_Entry :: struct {
	handle: u32,
	state:  ^Wallet_Storage_State,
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
route_register :: proc(handle: u32, state: ^Wallet_Storage_State) -> bool {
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
	if _, err := append(&route_entries, Route_Entry{handle = handle, state = state}); err != nil {
		return false
	}
	return true
}

@(private)
route_unregister :: proc(handle: u32) -> bool {
	if handle == 0 {
		return false
	}
	for i in 0 ..< len(route_entries) {
		if route_entries[i].handle == handle {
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
route_find :: proc(handle: u32) -> ^Wallet_Storage_State {
	if handle == 0 {
		return nil
	}
	for entry in route_entries {
		if entry.handle == handle {
			return entry.state
		}
	}
	return nil
}

// onaz_wallet_browser_alloc allocates a bounded JS-to-Odin transfer buffer
// for a load completion. Ownership transfers to the Odin deliver path, which
// frees the exact base pointer once after the callback. Alignment is one byte
// (u8 slice) and the span lives in wasm linear memory until free.
@(export, link_name="onaz_wallet_browser_alloc")
wallet_browser_alloc_bytes :: proc(size: i32) -> rawptr {
	if size <= 0 || size > i32(MAX_BLOB_BYTES) {
		return nil
	}
	data, err := make([]u8, int(size), context.allocator)
	if err != nil {
		return nil
	}
	return raw_data(data)
}

// onaz_wallet_browser_free releases one prior alloc result. Callers must pass
// the exact allocation base and its size; size is bounded before any pointer
// slice conversion so a corrupt transfer cannot construct an unbounded span.
@(export, link_name="onaz_wallet_browser_free")
wallet_browser_free_bytes :: proc(ptr: rawptr, size: i32) {
	if ptr == nil || size <= 0 || size > i32(MAX_BLOB_BYTES) {
		return
	}
	data := ([^]u8)(ptr)[:int(size)]
	delete(data, context.allocator)
}

// onaz_wallet_browser_deliver consumes one terminal JS result. ptr must be an
// exact onaz_wallet_browser_alloc base (or nil for len 0), aligned for bytes;
// its span lives in wasm linear memory and is borrowed only during the Odin
// callback before being freed once here. Check length before building a slice;
// stale or unknown ids release the transfer without invoking the callback.
@(export, link_name="onaz_wallet_browser_deliver")
wallet_browser_deliver :: proc(
	handle: u32,
	op_id: u64,
	status: i32,
	revision: u64,
	ptr: rawptr,
	len: i32,
) {
	if len < 0 || len > i32(MAX_BLOB_BYTES) || (len > 0 && ptr == nil) {
		return
	}
	state := route_find(handle)
	if state == nil {
		if ptr != nil && len > 0 {
			wallet_browser_free_bytes(ptr, len)
		}
		return
	}
	owned := ptr != nil && len > 0
	defer if owned {
		wallet_browser_free_bytes(ptr, len)
	}
	if u64(len) > state.max_bytes {
		wallet_storage_deliver_op(state, op_id, i32(Status.Too_Large), 0, nil)
		return
	}
	data: []u8
	if owned {
		data = ([^]u8)(ptr)[:int(len)]
	}
	wallet_storage_deliver_op(state, op_id, status, revision, data)
}
