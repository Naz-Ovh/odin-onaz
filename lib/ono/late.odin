package ono

import "base:runtime"
import "core:sync"
import "onaz:net/loop"

// DEFAULT_LATE_TIMEOUT_SECONDS is the time a late answer may wait when App_Options leaves it 0.
DEFAULT_LATE_TIMEOUT_SECONDS :: 30

// DEFAULT_MAX_LATE is the number of waiting late answers per loop when App_Options leaves it 0.
DEFAULT_MAX_LATE :: 10_000

// Late names one waiting answer from defer_reply. Copy it freely; late_run and late_gone take it by value.
// Memory: it points into app-owned loop slots and stays safe while the app lives. After stop it is inert.
// Thread: may be copied and used from any thread. See: defer_reply, late_run, late_gone, later
Late :: struct($State: typeid) {
	loop:       ^Late_Loop,
	slot:       u32,
	generation: u64,
}

// later is what a handler returns after defer_reply: the answer will come through late_run or the time limit.
// Returning it without a reservation answers 500 ("deferred reply not prepared").
// Use: return ono.later()
// See: defer_reply, Later
later :: proc() -> Res {
	return Later{}
}

// defer_reply reserves a late answer for this request and returns its Late. Call it first, then read from the
// request again. timeout_seconds 0 takes App_Options.late_timeout_seconds (default 30); Timeout can only shorten it.
// Fails: false for a nil context, a negative timeout, no live slot, a full loop (max_late), or outside the chain.
// Memory: head, body and arena move into a loop slot. Thread-owned copies must be your own.
// Thread: request loop, in the chain. Use: late, ok := ono.defer_reply(c, 5). See: later, late_run, late_ctx
defer_reply :: proc(c: ^Ctx($S), timeout_seconds := 0) -> (late: Late(S), ok: bool) {
	if c == nil || c._loops == nil || (cast(^Late_Loop)c._loops.late_loop) == nil || timeout_seconds < 0 {
		return {}, false
	}
	ll := (cast(^Late_Loop)c._loops.late_loop)
	if !ll.active {
		return {}, false
	}
	if ll.current_slot == nil && c._cursor == 0 {
		return {}, false // Only while the chain or a late_run procedure runs.
	}
	ms, tstatus, tmsg := timeout_late_plan(c, ll.options, timeout_seconds)
	if ms <= 0 {
		return {}, false
	}
	if raw := ll.current_slot; raw != nil {
		slot := cast(^Late_Slot)raw
		if slot.kind == .Upload {
			return {}, false
		}
		if slot.ctrl == ll && !slot.landed && slot.state == .Waiting {
			return Late(S){loop = ll, slot = u32(slot.index), generation = slot.generation}, true
		}
		if slot.ctrl == ll && slot.landed {
			sync.mutex_lock(&ll.mu)
			if slot.state != .Running || !ll.active {
				sync.mutex_unlock(&ll.mu)
				return {}, false
			}
			slot.generation = late_next_generation_locked(ll)
			slot.state = .Waiting
			slot.cancelled = false
			slot.aborted = false
			slot.after_armed = false
			slot.timeout_status, slot.timeout_message = tstatus, tmsg
			slot.saved_chain = transmute(runtime.Raw_Slice)c._chain
			slot.saved_cursor = c._cursor
			slot.saved_frame = rawptr(c._frame)
			gen := slot.generation
			sync.mutex_unlock(&ll.mu)
			if !late_arm_timer_s(c, slot, ms) {
				sync.mutex_lock(&ll.mu)
				if slot.state == .Waiting {
					slot.state = .Running
				}
				sync.mutex_unlock(&ll.mu)
				return {}, false
			}
			return Late(S){loop = ll, slot = u32(slot.index), generation = gen}, true
		}
	}
	max_late := 0
	if ll.options != nil {
		max_late = ll.options.max_late
	}
	slot := late_slot_acquire(ll, max_late)
	if slot == nil {
		return {}, false
	}
	slot.saved_chain = transmute(runtime.Raw_Slice)c._chain
	slot.saved_cursor = c._cursor
	slot.saved_frame = rawptr(c._frame)
	slot.timeout_status, slot.timeout_message = tstatus, tmsg
	if !late_copy_head(c, slot) {
		late_slot_release(slot)
		return {}, false
	}
	ll.current_slot = rawptr(slot)
	if !late_arm_timer_s(c, slot, ms) {
		ll.current_slot = nil
		late_slot_release(slot)
		return {}, false
	}
	return Late(S){loop = ll, slot = u32(slot.index), generation = slot.generation}, true
}

// late_timeout_ms turns the setting into timer milliseconds and applies the default.
@(private)
late_timeout_ms :: proc(options: ^App_Options, timeout_seconds: int) -> i64 {
	seconds := timeout_seconds
	if seconds == 0 {
		if options != nil && options.late_timeout_seconds > 0 {
			seconds = options.late_timeout_seconds
		} else {
			seconds = DEFAULT_LATE_TIMEOUT_SECONDS
		}
	}
	if seconds <= 0 {
		return 0
	}
	if seconds > int(loop.MAX_TIMER_MS / 1000) {
		return loop.MAX_TIMER_MS
	}
	return i64(seconds) * 1000
}

// timeout_setting returns the prepared limit that a Timeout middleware stored for this request.
@(private)
timeout_setting :: proc(r: ^Request) -> (data: ^Timeout_Data, ok: bool) {
	if r == nil || r._timeout == nil {
		return nil, false
	}
	return r._timeout, true
}

// timeout_seconds_ms turns positive whole seconds into timer milliseconds.
@(private)
timeout_seconds_ms :: proc(seconds: int) -> i64 {
	if seconds <= 0 {
		return 0
	}
	if seconds > int(loop.MAX_TIMER_MS / 1000) {
		return loop.MAX_TIMER_MS
	}
	return i64(seconds) * 1000
}

// timeout_late_plan returns the effective limit for a late or blocking answer.
@(private)
timeout_late_plan :: proc(r: ^Request, options: ^App_Options, explicit_seconds: int) -> (ms: i64, status: u16, message: string) {
	ms = late_timeout_ms(options, explicit_seconds)
	status, message = 504, "Gateway Timeout"
	if d, ok := timeout_setting(r); ok {
		if cap_ms := timeout_seconds_ms(d.seconds); cap_ms > 0 && (ms <= 0 || cap_ms < ms) {
			ms = cap_ms
		}
		status, message = d.status, d.message
	}
	return
}

// late_arm_timer_s starts the time limit of one reserved slot on the loop thread.
@(private)
late_arm_timer_s :: proc(c: ^Ctx($S), slot: ^Late_Slot, ms: i64) -> bool {
	lp := &c.raw_server.lp
	slot.timer.data = slot
	if slot.kind == .Blocking {
		slot.timer.run = proc(l: ^loop.Loop, t: ^loop.Timer) {
			_ = l
			blocking_timeout_slot(cast(^Late_Slot)t.data)
		}
	} else {
		slot.timer.run = proc(l: ^loop.Loop, t: ^loop.Timer) {
			_ = l
			late_timeout_slot(cast(^Late_Slot)t.data, S)
		}
	}
	if loop.timer_start(lp, &slot.timer, ms) != .None {
		slot.timer.run = nil
		slot.timer.data = nil
		return false
	}
	return true
}

// late_timeout_slot answers with 504 through the error handler and hooks when the limit passes.
@(private)
late_timeout_slot :: proc(slot: ^Late_Slot, $S: typeid) {
	if slot == nil {
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	if slot.state != .Waiting {
		sync.mutex_unlock(&ll.mu)
		return
	}
	slot.state = .Running
	after := slot.after_armed
	slot.after_armed = false
	aborted := slot.aborted
	cancelled := slot.cancelled
	cancel, cancel_data := late_cancel_take_locked(slot)
	sync.mutex_unlock(&ll.mu)
	ll.current_slot = nil
	if cancel != nil {
		cancel(cancel_data)
	}
	if after && ll.lp != nil && loop.timer_active(&slot.after_timer) {
		loop.timer_stop(ll.lp, &slot.after_timer)
	}
	if cancelled {
		late_slot_release(slot)
		return
	}
	if aborted {
		upload_cut_slot(slot)
		late_detach_req(slot)
		if slot.landed {
			late_hooks_finish(slot, 503 if slot.stopped else 499, 0)
		}
		late_slot_release(slot)
		return
	}
	status := slot.timeout_status
	if status == 0 {
		status = 504
	}
	message := slot.timeout_message
	if len(message) == 0 {
		message = "Gateway Timeout"
	}
	c := cast(^Ctx(S))&slot.ctx
	inner := rawptr(slot.inner_ctx)
	slot.inner_ctx = nil
	if slot.kind == .Upload || slot.kind == .Held_Upload {
		upload_before_answer(slot, c, inner)
	}
	if c.stream_active || c._stream_open {
		// The answer head already went out: never write a second one. Cut the stream instead.
		late_timeout_cut(slot, status)
		late_slot_release(slot)
		return
	}
	c._cursor = 0
	_ = late_finish_ctx(slot, c, Http_Error{status = status, message = message})
	late_slot_release(slot)
}

// late_timeout_cut ends a timed-out late answer whose stream already started by closing the socket.
@(private)
late_timeout_cut :: proc(slot: ^Late_Slot, status: u16) {
	r := &slot.ctx.request
	late_detach_req(slot)
	if r.raw_server != nil {
		loop.close(&r.raw_server.lp, r.raw_resp.sock)
	}
	r.stream_active = false
	late_hooks_finish(slot, status, r._stream_state.bytes)
}

// late_run runs run once on the request loop with the moved Ctx; its result is the answer. run may call next(c) to
// continue the chain from the defer_reply point. It always posts, never runs inline, also on the loop thread itself.
// Fails: false for a nil run or loop, a stopped loop, a stale or already-claimed Late, or an upload slot.
// Memory: data is not copied; it must live until run starts. Thread: any thread.
// Use: if !ono.late_run(late, run_it, job) { /* answer it yourself */ }. See: defer_reply, late_run_after
late_run :: proc(late: Late($S), run: proc(c: ^Ctx(S), data: rawptr) -> Res, data: rawptr = nil) -> bool {
	if late.loop == nil || run == nil {
		return false
	}
	ll := late.loop
	sync.mutex_lock(&ll.mu)
	if !ll.active || ll.lp == nil {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot := late_slot_valid_locked(ll, int(late.slot), late.generation)
	if slot == nil || slot.kind == .Upload || slot.state != .Waiting || slot.after_armed {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot.run_proc = transmute(Late_Run_Proc)run
	slot.run_data = data
	slot.state = .Posted
	slot.post.data = slot
	slot.post.run = proc(l: ^loop.Loop, p: ^loop.Post) {
		_ = l
		late_post_slot(cast(^Late_Slot)p.data, S)
	}
	err := loop.loop_post(ll.lp, &slot.post)
	if err == .Closed || err == .Invalid {
		slot.state = .Waiting
		slot.run_proc = nil
		slot.run_data = nil
		sync.mutex_unlock(&ll.mu)
		return false
	}
	sync.mutex_unlock(&ll.mu)
	return true
}

// late_run_after is late_run delayed by milliseconds, timed inside the slot. The timer stops when the request ends.
// Fails: false for a nil run, a negative or too-large delay, a stopped loop, or a stale or claimed Late.
// Memory: data is not copied; it must live until run starts.
// Thread: loop thread only (the timer lives in the slot). See: late_run, defer_reply, late_gone
late_run_after :: proc(late: Late($S), milliseconds: int, run: proc(c: ^Ctx(S), data: rawptr) -> Res, data: rawptr = nil) -> bool {
	if late.loop == nil || run == nil || milliseconds < 0 || i64(milliseconds) > loop.MAX_TIMER_MS {
		return false
	}
	ll := late.loop
	sync.mutex_lock(&ll.mu)
	if !ll.active || ll.lp == nil {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot := late_slot_valid_locked(ll, int(late.slot), late.generation)
	if slot == nil || slot.kind == .Upload || slot.state != .Waiting || slot.after_armed {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot.run_proc = transmute(Late_Run_Proc)run
	slot.run_data = data
	slot.after_armed = true
	sync.mutex_unlock(&ll.mu)
	slot.after_timer.data = slot
	slot.after_timer.run = proc(l: ^loop.Loop, t: ^loop.Timer) {
		_ = l
		late_after_fired(cast(^Late_Slot)t.data, S)
	}
	if loop.timer_start(ll.lp, &slot.after_timer, i64(milliseconds)) != .None {
		sync.mutex_lock(&ll.mu)
		if slot.after_armed && slot.run_proc == transmute(Late_Run_Proc)run {
			slot.after_armed = false
			slot.run_proc = nil
			slot.run_data = nil
		}
		sync.mutex_unlock(&ll.mu)
		slot.after_timer.run = nil
		slot.after_timer.data = nil
		return false
	}
	return true
}

// late_after_fired moves a scheduled late_run_after slot to the post path on the loop thread.
@(private)
late_after_fired :: proc(slot: ^Late_Slot, $S: typeid) {
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	if slot.state != .Waiting || !slot.after_armed {
		sync.mutex_unlock(&ll.mu)
		return
	}
	slot.after_armed = false
	slot.state = .Posted
	sync.mutex_unlock(&ll.mu)
	late_post_slot(slot, S)
}

// late_post_slot runs the claimed late_run callback on the loop thread.
@(private)
late_post_slot :: proc(slot: ^Late_Slot, $S: typeid) {
	if slot == nil {
		return
	}
	ll := slot.ctrl
	if slot.state == .Held {
		// This post was queued before its answer was held: it is used up now, and the hold goes on.
		sync.mutex_lock(&ll.mu)
		slot.cancelled = false
		sync.mutex_unlock(&ll.mu)
		return
	}
	if ll.lp != nil {
		if loop.timer_active(&slot.timer) {
			loop.timer_stop(ll.lp, &slot.timer)
		}
		// A late_run that came first also ends a late_run_after that still waits.
		if loop.timer_active(&slot.after_timer) {
			loop.timer_stop(ll.lp, &slot.after_timer)
		}
	}
	sync.mutex_lock(&ll.mu)
	if slot.state != .Posted {
		sync.mutex_unlock(&ll.mu)
		return
	}
	cancelled := slot.cancelled
	aborted := slot.aborted
	slot.state = .Running
	sync.mutex_unlock(&ll.mu)
	if cancelled {
		late_slot_release(slot)
		return
	}
	if aborted {
		if slot.landed {
			late_hooks_finish(slot, 503 if slot.stopped else 499, 0)
		}
		late_slot_release(slot)
		return
	}
	c := cast(^Ctx(S))&slot.ctx
	c._chain = transmute([]Chain_Entry(S))slot.saved_chain
	c._cursor = slot.saved_cursor
	c._frame = cast(^Some_Frame(S))slot.saved_frame
	ll.current_slot = rawptr(slot)
	run := transmute(proc(c: ^Ctx(S), data: rawptr) -> Res)slot.run_proc
	res := run(c, slot.run_data)
	ll.current_slot = nil
	_, res_later := res.(Later)
	keep_waiting := false
	launch := false
	post_queued := false
	stop_timer := false
	sync.mutex_lock(&ll.mu)
	state := slot.state
	aborted = slot.aborted
	stopped := slot.stopped
	if res_later && (state == .Waiting || state == .Posted) {
		if aborted && state == .Waiting {
			slot.state = .Running
			stop_timer = true
			aborted = true
		} else {
			if slot.kind == .Blocking && state == .Waiting {
				// The blocking handler of this callback starts below, when no frame uses c.
				slot.state = .Running
				launch = true
			}
			keep_waiting = true
		}
	} else if res_later {
		res = Http_Error{status = 500, message = "deferred reply not prepared"}
	} else if state == .Waiting {
		slot.state = .Running
		stop_timer = true
	} else if state == .Posted {
		slot.cancelled = true
		post_queued = true
		stop_timer = true
	}
	sync.mutex_unlock(&ll.mu)
	if keep_waiting {
		root := c._root
		if slot.inner_ctx != nil {
			late_apply_inner(slot, c)
		}
		if launch {
			detached_launch(slot, root)
		}
		return
	}
	inner := rawptr(slot.inner_ctx)
	slot.inner_ctx = nil
	if slot.kind == .Upload || slot.kind == .Held_Upload {
		upload_before_answer(slot, c, inner)
	}
	if stop_timer && ll.lp != nil && loop.timer_active(&slot.timer) {
		loop.timer_stop(ll.lp, &slot.timer)
	}
	if aborted && !post_queued {
		late_hooks_finish(slot, 503 if stopped else 499, 0)
		late_slot_release(slot)
		return
	}
	c._cursor = 0
	_ = late_finish_ctx(slot, c, res)
	if !post_queued {
		late_slot_release(slot)
	}
}

// late_gone tells whether nobody waits for this answer any more (ended, cancelled, aborted, or stopped).
// Thread: any thread. See: defer_reply, late_run, late_ctx
late_gone :: proc(late: Late($S)) -> bool {
	if late.loop == nil {
		return true
	}
	ll := late.loop
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	if !ll.active {
		return true
	}
	slot := late_slot_valid_locked(ll, int(late.slot), late.generation)
	if slot == nil {
		return true
	}
	return slot.cancelled || slot.aborted || slot.state == .Free
}

// late_ctx returns the moved Ctx of a waiting late answer, or nil when the request ended or has not landed.
// Memory: owned by the loop slot; valid while the answer waits. Do not keep it past the answer.
// Thread: use the result only on the request loop. See: defer_reply, late_run, late_gone
late_ctx :: proc(late: Late($S)) -> ^Ctx(S) {
	if late.loop == nil {
		return nil
	}
	ll := late.loop
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	if !ll.active {
		return nil
	}
	slot := late_slot_valid_locked(ll, int(late.slot), late.generation)
	if slot == nil || !slot.landed {
		return nil
	}
	return cast(^Ctx(S))&slot.ctx
}

// late_request_waiting tells from a request on the loop if a deferred reply is active for it.
@(private)
late_request_waiting :: proc(r: ^Request) -> bool {
	if r == nil || r._loops == nil || (cast(^Late_Loop)r._loops.late_loop) == nil {
		return false
	}
	return (cast(^Late_Loop)r._loops.late_loop).current_slot != nil
}

// late_finish_ctx sends the final answer through the error handler, on_answer and on_finish. It
// returns true when an answer hook held the answer and the slot must stay.
@(private)
late_finish_ctx :: proc(slot: ^Late_Slot, c: ^Ctx($S), outcome: Res) -> bool {
	res := outcome
	if e, is_err := res.(Http_Error); is_err {
		if c._root != nil && c._root.error_handler != nil {
			res = c._root.error_handler(c, e)
		}
		if e2, still := res.(Http_Error); still && slot.outer_error != nil {
			res = slot.outer_error(slot, e2)
		}
	}
	late_outer_env(slot)
	if c._hooks == nil {
		late_detach_req(slot)
		_, _ = flush_outcome(c, res)
		upload_discard_after_answer(slot)
		return false
	}
	return answer_go_on(slot, res, nil if c.stream_active || c._stream_open else c._hooks)
}

// late_cancel_reserved drops a slot whose request was answered at once instead.
@(private)
late_cancel_reserved :: proc(ll: ^Late_Loop) -> bool {
	if ll == nil || ll.current_slot == nil {
		return false
	}
	slot := cast(^Late_Slot)ll.current_slot
	ll.current_slot = nil
	if slot.ctrl != ll {
		return false
	}
	sync.mutex_lock(&ll.mu)
	state := slot.state
	if state == .Posted {
		slot.cancelled = true
		sync.mutex_unlock(&ll.mu)
		if ll.lp != nil {
			if loop.timer_active(&slot.timer) {
				loop.timer_stop(ll.lp, &slot.timer)
			}
			if loop.timer_active(&slot.after_timer) {
				loop.timer_stop(ll.lp, &slot.after_timer)
			}
		}
		return true
	}
	if state != .Waiting {
		sync.mutex_unlock(&ll.mu)
		return false
	}
	slot.state = .Running
	slot.after_armed = false
	sync.mutex_unlock(&ll.mu)
	if ll.lp != nil {
		if loop.timer_active(&slot.timer) {
			loop.timer_stop(ll.lp, &slot.timer)
		}
		if loop.timer_active(&slot.after_timer) {
			loop.timer_stop(ll.lp, &slot.after_timer)
		}
	}
	late_slot_release(slot)
	return true
}

// late_on_abort ends a waiting late request because the client left. The loop calls it once.
@(private)
late_on_abort :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	if slot.state == .Held {
		upload_cut_slot(slot)
		answer_held_abort(slot)
		return
	}
	if slot.kind == .Blocking {
		blocking_on_abort(slot)
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	state := slot.state
	if state == .Free {
		sync.mutex_unlock(&ll.mu)
		return
	}
	slot.raw_req = nil
	cancel, cancel_data := late_cancel_take_locked(slot)
	if state == .Posted {
		slot.aborted = true
		slot.stopped = ll.stopping
		sync.mutex_unlock(&ll.mu)
		if cancel != nil {
			cancel(cancel_data)
		}
		upload_cut_slot(slot)
		if ll.lp != nil {
			if loop.timer_active(&slot.timer) {
				loop.timer_stop(ll.lp, &slot.timer)
			}
			if loop.timer_active(&slot.after_timer) {
				loop.timer_stop(ll.lp, &slot.after_timer)
			}
		}
		return
	}
	if state == .Running {
		slot.aborted = true
		slot.stopped = ll.stopping
		sync.mutex_unlock(&ll.mu)
		if cancel != nil {
			cancel(cancel_data)
		}
		return
	}
	slot.state = .Running
	slot.aborted = true
	after := slot.after_armed
	slot.after_armed = false
	slot.stopped = ll.stopping
	hold := slot.hold
	sync.mutex_unlock(&ll.mu)
	if cancel != nil {
		cancel(cancel_data)
	}
	upload_cut_slot(slot)
	if ll.lp != nil {
		if loop.timer_active(&slot.timer) {
			loop.timer_stop(ll.lp, &slot.timer)
		}
		if after && loop.timer_active(&slot.after_timer) {
			loop.timer_stop(ll.lp, &slot.after_timer)
		}
	}
	if hold > 0 {
		return
	}
	late_finish_abort(slot)
}
