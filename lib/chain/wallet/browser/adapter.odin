#+build js
package wallet_browser

import "base:runtime"
import utf8 "core:unicode/utf8"

// Optional js_wasm32 host adapter for storing one opaque, bounded blob in
// IndexedDB with strict durability and optimistic revision CAS. Wallet
// encoding/decoding is separate; this package never sees passwords or keys.
// Zero value is inactive; release with wallet_storage_destroy.

// MAX_BLOB_BYTES is the hard upper bound for saved and loaded opaque bytes.
MAX_BLOB_BYTES :: u64(1 << 20)

// MAX_NAME_BYTES bounds the UTF-8 database and slot key strings passed to JS.
MAX_NAME_BYTES :: 256

// MAX_REVISION is the largest JavaScript safe integer accepted as a revision
// or operation id. Revisions never wrap.
MAX_REVISION :: u64(9007199254740991)

// Status is shared by synchronous start failures and asynchronous events.
Status :: enum i32 {
	Ok = 0,
	NotFound = 1,
	Conflict = 2,
	Too_Large = 3,
	Corrupt = 4,
	Io_Failed = 5,
	Blocked = 6,
	Not_Configured = 7,
	Busy = 8,
	Closed = 9,
	Unsupported_Durability = 10,
	Version_Changed = 11,
	Invalid_Params = 12,
	Revision_Overflow = 13,
	Overflow = 14,
	Allocation_Failed = 15,
	Internal = 16,
}

Operation :: enum u8 {
	Load,
	Save,
}

// Wallet_Storage_Event is one terminal operation event. bytes is borrowed
// for the callback only and is non-empty only for a successful Load; a
// successful Save carries its committed revision. Do not retain bytes.
Wallet_Storage_Event :: struct {
	op_id:     u64,
	operation: Operation,
	status:    Status,
	revision:  u64,
	bytes:     []u8,
}

Wallet_Storage_Event_Proc :: proc(user: rawptr, event: Wallet_Storage_Event)

// Wallet_Storage_Options configures one isolated database/slot channel.
// database and slot are required non-empty UTF-8 names borrowed for init.
// max_bytes defaults to MAX_BLOB_BYTES when zero and is capped there.
Wallet_Storage_Options :: struct {
	database:  string,
	slot:      string,
	max_bytes: u64,
	user:      rawptr,
	on_event:  Wallet_Storage_Event_Proc,
}

@(private, require_results)
wallet_len_i32 :: proc(length: int) -> (i32, bool) {
	if length <= 0 || u64(length) > u64(max(i32)) {
		return 0, false
	}
	return i32(length), true
}

@(private, require_results)
wallet_status_from_i32 :: proc(status: i32) -> Status {
	switch status {
	case i32(Status.Ok):
		return .Ok
	case i32(Status.NotFound):
		return .NotFound
	case i32(Status.Conflict):
		return .Conflict
	case i32(Status.Too_Large):
		return .Too_Large
	case i32(Status.Corrupt):
		return .Corrupt
	case i32(Status.Io_Failed):
		return .Io_Failed
	case i32(Status.Blocked):
		return .Blocked
	case i32(Status.Not_Configured):
		return .Not_Configured
	case i32(Status.Busy):
		return .Busy
	case i32(Status.Closed):
		return .Closed
	case i32(Status.Unsupported_Durability):
		return .Unsupported_Durability
	case i32(Status.Version_Changed):
		return .Version_Changed
	case i32(Status.Invalid_Params):
		return .Invalid_Params
	case i32(Status.Revision_Overflow):
		return .Revision_Overflow
	case i32(Status.Overflow):
		return .Overflow
	case i32(Status.Allocation_Failed):
		return .Allocation_Failed
	case:
		return .Internal
	}
}

Wallet_Storage_State :: struct {
	allocator:          runtime.Allocator,
	user:               rawptr,
	on_event:           Wallet_Storage_Event_Proc,
	handle:             u32,
	max_bytes:          u64,
	pending:            bool,
	pending_op:         u64,
	pending_operation:  Operation,
	next_op_id:         u64,
	callback_depth:     int,
	destroy_requested:  bool,
}

Wallet_Storage :: struct {
	state: ^Wallet_Storage_State,
}

// wallet_storage_init validates options, allocates the adapter state and
// opens one JS IndexedDB channel. The connection opens lazily on the first
// operation; async open errors complete that operation explicitly.
@(require_results)
wallet_storage_init :: proc(
	options := Wallet_Storage_Options{},
	allocator := context.allocator,
) -> (Wallet_Storage, Status) {
	if len(options.database) == 0 || len(options.slot) == 0 ||
		len(options.database) > MAX_NAME_BYTES || len(options.slot) > MAX_NAME_BYTES ||
		!utf8.valid_string(options.database) || !utf8.valid_string(options.slot) ||
		options.on_event == nil {
		return {}, .Invalid_Params
	}
	db_len, db_ok := wallet_len_i32(len(options.database))
	slot_len, slot_ok := wallet_len_i32(len(options.slot))
	if !db_ok || !slot_ok {
		return {}, .Invalid_Params
	}
	max_bytes := options.max_bytes
	if max_bytes == 0 {
		max_bytes = MAX_BLOB_BYTES
	}
	if max_bytes > MAX_BLOB_BYTES {
		return {}, .Too_Large
	}
	state := new(Wallet_Storage_State, allocator)
	if state == nil {
		return {}, .Allocation_Failed
	}
	state^ = Wallet_Storage_State{
		allocator = allocator,
		user      = options.user,
		on_event  = options.on_event,
		max_bytes = max_bytes,
		next_op_id = 1,
	}
	handle := bridge_wallet_open(
		raw_data(options.database),
		db_len,
		raw_data(options.slot),
		slot_len,
		max_bytes,
	)
	if handle == 0 {
		free(state, allocator)
		return {}, .Not_Configured
	}
	if !route_register(handle, state) {
		bridge_wallet_close(handle)
		free(state, allocator)
		return {}, .Allocation_Failed
	}
	state.handle = handle
	return Wallet_Storage{state = state}, .Ok
}

@(private)
wallet_storage_release :: proc(state: ^Wallet_Storage_State) {
	if state == nil {
		return
	}
	alloc := state.allocator
	if state.handle != 0 {
		_ = route_unregister(state.handle)
		bridge_wallet_close(state.handle)
		state.handle = 0
	}
	free(state, alloc)
}

// wallet_storage_destroy releases the adapter and closes its JS channel,
// aborting pending JS work and suppressing future/late callbacks. A save that
// already committed before close/abort remains committed; rollback is not
// guaranteed. Safe on nil, zero values, and from inside this adapter's callback.
wallet_storage_destroy :: proc(a: ^Wallet_Storage) {
	if a == nil || a.state == nil {
		return
	}
	state := a.state
	a.state = nil
	if state.callback_depth > 0 {
		state.destroy_requested = true
		return
	}
	wallet_storage_release(state)
}

// wallet_storage_pending reports whether one operation is in flight.
@(require_results)
wallet_storage_pending :: proc(a: ^Wallet_Storage) -> bool {
	if a == nil || a.state == nil {
		return false
	}
	return a.state.pending
}

// wallet_storage_load starts one asynchronous IndexedDB read. A successful
// event reports the committed revision and borrowed bytes; missing slot is
// NotFound with revision 0. A synchronous status error starts nothing.
@(require_results)
wallet_storage_load :: proc(a: ^Wallet_Storage) -> (u64, Status) {
	if a == nil || a.state == nil {
		return 0, .Closed
	}
	state := a.state
	if state.pending {
		return 0, .Busy
	}
	if state.next_op_id == 0 || state.next_op_id > MAX_REVISION {
		return 0, .Overflow
	}
	id := state.next_op_id
	status_i := bridge_wallet_load(state.handle, id)
	if status_i != i32(Status.Ok) {
		return 0, wallet_status_from_i32(status_i)
	}
	state.next_op_id = id + 1
	state.pending = true
	state.pending_op = id
	state.pending_operation = .Load
	return id, .Ok
}

// wallet_storage_save starts one strict-durability CAS write. blob is
// opaque and copied synchronously by the JS host before this returns; the
// caller keeps ownership of blob. Missing slot has current revision 0; a
// successful event signals only after the transaction commits revision
// expected_revision + 1. A stale revision returns Conflict without writing.
@(require_results)
wallet_storage_save :: proc(
	a: ^Wallet_Storage,
	blob: []u8,
	expected_revision: u64,
) -> (u64, Status) {
	if a == nil || a.state == nil {
		return 0, .Closed
	}
	state := a.state
	if state.pending {
		return 0, .Busy
	}
	if u64(len(blob)) > state.max_bytes || u64(len(blob)) > u64(max(i32)) {
		return 0, .Too_Large
	}
	if expected_revision >= MAX_REVISION {
		return 0, .Revision_Overflow
	}
	if state.next_op_id == 0 || state.next_op_id > MAX_REVISION {
		return 0, .Overflow
	}
	ptr: rawptr
	if len(blob) > 0 {
		ptr = raw_data(blob)
		if ptr == nil {
			return 0, .Invalid_Params
		}
	}
	id := state.next_op_id
	status_i := bridge_wallet_save(state.handle, id, ptr, i32(len(blob)), expected_revision)
	if status_i != i32(Status.Ok) {
		return 0, wallet_status_from_i32(status_i)
	}
	state.next_op_id = id + 1
	state.pending = true
	state.pending_op = id
	state.pending_operation = .Save
	return id, .Ok
}

@(private)
wallet_storage_deliver_op :: proc(
	state: ^Wallet_Storage_State,
	op_id: u64,
	status_i: i32,
	revision: u64,
	data: []u8,
) {
	if state == nil || !state.pending || state.pending_op != op_id {
		return
	}
	op := state.pending_operation
	state.pending = false
	state.pending_op = 0
	status := wallet_status_from_i32(status_i)
	event_revision := u64(0)
	event_bytes: []u8
	if status == .Ok {
		if revision == 0 || revision > MAX_REVISION {
			status = .Corrupt
		} else {
			event_revision = revision
		}
		if status == .Ok && op == .Load {
			if u64(len(data)) > state.max_bytes {
				status = .Too_Large
				event_revision = 0
			} else {
				event_bytes = data
			}
		} else if status == .Ok && op == .Save && len(data) > 0 {
			status = .Internal
			event_revision = 0
		}
	}
	event := Wallet_Storage_Event{
		op_id     = op_id,
		operation = op,
		status    = status,
		revision  = event_revision,
		bytes     = event_bytes,
	}
	callback := state.on_event
	user := state.user
	state.callback_depth += 1
	if callback != nil {
		callback(user, event)
	}
	state.callback_depth -= 1
	if state.callback_depth == 0 && state.destroy_requested {
		wallet_storage_release(state)
	}
}
