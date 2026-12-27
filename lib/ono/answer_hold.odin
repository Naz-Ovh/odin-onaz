package ono

import "core:sync"
import "onaz:net/http/server"
import "onaz:net/loop"

// answer_hold_impl is the server-loop half of answer_hold, installed in every Loop_Run at prepare.
@(private)
answer_hold_impl :: proc(r: ^Request) -> (hold: Answer_Hold, ok: bool) {
	if r == nil || r._loops == nil || r._answer_run == nil {
		return {}, false
	}
	run := r._answer_run
	if run.asked {
		return {}, false
	}
	run.asked = true
	if r.stream_active || r._stream_open {
		return {}, false
	}
	ll := cast(^Late_Loop)r._loops.late_loop
	if ll == nil {
		return {}, false
	}
	if raw := r._late_slot; raw != nil {
		slot := cast(^Late_Slot)raw
		sync.mutex_lock(&ll.mu)
		if !ll.active || ll.stopping || slot.ctrl != ll || !slot.landed || slot.held_done ||
		   (slot.state != .Running && slot.state != .Posted) {
			sync.mutex_unlock(&ll.mu)
			return {}, false
		}
		gen := slot.generation
		idx := slot.index
		sync.mutex_unlock(&ll.mu)
		run.slot = raw
		run.pending = true
		return Answer_Hold{loop = rawptr(ll), slot = u32(idx), generation = gen}, true
	}
	sync.mutex_lock(&ll.mu)
	active := ll.active && !ll.stopping
	sync.mutex_unlock(&ll.mu)
	if !active {
		return {}, false
	}
	max_late := 0
	if ll.options != nil {
		max_late = ll.options.max_late
	}
	slot := late_slot_acquire(ll, max_late)
	if slot == nil {
		return {}, false
	}
	if !late_copy_head(cast(^Ctx(Empty))r, slot) {
		late_slot_release(slot)
		return {}, false
	}
	run.slot = rawptr(slot)
	run.pending = true
	return Answer_Hold{loop = rawptr(ll), slot = u32(slot.index), generation = slot.generation}, true
}

// answer_release_impl is the Hold_Iface half of answer_release and answer_replace.
@(private)
answer_release_impl :: proc(iface: rawptr, hold: Answer_Hold, res: ^Res) -> bool {
	ll := cast(^Late_Loop)iface
	if ll == nil {
		return false
	}
	sync.mutex_lock(&ll.mu)
	if !ll.active {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot := late_slot_valid_locked(ll, int(hold.slot), hold.generation)
	if slot == nil || slot.state != .Held {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot.state = .Running
	sync.mutex_unlock(&ll.mu)
	if ll.lp != nil && loop.timer_active(&slot.timer) {
		loop.timer_stop(ll.lp, &slot.timer)
	}
	replacement: Res
	if slot.held_res != nil {
		replacement = slot.held_res^
	}
	if res != nil {
		replacement = res^
	}
	answer_continue(slot, replacement)
	return true
}

// answer_in_arena tells if a text already lives in an arena that stays with the slot.
@(private)
answer_in_arena :: proc(slot: ^Late_Slot, r: ^Request, p: rawptr, n: int) -> bool {
	if slot != nil {
		if box := slot.arena_box; box != nil && req_arena_contains(&box.arena, p, n) {
			return true
		}
		if block := slot.block; block != nil && block.arena_box != nil &&
		   req_arena_contains(&block.arena_box.arena, p, n) {
			return true
		}
	}
	if r != nil && r.arena.procedure == req_arena_allocator_proc {
		return req_arena_contains(cast(^Req_Arena)r.arena.data, p, n)
	}
	return false
}

// answer_copy_text copies s into the request arena, unless s already lives there.
@(private)
answer_copy_text :: proc(slot: ^Late_Slot, r: ^Request, s: string) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	if answer_in_arena(slot, r, rawptr(raw_data(s)), len(s)) {
		return s, true
	}
	copied, ok := answer_copy_bytes(slot, r, transmute([]u8)s)
	return string(copied), ok
}

// answer_copy_bytes copies src into the request arena, unless src already lives there.
@(private)
answer_copy_bytes :: proc(slot: ^Late_Slot, r: ^Request, src: []u8) -> ([]u8, bool) {
	if len(src) == 0 {
		return nil, true
	}
	if answer_in_arena(slot, r, rawptr(&src[0]), len(src)) {
		return src, true
	}
	buf, err := make([]u8, len(src), r.arena)
	if err != nil {
		return nil, false
	}
	copy(buf, src)
	return buf, true
}

// answer_copy_res copies every text of res that is not already in the slot arena.
@(private)
answer_copy_res :: proc(slot: ^Late_Slot, r: ^Request, res: Res) -> (Res, bool) {
	switch v in res {
	case nil, Streamed, Later:
		return res, true
	case Body:
		ct, ok1 := answer_copy_text(slot, r, v.content_type)
		if !ok1 {
			return res, false
		}
		loc, ok2 := answer_copy_text(slot, r, v.location)
		if !ok2 {
			return res, false
		}
		data, ok3 := answer_copy_bytes(slot, r, v.data)
		if !ok3 {
			return res, false
		}
		return Body{status = v.status, content_type = ct, data = data, location = loc}, true
	case Http_Error:
		msg, ok := answer_copy_text(slot, r, v.message)
		if !ok {
			return res, false
		}
		return Http_Error{status = v.status, message = msg}, true
	}
	return res, true
}

// answer_copy_headers copies the texts of every response header that are not already in the slot arena.
@(private)
answer_copy_headers :: proc(slot: ^Late_Slot, r: ^Request) -> bool {
	for &h in resp_headers(r) {
		name, ok1 := answer_copy_text(slot, r, h.name)
		if !ok1 {
			return false
		}
		value, ok2 := answer_copy_text(slot, r, h.value)
		if !ok2 {
			return false
		}
		line, ok3 := answer_copy_text(slot, r, h.line)
		if !ok3 {
			return false
		}
		h.name, h.value, h.line = name, value, line
	}
	return true
}

// answer_mark_running puts a slot back to Running after a failed park, so it can go out or be held again.
@(private)
answer_mark_running :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	sync.mutex_lock(&slot.ctrl.mu)
	if slot.state != .Free {
		slot.state = .Running
	}
	sync.mutex_unlock(&slot.ctrl.mu)
}

// answer_park_held copies the answer and headers into the slot arena and waits in the Held state.
@(private)
answer_park_held :: proc(slot: ^Late_Slot, res: Res, next: ^Hook_Node) -> bool {
	ll := slot.ctrl
	if ll == nil || ll.lp == nil {
		return false
	}
	slot.held_done = false
	r := &slot.ctx.request
	copied, ok := answer_copy_res(slot, r, res)
	if !ok {
		answer_mark_running(slot)
		return false
	}
	if !answer_copy_headers(slot, r) {
		answer_mark_running(slot)
		return false
	}
	boxed, berr := new(Res, r.arena)
	if berr != nil {
		answer_mark_running(slot)
		return false
	}
	boxed^ = copied
	slot.held_res = boxed
	slot.held_next = next
	ms, _, _ := timeout_late_plan(r, ll.options, 0)
	if ms <= 0 {
		ms = late_timeout_ms(ll.options, 0)
	}
	if ms <= 0 {
		answer_mark_running(slot)
		return false
	}
	sync.mutex_lock(&ll.mu)
	slot.state = .Held
	sync.mutex_unlock(&ll.mu)
	if !answer_arm_held_timer(slot, ms) {
		sync.mutex_lock(&ll.mu)
		if slot.state == .Held {
			slot.state = .Running
		}
		sync.mutex_unlock(&ll.mu)
		return false
	}
	return true
}

// answer_arm_held_timer starts the time limit of one held answer on the loop thread.
@(private)
answer_arm_held_timer :: proc(slot: ^Late_Slot, ms: i64) -> bool {
	lp := slot.ctrl.lp
	if lp == nil {
		return false
	}
	slot.timer.data = slot
	slot.timer.run = proc(l: ^loop.Loop, t: ^loop.Timer) {
		_ = l
		answer_held_timeout(cast(^Late_Slot)t.data)
	}
	if loop.timer_start(lp, &slot.timer, ms) != .None {
		slot.timer.run = nil
		slot.timer.data = nil
		return false
	}
	return true
}

// answer_held_timeout answers a held answer with 503 when its time limit passes.
@(private)
answer_held_timeout :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	if slot.state != .Held {
		sync.mutex_unlock(&ll.mu)
		return
	}
	slot.state = .Running
	cancel, cancel_data := late_cancel_take_locked(slot)
	sync.mutex_unlock(&ll.mu)
	if cancel != nil {
		cancel(cancel_data)
	}
	answer_continue(slot, error_body(Http_Error{status = 503, message = "Service Unavailable"}))
}

// answer_continue sends a released answer through the hooks after the one that held, then ends the slot.
@(private)
answer_continue :: proc(slot: ^Late_Slot, outcome: Res) {
	after := slot.held_next
	slot.held_next = nil
	slot.held_res = nil
	if !answer_go_on(slot, outcome, after) {
		answer_slot_done(slot)
	}
}

// answer_go_on runs the answer hooks of a landed request from first, sends the answer and runs
// on_finish. It returns true when a hook held the answer: the slot must stay and nothing was sent.
// The slot stays linked to its connection until the send, so a held answer hears that the client
// left. A hold that cannot be parked becomes 500, and the hooks after it still run.
@(private)
answer_go_on :: proc(slot: ^Late_Slot, outcome: Res, first: ^Hook_Node) -> bool {
	r := &slot.ctx.request
	res := outcome
	if e, is_err := res.(Http_Error); is_err {
		res = error_body(e)
	}
	run: Answer_Run = ---
	for held := hooks_answer(r, &res, first, &run); held; held = hooks_answer(r, &res, run.next, &run) {
		if answer_park_held(slot, res, run.next) {
			return true
		}
		res = error_body(Http_Error{status = 500, message = "Internal Server Error"})
	}
	late_detach_req(slot)
	status, body_bytes := flush_outcome(r, res)
	hooks_finish(r, status, body_bytes)
	upload_discard_after_answer(slot)
	return false
}

// answer_slot_done ends a slot whose held answer is over, unless something else still refers to it:
// a running blocking handler, a queued post or a proxy callback. That one then releases the slot.
@(private)
answer_slot_done :: proc(slot: ^Late_Slot) {
	ll := slot.ctrl
	slot.held_done = true
	if slot.kind == .Blocking && slot.block != nil && slot.block.loop != nil {
		return // blocking_complete releases the slot once the handler returned.
	}
	sync.mutex_lock(&ll.mu)
	wait := false
	if slot.cancelled {
		slot.state = .Posted // The queued post finds the cancelled slot and releases it.
		wait = true
	} else if slot.hold > 0 {
		slot.finish_done = true // late_unhold releases it.
		wait = true
	}
	sync.mutex_unlock(&ll.mu)
	if !wait {
		late_slot_release(slot)
	}
}

// answer_held_abort ends a held answer because the client left or the server stops. Loop thread only.
@(private)
answer_held_abort :: proc(slot: ^Late_Slot) {
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	slot.state = .Running
	slot.aborted = true
	slot.stopped = ll.stopping
	stopped := slot.stopped
	cancel, cancel_data := late_cancel_take_locked(slot)
	sync.mutex_unlock(&ll.mu)
	if cancel != nil {
		cancel(cancel_data)
	}
	if ll.lp != nil && loop.timer_active(&slot.timer) {
		loop.timer_stop(ll.lp, &slot.timer)
	}
	late_detach_req(slot)
	late_hooks_finish(slot, 503 if stopped else 499, 0)
	answer_slot_done(slot)
}

// answer_first_park moves a request whose answer was held into its late slot. It returns true when
// the answer waits there. Without memory the answer becomes 500, passes the hooks that are left, and goes out.
@(private)
answer_first_park :: proc(c: ^Ctx($S), res: ^Res, w: ^Loop_Worker(S), req: ^server.Request, pending: ^Pending_Req, run: ^Answer_Run) -> bool {
	r: ^Request = c
	failed := error_body(Http_Error{status = 500, message = "Internal Server Error"})
	for held := true; held; held = hooks_answer(r, res, run.next, run) {
		slot := cast(^Late_Slot)run.slot
		ll := slot.ctrl
		ll.current_slot = rawptr(slot)
		if late_move(w, c, req, pending) {
			if answer_park_held(slot, res^, run.next) || answer_go_on(slot, failed, run.next) {
				return true
			}
			answer_slot_done(slot)
			return false
		}
		ll.current_slot = nil
		late_slot_release(slot)
		res^ = failed
	}
	status, body_bytes := flush_outcome(r, res^)
	hooks_finish(r, status, body_bytes)
	return false
}
