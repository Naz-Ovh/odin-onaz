package ono

import "onaz:ono/request"

// late_bridge_for makes the Late_Bridge of an app with State S. A late answer reads the app
// through its root, whose layout depends on S, so no single State can stand in for all.
@(private)
late_bridge_for :: proc($S: typeid) -> request.Late_Bridge {
	return {
		reserve = proc(r: ^Request, timeout_seconds: int) -> (hold: Answer_Hold, ok: bool) {
			late := defer_reply(cast(^Ctx(S))r, timeout_seconds) or_return
			return Answer_Hold{loop = rawptr(late.loop), slot = late.slot, generation = late.generation}, true
		},
		run = proc(hold: Answer_Hold, run: proc(r: ^Request, data: rawptr) -> Res, data: rawptr) -> bool {
			if hold.loop == nil || run == nil {
				return false
			}
			late := Late(S){loop = cast(^Late_Loop)hold.loop, slot = hold.slot, generation = hold.generation}
			// Ctx starts with its Request, so a procedure over ^Request can take ^Ctx(S).
			return late_run(late, cast(proc(c: ^Ctx(S), data: rawptr) -> Res)run, data)
		},
		next = proc(r: ^Request) -> Res {
			return next(cast(^Ctx(S))r)
		},
	}
}

// set_cancel_impl is the Hold_Iface half of set_late_cancel.
@(private)
set_cancel_impl :: proc(iface: rawptr, hold: Answer_Hold, cancel: proc(data: rawptr), data: rawptr) -> bool {
	_ = iface
	ll := cast(^Late_Loop)hold.loop
	slot := late_slot_for(Late(Empty){loop = ll, slot = hold.slot, generation = hold.generation})
	if slot == nil {
		return false
	}
	late_set_hooks(slot, cancel, data, nil, nil)
	return true
}

// held_request_impl is the Hold_Iface half of held_request.
@(private)
held_request_impl :: proc(iface: rawptr, hold: Answer_Hold) -> ^Request {
	_ = iface
	ll := cast(^Late_Loop)hold.loop
	slot := late_slot_for(Late(Empty){loop = ll, slot = hold.slot, generation = hold.generation})
	if slot == nil {
		return nil
	}
	return &slot.ctx.request
}
