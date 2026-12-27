package ono

import "core:sync"
import "onaz:net/loop"

// late_slot_for finds the live slot of a landed or waiting late answer, or nil.
@(private, require_results)
late_slot_for :: proc(late: Late(Empty)) -> ^Late_Slot {
	if late.loop == nil {
		return nil
	}
	ll := late.loop
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	if !ll.active {
		return nil
	}
	return late_slot_valid_locked(ll, int(late.slot), late.generation)
}

// late_set_hooks stores the optional cancel and writable callbacks of a deferred answer.
@(private)
late_set_hooks :: proc(
	slot: ^Late_Slot,
	cancel: proc(data: rawptr),
	cancel_data: rawptr,
	writable: proc(data: rawptr),
	writable_data: rawptr,
) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	slot.cancel, slot.cancel_data = cancel, cancel_data
	slot.writable, slot.writable_data = writable, writable_data
	sync.mutex_unlock(&ll.mu)
}

// late_hold keeps the slot alive while a callback that can close the client socket runs.
@(private)
late_hold :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	slot.hold += 1
	sync.mutex_unlock(&ll.mu)
}

// late_unhold ends a callback hold and finishes an abort or a direct finish that waited for it.
@(private)
late_unhold :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	ll := slot.ctrl
	release := false
	abort := false
	sync.mutex_lock(&ll.mu)
	if slot.hold > 0 {
		slot.hold -= 1
	}
	if slot.hold == 0 {
		if slot.finish_done {
			release = true
		} else if slot.aborted && slot.state == .Running && !slot.cancelled {
			abort = true
		}
	}
	sync.mutex_unlock(&ll.mu)
	if release {
		late_slot_release(slot)
	} else if abort {
		late_finish_abort(slot)
	}
}

// late_finish_direct runs run on the loop thread now and answers through hooks, without a post.
@(private)
late_finish_direct :: proc(late: Late($S), run: proc(c: ^Ctx(S), data: rawptr) -> Res, data: rawptr = nil) -> bool {
	if late.loop == nil || run == nil {
		return false
	}
	ll := late.loop
	if ll.lp == nil {
		return false
	}
	sync.mutex_lock(&ll.mu)
	if !ll.active {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot := late_slot_valid_locked(ll, int(late.slot), late.generation)
	if slot == nil || slot.state != .Waiting || slot.after_armed || slot.cancelled || slot.aborted {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot.state = .Running
	slot.after_armed = false
	slot.cancel, slot.cancel_data = nil, nil
	slot.writable, slot.writable_data = nil, nil
	sync.mutex_unlock(&ll.mu)
	if loop.timer_active(&slot.timer) {
		loop.timer_stop(ll.lp, &slot.timer)
	}
	if loop.timer_active(&slot.after_timer) {
		loop.timer_stop(ll.lp, &slot.after_timer)
	}
	c := cast(^Ctx(S))&slot.ctx
	c._cursor = 0
	res := run(c, data)
	if late_finish_ctx(slot, c, res) {
		return true
	}
	sync.mutex_lock(&ll.mu)
	slot.finish_done = true
	release := slot.hold == 0
	sync.mutex_unlock(&ll.mu)
	if release {
		late_slot_release(slot)
	}
	return true
}

// late_cancel_take_locked takes and clears the cancel callback while ll.mu is held.
@(private)
late_cancel_take_locked :: proc(slot: ^Late_Slot) -> (run: proc(data: rawptr), data: rawptr) {
	run, data = slot.cancel, slot.cancel_data
	slot.cancel, slot.cancel_data = nil, nil
	return
}

// late_outer_env gives the hooks of a mounted answer the settings of the outer app, such as its
// trusted proxies, as they have when nothing answers later.
@(private)
late_outer_env :: #force_inline proc(slot: ^Late_Slot) {
	if slot.outer_info != nil {
		slot.ctx.request._env = cast(^Request_Env)slot.outer_info.env
	}
}

// late_hooks_finish runs the finish hooks of a slot.
@(private)
late_hooks_finish :: proc(slot: ^Late_Slot, status: u16, body_bytes: int) {
	late_outer_env(slot)
	hooks_finish(&slot.ctx.request, status, body_bytes)
}

// late_finish_abort ends a slot whose client left, with finish 499 or 503 for a stop.
@(private)
late_finish_abort :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	stopped := slot.stopped
	landed := slot.landed
	cancelled := slot.cancelled
	sync.mutex_unlock(&ll.mu)
	late_detach_req(slot)
	if landed && !cancelled {
		late_hooks_finish(slot, 503 if stopped else 499, 0)
	}
	late_slot_release(slot)
}
