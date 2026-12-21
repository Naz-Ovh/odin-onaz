#+build js
package evm_rpc_browser

import "base:runtime"
import "core:encoding/endian"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Provider events are an explicit opt-in build feature. Without the define
// this file emits no extra exports, imports, state or code into WASM modules.
@(private)
PROVIDER_EVENTS_ENABLED :: #config(EVM_PROVIDER_EVENTS, false)

when !PROVIDER_EVENTS_ENABLED {
	// Keeps imports checked without producing runtime code or state.
	@(private)
	Provider_Events_Disabled_Marker :: struct {
		allocator: runtime.Allocator,
		error:     rpc.Error,
		address:   types.Address,
		order:     endian.Byte_Order,
	}
}

when PROVIDER_EVENTS_ENABLED {

// DEFAULT_PROVIDER_EVENT_BYTES bounds provider event payloads when
// Provider_Event_Options.max_event_bytes is zero.
DEFAULT_PROVIDER_EVENT_BYTES :: 4 * 1024 * 1024

// Provider_Event_Kind identifies one supported EIP-1193 provider event.
Provider_Event_Kind :: enum u8 {
	Connect,
	Disconnect,
	Accounts_Changed,
	Chain_Changed,
	Message,
}

// Provider_Event_Mask selects which events a session subscribes to.
Provider_Event_Mask :: bit_set[Provider_Event_Kind]

// Provider_Event_Failure_Kind classifies an event that was not delivered.
// Invalid events, oversize payloads, dropped reentrant emits and host
// allocation failures are reported through the normal event callback with
// failure set; normal events leave failure nil.
Provider_Event_Failure_Kind :: enum u8 {
	Invalid_Event,
	Event_Too_Large,
	Reentrant_Dropped,
	Allocation_Failed,
}

// Provider_Event is a borrowed callback-only view of one provider event or
// failure. accounts, message_type and message_data are only valid during the
// callback; chain_id is set only for Connect and Chain_Changed events. On a
// failure event kind identifies the originating subscription and failure is
// set while all payload fields are empty.
Provider_Event :: struct {
	kind:         Provider_Event_Kind,
	chain_id:     Maybe(u64),
	accounts:     []types.Address,
	error_code:   i64,
	message_type: string,
	message_data: string,
	failure:      Maybe(Provider_Event_Failure_Kind),
}

// Provider_Event_Proc receives one synchronous borrowed provider event or
// failure notification. Failure notifications are delivered iteratively after
// an event callback returns, never recursively inside it.
Provider_Event_Proc :: proc(user: rawptr, event: Provider_Event)

// Provider_Event_Options configures an explicit event session. mask selects
// subscriptions (empty subscribes to none). max_event_bytes zero uses
// DEFAULT_PROVIDER_EVENT_BYTES; negative fails Wrong_Type, > max(i32) Overflow.
Provider_Event_Options :: struct {
	user:            rawptr,
	on_event:        Provider_Event_Proc,
	mask:            Provider_Event_Mask,
	max_event_bytes: int,
}

// Provider_Event_Session is a move-only handle for an explicit event
// subscription. The zero value is inert and safe to close. The caller still
// owns closing it even if the provider adapter is destroyed first.
Provider_Event_Session :: struct {
	state: ^Provider_Event_State,
}

@(private)
Provider_Event_State :: struct {
	allocator:       runtime.Allocator,
	handle:          u32,
	user:            rawptr,
	on_event:        Provider_Event_Proc,
	mask:            Provider_Event_Mask,
	max_event_bytes: int,
	inflight:        int,
	close_requested: bool,
}

@(private)
Provider_Event_Route :: struct {
	handle: u32,
	state:  ^Provider_Event_State,
}

@(private)
PROVIDER_EVENT_HEADER_SIZE :: 32

@(private)
PROVIDER_EVENT_VERSION :: u8(1)

@(private)
provider_event_routes: [dynamic]Provider_Event_Route

@(private)
provider_event_routes_allocator: runtime.Allocator

foreign import provider_events_bridge_lib "onaz_rpc_bridge"

foreign provider_events_bridge_lib {
	bridge_provider_event_open :: proc "contextless" (
		provider_handle: u32,
		mask: u32,
		max_event_bytes: i32,
	) -> i32 ---
	bridge_provider_event_close :: proc "contextless" (event_handle: u32) ---
}

@(private, require_results)
provider_event_route_alloc :: proc() -> runtime.Allocator {
	if provider_event_routes_allocator.procedure == nil {
		provider_event_routes_allocator = runtime.default_context().allocator
	}
	return provider_event_routes_allocator
}

@(private, require_results)
provider_event_route_register :: proc(handle: u32, state: ^Provider_Event_State) -> bool {
	if handle == 0 || state == nil {
		return false
	}
	for entry in provider_event_routes {
		if entry.handle == handle {
			return false
		}
	}
	alloc := provider_event_route_alloc()
	if provider_event_routes.allocator.procedure == nil {
		provider_event_routes.allocator = alloc
	}
	if _, err := append(&provider_event_routes, Provider_Event_Route{handle = handle, state = state}); err != nil {
		return false
	}
	return true
}

@(private)
provider_event_route_remove :: proc(handle: u32) -> bool {
	if handle == 0 {
		return false
	}
	for i in 0 ..< len(provider_event_routes) {
		if provider_event_routes[i].handle == handle {
			last := len(provider_event_routes) - 1
			provider_event_routes[i] = provider_event_routes[last]
			_ = pop(&provider_event_routes)
			if len(provider_event_routes) == 0 {
				delete(provider_event_routes)
				provider_event_routes = nil
			}
			return true
		}
	}
	return false
}

@(private, require_results)
provider_event_route_find :: proc(handle: u32) -> ^Provider_Event_State {
	if handle == 0 {
		return nil
	}
	for entry in provider_event_routes {
		if entry.handle == handle {
			return entry.state
		}
	}
	return nil
}

@(private, require_results)
provider_event_mask_bits :: proc(mask: Provider_Event_Mask) -> u32 {
	bits: u32
	for kind in Provider_Event_Kind {
		if kind in mask {
			bits |= 1 << u32(kind)
		}
	}
	return bits
}

@(private, require_results)
provider_event_open_error :: proc(status: i32) -> rpc.Error {
	switch status {
	case -1:
		return rpc.Transport_Error.Not_Configured
	case -2:
		return rpc.Transport_Error.Unsupported_Transport
	case:
		return rpc.Transport_Error.Custom_Failed
	}
}

// provider_event_open explicitly subscribes to the requested provider events
// on an already-open provider adapter. It rejects missing callbacks and
// out-of-range byte limits before allocating. Opening never asks the provider
// for a request or reads global providers; host listener setup failures are
// reported as errors. The session must be closed with provider_event_close.
@(require_results)
provider_event_open :: proc(
	a: ^Provider_Adapter,
	options: Provider_Event_Options,
	allocator := context.allocator,
) -> (Provider_Event_Session, rpc.Error) {
	if a == nil || a.state == nil || a.state.handle == 0 {
		return {}, rpc.Transport_Error.Not_Configured
	}
	if options.on_event == nil {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	limit := options.max_event_bytes
	if limit == 0 {
		limit = DEFAULT_PROVIDER_EVENT_BYTES
	}
	if limit < 0 {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	limit_i32, limit_ok := adapter_len_i32(limit)
	if !limit_ok {
		return {}, rpc.Decode_Error.Overflow
	}
	state := new(Provider_Event_State, allocator)
	if state == nil {
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state^ = Provider_Event_State{
		allocator       = allocator,
		user            = options.user,
		on_event        = options.on_event,
		mask            = options.mask,
		max_event_bytes = limit,
	}
	status := bridge_provider_event_open(
		a.state.handle,
		provider_event_mask_bits(options.mask),
		limit_i32,
	)
	if status <= 0 {
		free(state, allocator)
		return {}, provider_event_open_error(status)
	}
	handle := u32(status)
	if !provider_event_route_register(handle, state) {
		bridge_provider_event_close(handle)
		free(state, allocator)
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	state.handle = handle
	return Provider_Event_Session{state = state}, nil
}

// provider_event_close detaches the host listeners, unregisters the session
// and releases storage. It is safe on a zero session, twice, and reentrantly
// from inside the session's own callback: in-flight delivery finishes without
// using freed state, and no later callback is routed.
provider_event_close :: proc(e: ^Provider_Event_Session) {
	if e == nil || e.state == nil {
		return
	}
	state := e.state
	e.state = nil
	if state.close_requested {
		return
	}
	state.close_requested = true
	handle := state.handle
	state.handle = 0
	if handle != 0 {
		_ = provider_event_route_remove(handle)
		bridge_provider_event_close(handle)
	}
	if state.inflight == 0 {
		free(state, state.allocator)
	}
}

@(private, require_results)
provider_event_decode :: proc(
	state: ^Provider_Event_State,
	data: []u8,
) -> (Provider_Event, Provider_Event_Failure_Kind, bool) {
	if len(data) > state.max_event_bytes {
		return {}, .Event_Too_Large, false
	}
	if len(data) < PROVIDER_EVENT_HEADER_SIZE {
		return {}, .Invalid_Event, false
	}
	if data[0] != PROVIDER_EVENT_VERSION || data[3] != 0 {
		return {}, .Invalid_Event, false
	}
	kind_byte := data[1]
	if kind_byte > u8(Provider_Event_Kind.Message) {
		return {}, .Invalid_Event, false
	}
	kind := Provider_Event_Kind(kind_byte)
	if !(kind in state.mask) {
		return {}, .Invalid_Event, false
	}
	flags := data[2]
	if flags & ~u8(1) != 0 {
		return {}, .Invalid_Event, false
	}
	has_chain := flags & 1 != 0
	error_bits := endian.unchecked_get_u64le(data[4:12])
	error_code := i64(error_bits)
	chain_bits := endian.unchecked_get_u64le(data[12:20])
	account_count_u := endian.unchecked_get_u32le(data[20:24])
	type_len_u := endian.unchecked_get_u32le(data[24:28])
	data_len_u := endian.unchecked_get_u32le(data[28:32])
	switch kind {
	case .Connect, .Chain_Changed:
		if !has_chain || error_code != 0 || account_count_u != 0 || type_len_u != 0 || data_len_u != 0 {
			return {}, .Invalid_Event, false
		}
	case .Accounts_Changed:
		if has_chain || error_code != 0 || type_len_u != 0 || data_len_u != 0 {
			return {}, .Invalid_Event, false
		}
	case .Disconnect:
		if has_chain || account_count_u != 0 || type_len_u != 0 || data_len_u != 0 {
			return {}, .Invalid_Event, false
		}
	case .Message:
		if has_chain || error_code != 0 || account_count_u != 0 {
			return {}, .Invalid_Event, false
		}
	}
	accounts_bytes := u64(account_count_u) * 20
	expected := u64(PROVIDER_EVENT_HEADER_SIZE) + accounts_bytes + u64(type_len_u) + u64(data_len_u)
	if expected != u64(len(data)) {
		return {}, .Invalid_Event, false
	}
	accounts: []types.Address
	if account_count_u > 0 {
		// types.Address is [20]u8 (alignment 1), and the exact byte-length check
		// above proves account_count_u*20 bytes are present in data at offset 32.
		base := rawptr(&data[PROVIDER_EVENT_HEADER_SIZE])
		accounts = ([^]types.Address)(base)[:int(account_count_u)]
	}
	offset := int(u64(PROVIDER_EVENT_HEADER_SIZE) + accounts_bytes)
	type_len := int(type_len_u)
	data_len := int(data_len_u)
	message_type := string(data[offset:offset + type_len])
	message_data := string(data[offset + type_len:offset + type_len + data_len])
	event := Provider_Event{
		kind         = kind,
		accounts     = accounts,
		error_code   = error_code,
		message_type = message_type,
		message_data = message_data,
	}
	if has_chain {
		event.chain_id = chain_bits
	}
	return event, .Invalid_Event, true
}

@(private)
provider_event_dispatch :: proc(state: ^Provider_Event_State, event: Provider_Event) {
	if state.on_event == nil {
		return
	}
	state.inflight += 1
	state.on_event(state.user, event)
	state.inflight -= 1
	if state.inflight == 0 && state.close_requested {
		free(state, state.allocator)
	}
}

@(private)
provider_event_free_transfer :: proc(ptr: rawptr, byte_len: i32) {
	if ptr == nil || byte_len <= 0 {
		return
	}
	// JS allocated this transfer buffer with browser_alloc_bytes; the caller
	// validates byte_len bounds before converting the pointer to a slice.
	data := ([^]u8)(ptr)[:int(byte_len)]
	delete(data, context.allocator)
}

// browser_provider_event is the host bridge entry point for one encoded event.
// The transfer buffer is owned by this call and freed on every valid transfer,
// including stale-route, oversize and malformed/decode-failure paths.
@(export, link_name="onaz_rpc_browser_provider_event")
browser_provider_event :: proc(event_handle: u32, ptr: rawptr, byte_len: i32) {
	if byte_len < 0 || (byte_len > 0 && ptr == nil) {
		return
	}
	state := provider_event_route_find(event_handle)
	if state == nil || state.close_requested {
		provider_event_free_transfer(ptr, byte_len)
		return
	}
	if int(byte_len) > state.max_event_bytes {
		// Verify the transfer bound before converting the JS pointer to a slice.
		provider_event_free_transfer(ptr, byte_len)
		provider_event_dispatch(state, Provider_Event{kind = .Connect, failure = .Event_Too_Large})
		return
	}
	data: []u8
	owned := ptr != nil && byte_len > 0
	if owned {
		data = ([^]u8)(ptr)[:int(byte_len)]
	}
	defer if owned {
		delete(data, context.allocator)
	}
	event, failure, ok := provider_event_decode(state, data)
	if !ok {
		kind_hint := Provider_Event_Kind.Connect
		if len(data) >= 2 && data[1] <= u8(Provider_Event_Kind.Message) {
			kind_hint = Provider_Event_Kind(data[1])
		}
		provider_event_dispatch(state, Provider_Event{kind = kind_hint, failure = failure})
		return
	}
	provider_event_dispatch(state, event)
}

// browser_provider_event_failure is the scalar host entry point for invalid,
// oversize, dropped reentrant and allocation event failures. It needs no
// transfer allocation so allocation failures remain reportable.
@(export, link_name="onaz_rpc_browser_provider_event_failure")
browser_provider_event_failure :: proc(event_handle: u32, failure_code: i32, event_kind: i32) {
	state := provider_event_route_find(event_handle)
	if state == nil || state.close_requested || state.on_event == nil {
		return
	}
	if failure_code < 0 || failure_code > i32(Provider_Event_Failure_Kind.Allocation_Failed) {
		return
	}
	if event_kind < 0 || event_kind > i32(Provider_Event_Kind.Message) {
		return
	}
	failure := Provider_Event_Failure_Kind(failure_code)
	kind := Provider_Event_Kind(event_kind)
	provider_event_dispatch(state, Provider_Event{kind = kind, failure = failure})
}

}
