package ono

import "core:sync"
import "core:time"
import "onaz:net/http/server"
import "onaz:net/loop"

// upload_dispatch_head handles a POST or PUT head: uploads at once, others by their match.
@(private)
upload_dispatch_head :: proc(w: ^Loop_Worker($S), req: ^server.Request) -> bool {
	// Uploads are POST or PUT; every other request keeps its one lookup in dispatch.
	if req.method != "POST" && req.method != "PUT" && !w.app._url_rules_active {
		return false
	}
	ctx: Ctx(S) = ---
	allow_buf: [ALLOW_BUF_BYTES]u8 = ---
	m: Match_Result(S) = ---
	match_request(w.app, req.method, req.path, req.query, req.headers, &ctx.params, allow_buf[:], w.arena_alloc, &m)
	if m.route != nil && m.route._upload {
		dispatch_matched(w, req, &m, &ctx, req.path, req.query, req.headers, nil, true, nil)
		upload_finish_head(req)
		return true
	}
	_, has_cl := req.content_length.(u64)
	if !req.chunked && !has_cl {
		dispatch_matched(w, req, &m, &ctx, req.path, req.query, req.headers, nil, false, nil)
		return true
	}
	worker_on_request_matched(w, req, &m, &ctx.params)
	return true
}

// upload_finish_head holds or finishes the body of an upload dispatched at its head.
@(private)
upload_finish_head :: proc(req: ^server.Request) {
	length, has_length := req.content_length.(u64)
	if req.user_data == nil {
		if req.chunked || (has_length && length > 0) {
			if !server.response_discard_body(req.resp, UPLOAD_DISCARD_BYTES) {
				loop.close(&req.server.lp, req.sock)
			}
		}
	} else {
		slot := cast(^Late_Slot)req.user_data
		if slot.kind == .Late {
			sync.mutex_lock(&slot.ctrl.mu)
			slot.kind = .Held_Upload
			sync.mutex_unlock(&slot.ctrl.mu)
			if req.chunked || has_length {
				upload_mark_discard(slot, req.resp)
				if !server.response_hold_body(req.resp) {
					loop.close(&req.server.lp, req.sock)
				}
			}
		} else if slot.kind == .Upload && !has_length && !req.chunked {
			upload_deliver(slot, nil, true)
		}
	}
}

// upload_mark_discard remembers that leftover input must be discarded after the answer goes out.
@(private)
upload_mark_discard :: proc(slot: ^Late_Slot, handle: server.Response_Handle) {
	if slot == nil || handle.server == nil {
		return
	}
	slot.body_discard_pending = true
	slot.body_discard_handle = handle
}

// upload_discard_after_answer discards marked leftover input; the stored handle is checked by the server.
@(private)
upload_discard_after_answer :: proc(slot: ^Late_Slot) {
	if slot == nil || !slot.body_discard_pending {
		return
	}
	slot.body_discard_pending = false
	handle := slot.body_discard_handle
	slot.body_discard_handle = {}
	// The body may have ended while the answer was held; then nothing is left to discard.
	if server.response_body_open(handle) && !server.response_discard_body(handle, UPLOAD_DISCARD_BYTES) {
		loop.close(&handle.server.lp, handle.sock)
	}
}

// upload_before_answer cuts a pending upload and marks leftover input for discard after the answer.
@(private)
upload_before_answer :: proc(slot: ^Late_Slot, c: ^Ctx($S), inner: rawptr) {
	if slot == nil || c == nil {
		return
	}
	handle := c.raw_resp
	needs := server.response_body_held(handle)
	if slot.kind == .Upload && slot.run_data != nil {
		base := upload_base_of(slot)
		if base != nil && base.before_answer != nil {
			if base.before_answer(slot, handle, inner) {
				needs = true
			}
		} else {
			upload_cut_slot(slot)
		}
	}
	if needs {
		upload_mark_discard(slot, handle)
	}
}

// upload_on_body delivers bytes and completes a landed upload on the loop.
@(private)
upload_on_body :: proc(slot: ^Late_Slot, data: []u8, last: bool, $S: typeid) {
	if slot == nil || slot.kind != .Upload || slot.run_data == nil || !slot.landed {
		return
	}
	ll := slot.ctrl
	state := upload_state_of(slot, S)
	sync.mutex_lock(&ll.mu)
	if slot.state != .Waiting {
		sync.mutex_unlock(&ll.mu)
		return
	}
	slot.state = .Running
	state.callback_active = true
	sync.mutex_unlock(&ll.mu)
	c := cast(^Ctx(S))&slot.ctx
	ll.current_slot = slot
	result: Res
	if state.limit_set && u64(len(data)) > state.limit - state.bytes {
		result = Http_Error{status = 413, message = state.limit_message}
	} else {
		state.bytes += u64(len(data))
		result = upload_piece(state, c, data)
	}
	ll.current_slot = nil
	sync.mutex_lock(&ll.mu)
	state.callback_active = false
	aborted := slot.aborted
	if !aborted && result == nil && (!last || state.paused) {
		state.complete = last
		if slot.state == .Running {
			slot.state = .Waiting
		}
		sync.mutex_unlock(&ll.mu)
		return
	}
	posted := slot.state == .Posted
	if posted {
		slot.cancelled = true
	}
	sync.mutex_unlock(&ll.mu)
	if aborted {
		upload_cut(state, c)
		late_detach_req(slot)
		late_hooks_finish(slot, 503 if slot.stopped else 499, 0)
		if !posted {
			late_slot_release(slot)
		}
		return
	}
	if result == nil {
		sync.mutex_lock(&ll.mu)
		state.callback_active = true
		if last {
			state.complete = true
		}
		sync.mutex_unlock(&ll.mu)
		ll.current_slot = slot
		result = upload_end(state, c)
		ll.current_slot = nil
		_, is_later := result.(Later)
		sync.mutex_lock(&ll.mu)
		// The end of the callback and the wait are one step: a resume from another thread
		// is refused when it finds a slot that neither runs a callback nor waits.
		state.callback_active = false
		aborted = slot.aborted
		if is_later && state.paused && !aborted {
			if slot.state == .Running {
				slot.state = .Waiting
			}
			sync.mutex_unlock(&ll.mu)
			return
		}
		posted = slot.state == .Posted
		if posted {
			slot.cancelled = true
		}
		sync.mutex_unlock(&ll.mu)
		if is_later {
			upload_cut(state, c)
			if aborted {
				late_detach_req(slot)
				late_hooks_finish(slot, 503 if slot.stopped else 499, 0)
				if !posted {
					late_slot_release(slot)
				}
				return
			}
			result = Http_Error{status = 500, message = "upload end must pause before deferring"}
		}
	} else {
		upload_cut(state, c)
	}
	handle := c.raw_resp
	if last && state.paused && server.response_body_paused(handle) {
		if !server.response_resume_body(handle) {
			loop.close(&handle.server.lp, handle.sock)
		}
	}
	if !last {
		upload_mark_discard(slot, handle)
	}
	_ = late_finish_ctx(slot, c, result)
	if !posted {
		late_slot_release(slot)
	}
}

// upload_pause stops body reads in a piece callback and returns a Late token for upload_resume.
// In end (body complete) it pauses logically: return later(), and end runs again after the resume.
// Fails: false for a nil context, outside an upload callback, or when the pause cannot be taken.
// Memory: the request and arena stay alive while paused. A worker thread must use its own copies.
// Thread: call it in a callback, on the request loop, and return promptly. See: upload_resume
@(require_results)
upload_pause :: proc(c: ^Ctx($S)) -> (Late(S), bool) {
	if c == nil || c._loops == nil || c._loops.late_loop == nil {
		return {}, false
	}
	ll := cast(^Late_Loop)c._loops.late_loop
	slot := cast(^Late_Slot)ll.current_slot
	if slot == nil || slot.kind != .Upload || slot.run_data == nil {
		return {}, false
	}
	state := upload_state_of(slot, S)
	if state == nil || !state.active {
		return {}, false
	}
	if state.paused {
		if !state.auto_resume {
			return {}, false
		}
	} else if !state.complete && !server.response_pause_body(c.raw_resp) {
		return {}, false
	}
	sync.mutex_lock(&ll.mu)
	if !state.paused {
		state.pause_since = time.tick_now()
	}
	state.auto_resume = false
	state.paused = true
	late := Late(S){loop = ll, slot = u32(slot.index), generation = slot.generation}
	sync.mutex_unlock(&ll.mu)
	return late, true
}

// upload_resume resumes a paused upload on its request loop: drain runs, then reads (or end) continue.
// Fails: false for a stale token, a stopped server, or an upload that is not paused. The token dies with the request.
// Thread: any thread. Limits keep running while paused; a disconnect is seen when reads resume or a limit ends it.
// Use: ono.upload_resume(token)
// See: upload_pause, Late
@(require_results)
upload_resume :: proc(late: Late($S)) -> bool {
	ll := late.loop
	if ll == nil {
		return false
	}
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	if !ll.active || ll.lp == nil {
		return false
	}
	slot := late_slot_valid_locked(ll, int(late.slot), late.generation)
	if slot == nil || slot.kind != .Upload || slot.run_data == nil || (slot.state != .Waiting && slot.state != .Running) {
		return false
	}
	state := upload_state_of(slot, S)
	if state == nil || !state.paused || (slot.state == .Running && !state.callback_active) {
		return false
	}
	old := slot.state
	slot.state = .Posted
	slot.post.data = slot
	slot.post.run = proc(l: ^loop.Loop, post: ^loop.Post) {
		_ = l
		upload_resume_post(cast(^Late_Slot)post.data, S)
	}
	if err := loop.loop_post(ll.lp, &slot.post); err == .Closed || err == .Invalid {
		slot.state = old
		slot.post.run = nil
		return false
	}
	return true
}

// upload_drain runs the drain callback of a resumed upload and tells whether reads may go on.
// The slot runs and stays paused meanwhile, so a resume that arrives now queues another round.
@(private)
upload_drain :: proc(slot: ^Late_Slot, state: ^Upload_State($S), handle: server.Response_Handle) -> bool {
	ll := slot.ctrl
	c := cast(^Ctx(S))&slot.ctx
	ll.current_slot = slot
	result := state.route.callbacks.drain(c)
	ll.current_slot = nil
	_, is_later := result.(Later)
	sync.mutex_lock(&ll.mu)
	state.callback_active = false
	aborted, posted := slot.aborted, slot.state == .Posted
	if !aborted && (is_later || result == nil) {
		go_on := !is_later && !posted
		if go_on {
			state.paused = false
		} else {
			state.auto_resume = false
		}
		if !posted {
			slot.state = .Waiting
		}
		sync.mutex_unlock(&ll.mu)
		return go_on
	}
	// The queued resume only gives the slot back when this answer is done.
	slot.cancelled = slot.cancelled || posted
	state.paused = false
	sync.mutex_unlock(&ll.mu)
	upload_cut(state, c)
	if aborted {
		late_detach_req(slot)
		late_hooks_finish(slot, 503 if slot.stopped else 499, 0)
	} else {
		upload_mark_discard(slot, handle)
		_ = late_finish_ctx(slot, c, result)
	}
	if !posted {
		late_slot_release(slot)
	}
	return false
}

// upload_resume_post resumes input after claiming a posted upload slot on its loop.
@(private)
upload_resume_post :: proc(slot: ^Late_Slot, $S: typeid) {
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	if slot.state != .Posted {
		sync.mutex_unlock(&ll.mu)
		return
	}
	if slot.cancelled || slot.aborted {
		aborted := slot.aborted && !slot.cancelled
		stopped := slot.stopped
		slot.state = .Running
		sync.mutex_unlock(&ll.mu)
		if aborted && slot.landed {
			upload_cut_slot(slot)
			late_detach_req(slot)
			late_hooks_finish(slot, 503 if stopped else 499, 0)
		}
		late_slot_release(slot)
		return
	}
	state := upload_state_of(slot, S)
	complete := state.complete
	unframed := state.unframed
	if state.paused {
		now := time.tick_now()
		state.pause_total += time.tick_diff(state.pause_since, now)
		state.pause_since = now
	}
	// The pause goes on while drain runs, so a resume that comes during drain is not lost.
	draining := !complete && !unframed && state.route != nil && state.route.callbacks.drain != nil
	state.paused = draining
	state.callback_active = draining
	slot.state = .Running if draining else .Waiting
	sync.mutex_unlock(&ll.mu)
	handle := slot.ctx.raw_resp
	if (complete || unframed) && server.response_peer_ended(handle) {
		// The client ended input while the upload was paused at its end.
		late_on_abort(slot)
		return
	}
	if unframed {
		upload_on_body(slot, nil, true, S)
		return
	}
	if complete {
		if server.response_body_paused(handle) && !server.response_resume_body(handle) {
			loop.close(&handle.server.lp, handle.sock)
			return
		}
		upload_on_body(slot, nil, true, S)
		return
	}
	if draining && !upload_drain(slot, state, handle) {
		return
	}
	if !server.response_resume_body(handle) {
		loop.close(&handle.server.lp, handle.sock)
	}
}

