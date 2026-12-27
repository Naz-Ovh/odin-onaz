package ono

import server "onaz:net/http/server"

// upload_cut_reserved cleans an upload that did not move out of the dispatch stack.
@(private)
upload_cut_reserved :: proc(ll: ^Late_Loop, c: ^Ctx($S)) {
	if ll == nil || ll.current_slot == nil {
		return
	}
	slot := cast(^Late_Slot)ll.current_slot
	if slot.kind == .Upload && slot.run_data != nil {
		if slot.inner_ctx != nil {
			upload_before_answer(slot, c, rawptr(slot.inner_ctx))
			slot.inner_ctx = nil
		} else if slot.ctx_saved && !slot.landed {
			upload_cut_slot(slot)
		} else {
			upload_cut(upload_state_of(slot, S), c)
		}
	}
}

// Upload_Base is the typed-free part of an upload state, stored in the slot.
@(private)
Upload_Base :: struct {
	owner:         rawptr, // The Upload_State this base belongs to.
	cut_slot:      proc(slot: ^Late_Slot),
	body_slot:     proc(slot: ^Late_Slot, data: []u8, last: bool),
	before_answer: proc(slot: ^Late_Slot, handle: server.Response_Handle, inner: rawptr) -> bool,
}

// upload_base_of returns the base part of the upload of a slot, or nil.
@(private)
upload_base_of :: #force_inline proc(slot: ^Late_Slot) -> ^Upload_Base {
	if slot == nil || slot.run_data == nil {
		return nil
	}
	return cast(^Upload_Base)slot.run_data
}

// upload_state_of returns the full upload state of a slot for state type S, or nil.
@(private)
upload_state_of :: #force_inline proc(slot: ^Late_Slot, $S: typeid) -> ^Upload_State(S) {
	base := upload_base_of(slot)
	if base == nil {
		return nil
	}
	return cast(^Upload_State(S))base.owner
}

// upload_cut_slot runs the typed cleanup callback while the moved context is alive.
@(private)
upload_cut_slot :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.kind != .Upload || (!slot.landed && !slot.ctx_saved) || slot.run_data == nil {
		return
	}
	base := upload_base_of(slot)
	if base != nil && base.cut_slot != nil {
		base.cut_slot(slot)
	}
}

// upload_deliver calls the callback specialized for the upload's state type.
@(private)
upload_deliver :: proc(slot: ^Late_Slot, data: []u8, last: bool) {
	if slot == nil || slot.kind != .Upload || slot.run_data == nil {
		return
	}
	base := upload_base_of(slot)
	if base != nil && base.body_slot != nil {
		base.body_slot(slot, data, last)
	}
}

// Upload_Resolved_Limit retains the serving app's complete middleware limit.
@(private)
Upload_Resolved_Limit :: struct {
	limit: Body_Limit_Value,
}

// upload_default_limit is the body limit of an app when no middleware replaces it.
@(private)
upload_default_limit :: proc(root: ^App($S)) -> Body_Limit_Value {
	base := root.options.max_body_bytes
	if base == 0 {
		base = server.DEFAULT_MAX_BODY_BYTES
	}
	return Body_Limit_Value{max_bytes = base, message = "Payload Too Large"}
}

// upload_prepare_chain_limit resolves limits through outer and mounted middleware.
@(private)
upload_prepare_chain_limit :: proc(c: ^Ctx($S), route: ^Route_Record(S)) -> bool {
	root := c._root
	if root == nil || !root._body_limits || route == nil {
		return true
	}
	fallback := upload_default_limit(root)
	limit := body_route_resolve(root, route, &c.request, fallback)
	// Mounted routes keep the stored value: their inner context cannot name this default.
	if !route._mount && limit.max_bytes == fallback.max_bytes && limit.message == fallback.message {
		return true
	}
	return set_value(c, Upload_Resolved_Limit{limit = limit})
}
