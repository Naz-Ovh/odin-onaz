package ono

import "base:runtime"
import "core:sync"
import "onaz:net/loop"
import ono_request "onaz:ono/request"
import work_pool "onaz:task/work_pool"

// Blocking_Middleware is what blocking() returns: a middleware value whose handler runs on a blocking thread.
// Memory: it is copied into the app at registration. See: blocking, get_blocking
Blocking_Middleware :: struct($State: typeid) {
	handler: proc(c: ^Ctx(State)) -> Res, // The handler. Nil makes blocking() return nil.
}

// blocking wraps handler as a middleware that runs it on a pool thread instead of the loop. Arguments as a handler.
// Fails: a nil handler returns nil. A full pool answers 503 with Retry-After: 1; the time limit answers its status.
// Memory: the handler gets a copied Ctx in its own arena; texts it keeps must be its own copies.
// Thread: pool thread. It must not touch the loop or live request; poll cancelled(). Later/Streamed become 500.
// Use: ono.use(&app, ono.blocking(slow_handler)). See: get_blocking, on_cancel
blocking :: proc(handler: proc(c: ^Ctx($S)) -> Res) -> Middleware(S) {
	if handler == nil {
		return nil
	}
	return Blocking_Middleware(S){handler = handler}
}

@(private)
Blocking_Proc :: proc(c: rawptr) -> Res

// Block_Ops holds the typed bridges of one blocking slot.
@(private)
Block_Ops :: struct {
	finish: proc(slot: ^Late_Slot, res: Res),
}

// Cancel_Node is one on_cancel callback of a blocking handler, in the handler arena.
@(private)
Cancel_Node :: struct {
	next: ^Cancel_Node,
	run:  proc(r: ^Request, data: rawptr),
	data: rawptr,
}

// Block_State is the blocking side of one Late_Slot. It stays with the slot between requests.
// The loop owns the answer side slot.ctx; the pool thread owns hctx and the handler arena while
// its work runs.
@(private)
Block_State :: struct {
	guard:            ono_request.Block_Guard,
	handler:          Blocking_Proc,
	ops:              Block_Ops,
	hctx:             Ctx(Empty),
	arena_box:        ^Arena_Box,
	arena_alloc:      runtime.Allocator,
	work:             work_pool.Work,
	loop:             ^Block_Loop,
	block_index:      int,
	done_next:        ^Late_Slot,
	// Atomic flag: 1 once cancelled. Release store on the loop and Acquire load in the handler
	// publish the flag from loop to pool; only this 0 to 1 transition is shared through it.
	cancel_flag:      i32,
	cancel_requested: bool,
	handler_done:     bool,
	loop_closing:     bool,
	on_cancel_head:   ^Cancel_Node,
	on_cancel_tail:   ^Cancel_Node,
	result:           Res,
}

// blocking_block_reset clears the per-request fields of a reused block. The mutex and hctx are
// overwritten by the next launch, so they are not zeroed here.
@(private)
blocking_block_reset :: proc(block: ^Block_State) {
	block.handler = nil
	block.ops = {}
	block.arena_box = nil
	block.arena_alloc = {}
	block.work = {}
	block.loop = nil
	block.block_index = -1
	block.done_next = nil
	block.guard.address = nil
	block.guard.has_address = false
	// The slot is idle, so this store is not shared; the atomic store satisfies the flag rule.
	sync.atomic_store_explicit(&block.cancel_flag, 0, .Relaxed)
	block.cancel_requested = false
	block.guard.loop_done = false
	block.handler_done = false
	block.loop_closing = false
	block.on_cancel_head = nil
	block.on_cancel_tail = nil
}

// Blocking_Data holds the handler of a blocking() middleware in the app's prepare memory.
@(private)
Blocking_Data :: struct($State: typeid) {
	handler: proc(c: ^Ctx(State)) -> Res,
}

// blocking_mw_add adds the entry of blocking(handler) to a chain.
@(private)
blocking_mw_add :: proc(
	root: ^App($S),
	out: ^[dynamic]Chain_Entry(S),
	env: ^Prepare_Env,
	handler: proc(c: ^Ctx(S)) -> Res,
) -> bool {
	if handler == nil {
		app_note(root, "middleware", "blocking", "the handler is nil")
		return false
	}
	data, p := prepared_new(env, Blocking_Data(S))
	if data == nil {
		app_note(root, "middleware", "blocking", p.problem)
		return false
	}
	data.handler = handler
	return mw_add(root, out, "blocking", blocking_run, Prepared{data = data})
}

@(private)
blocking_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Blocking_Data(S))(data)
	return blocking_dispatch(c, d.handler)
}

// blocking_route_run runs the handler of a get_blocking route on a blocking thread.
@(private)
blocking_route_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	route := (^Route_Record(S))(data)
	return blocking_dispatch(c, route.handler)
}

// blocking_dispatch reserves a blocking answer for the current request. The chain returns Later
// and late_move moves the request into its slot, where blocking_launch starts it.
@(private)
blocking_dispatch :: proc(c: ^Ctx($S), handler: proc(c: ^Ctx(S)) -> Res) -> Res {
	if c == nil || handler == nil {
		return Http_Error{status = 500, message = "blocking handler is nil"}
	}
	if c._loops == nil || c._loops.late_loop == nil {
		return Http_Error{status = 503, message = "busy"}
	}
	ll := cast(^Late_Loop)c._loops.late_loop
	if !ll.active {
		_ = header(c, "Retry-After", "1")
		return Http_Error{status = 503, message = "busy"}
	}
	max_late := 0
	if ll.options != nil {
		max_late = ll.options.max_late
	}
	ms, status, message := timeout_late_plan(c, ll.options, 0)
	if ms <= 0 {
		ms = late_timeout_ms(ll.options, 0)
	}
	if raw := ll.current_slot; raw != nil {
		cur := cast(^Late_Slot)raw
		sync.mutex_lock(&ll.mu)
		reuse := cur.ctrl == ll && cur.landed && cur.state == .Running && cur.kind != .Blocking
		sync.mutex_unlock(&ll.mu)
		if reuse {
			return blocking_reuse_slot(c, cur, handler, ms, status, message)
		}
	}
	slot := late_slot_acquire(ll, max_late)
	if slot == nil {
		_ = header(c, "Retry-After", "1")
		return Http_Error{status = 503, message = "busy"}
	}
	slot.kind = .Blocking
	slot.saved_chain = transmute(runtime.Raw_Slice)c._chain
	slot.saved_cursor = c._cursor
	slot.saved_frame = rawptr(c._frame)
	slot.timeout_status, slot.timeout_message = status, message
	block := slot.block
	if block == nil {
		var_err: runtime.Allocator_Error
		block, var_err = new(Block_State, ll.allocator)
		if var_err != nil {
			late_slot_release(slot)
			return Http_Error{status = 500, message = "out of memory"}
		}
		block.block_index = -1
		slot.block = block
	}
	blocking_block_reset(block)
	block.handler = transmute(Blocking_Proc)handler
	block.ops.finish = proc(slot: ^Late_Slot, res: Res) {
		late_finish_ctx(slot, blocking_ctx_of(&slot.ctx, S), res)
	}
	block.guard.address, block.guard.has_address = client_address(c)
	if !late_copy_head(c, slot) {
		late_slot_release(slot)
		return Http_Error{status = 500, message = "out of memory"}
	}
	ll.current_slot = rawptr(slot)
	if !late_arm_timer_s(c, slot, ms) {
		ll.current_slot = nil
		late_slot_release(slot)
		return Http_Error{status = 500, message = "timeout timer failed"}
	}
	return later()
}

// blocking_reuse_slot turns the landed slot that is running a late callback into the blocking
// slot of this handler. late_post_slot launches the handler after the callback has returned.
@(private)
blocking_reuse_slot :: proc(c: ^Ctx($S), slot: ^Late_Slot, handler: proc(c: ^Ctx(S)) -> Res, ms: i64, status: u16, message: string) -> Res {
	slot.saved_chain = transmute(runtime.Raw_Slice)c._chain
	slot.saved_cursor = c._cursor
	slot.saved_frame = rawptr(c._frame)
	slot.timeout_status, slot.timeout_message = status, message
	block := slot.block
	if block == nil {
		var_err: runtime.Allocator_Error
		block, var_err = new(Block_State, slot.ctrl.allocator)
		if var_err != nil {
			return Http_Error{status = 500, message = "out of memory"}
		}
		block.block_index = -1
		slot.block = block
	}
	blocking_block_reset(block)
	block.handler = transmute(Blocking_Proc)handler
	block.ops.finish = proc(slot2: ^Late_Slot, res: Res) {
		late_finish_ctx(slot2, blocking_ctx_of(&slot2.ctx, S), res)
	}
	block.guard.address, block.guard.has_address = client_address(c)
	kind := slot.kind
	slot.kind = .Blocking
	if !late_arm_timer_s(c, slot, ms) {
		slot.kind = kind
		return Http_Error{status = 500, message = "timeout timer failed"}
	}
	sync.mutex_lock(&slot.ctrl.mu)
	// An old Late value of this request must not reach the slot while the handler runs.
	slot.generation = late_next_generation_locked(slot.ctrl)
	slot.state = .Waiting
	sync.mutex_unlock(&slot.ctrl.mu)
	return later()
}

// blocking_copy_hctx copies only the fields a blocking handler can use into its own context.
@(private)
blocking_copy_hctx :: proc(hc: ^Ctx(Empty), src: ^Ctx(Empty), slot: ^Late_Slot, arena: runtime.Allocator) -> bool {
	hc.method = src.method
	hc.path = src.path
	hc.query = src.query
	hc.body = src.body
	hc.req_headers = src.req_headers
	n := min(src.param_count, MAX_PARAMS)
	hc.param_count = n
	for i in 0 ..< n {
		hc.params[i] = src.params[i]
	}
	hc.arena = arena
	hc.raw_resp = {}
	hc.raw_server = nil
	hc.stream_active = true
	hc.resp_hdr_len = src.resp_hdr_len
	m := min(src.resp_hdr_len, INLINE_RESP_HEADERS)
	for i in 0 ..< m {
		hc.resp_headers[i] = src.resp_headers[i]
	}
	hc._more_headers = nil
	if len(src._more_headers) > 0 {
		more, merr := make([]Resp_Header, len(src._more_headers), arena)
		if merr != nil {
			return false
		}
		copy(more, src._more_headers[:min(src.resp_hdr_len, len(src._more_headers))])
		hc._more_headers = more
	}
	hc._hooks = src._hooks
	hc._values = src._values
	hc._env = src._env
	hc._language = src._language
	hc._language_index = src._language_index
	hc._full_path = src._full_path
	hc._pattern = src._pattern
	hc._allow = src._allow
	hc._stream_open = false
	hc._stream_state = {}
	hc._loops = nil // Pool thread: nothing of the loop may be touched here, also not its JSON cache.
	hc._answer_run = nil
	hc._late_slot = nil
	hc._request_id = src._request_id
	hc._form = nil
	hc._timeout = src._timeout
	hc._block = src._block
	hc.app = src.app
	hc._root = src._root
	hc._chain = transmute([]Chain_Entry(Empty))slot.saved_chain
	hc._cursor = slot.saved_cursor
	hc._frame = cast(^Some_Frame(Empty))slot.saved_frame
	hc._url_prefix = src._url_prefix
	hc._sse_buf = {}
	hc.jwt_claims = src.jwt_claims
	hc.jwt_header = src.jwt_header
	hc.jwt_payload = src.jwt_payload
	hc.jwt_verified = src.jwt_verified
	return true
}

// blocking_launch prepares the handler context and submits one slot to the app pool. Loop thread only.
@(private)
blocking_launch :: proc(slot: ^Late_Slot, root: ^App($S)) {
	block := slot.block
	if block == nil {
		return
	}
	ll := slot.ctrl
	slot.ctx._block = &block.guard
	pool, pool_ok := blocking_pool_get(root)
	if !pool_ok {
		blocking_fail(slot, Http_Error{status = 500, message = "blocking pool unavailable"}, false)
		return
	}
	box, box_ok := late_arena_take(ll)
	if !box_ok {
		blocking_fail(slot, Http_Error{status = 500, message = "out of memory"}, false)
		return
	}
	block.arena_box = box
	block.arena_alloc = req_arena_allocator(&box.arena)
	hc := &block.hctx
	if !blocking_copy_hctx(hc, &slot.ctx, slot, block.arena_alloc) {
		blocking_fail(slot, Http_Error{status = 500, message = "out of memory"}, false)
		return
	}
	ctrl, ctrl_ok := blocking_ctrl_get(ll)
	if !ctrl_ok {
		blocking_fail(slot, Http_Error{status = 500, message = "out of memory"}, false)
		return
	}
	block.loop = ctrl
	sync.mutex_lock(&ctrl.mu)
	block.block_index = len(ctrl.slots)
	if _, aerr := append(&ctrl.slots, slot); aerr != nil {
		block.block_index = -1
		sync.mutex_unlock(&ctrl.mu)
		blocking_fail(slot, Http_Error{status = 500, message = "out of memory"}, false)
		return
	}
	ctrl.active_works += 1
	sync.mutex_unlock(&ctrl.mu)
	block.work = work_pool.Work{run = blocking_work_run, data = rawptr(slot)}
	if err := work_pool.pool_submit(pool, &block.work); err != .None {
		blocking_ctrl_unlink(ctrl, slot)
		blocking_work_finished(ctrl)
		blocking_fail(slot, Http_Error{status = 503, message = "busy"}, true)
	}
}

// blocking_fail answers a request whose handler never started, then releases its slot on the loop.
@(private)
blocking_fail :: proc(slot: ^Late_Slot, err: Http_Error, retry_after: bool) {
	block := slot.block
	if block == nil {
		return
	}
	if ll := slot.ctrl; ll != nil && ll.lp != nil && loop.timer_active(&slot.timer) {
		loop.timer_stop(ll.lp, &slot.timer)
	}
	if block.loop != nil {
		blocking_ctrl_unlink(block.loop, slot)
		block.loop = nil
	}
	if retry_after {
		_ = header(&slot.ctx.request, "Retry-After", "1")
	}
	if block.ops.finish != nil {
		block.ops.finish(slot, err)
	} else {
		late_detach_req(slot)
		_, _ = flush_outcome(&slot.ctx.request, err)
	}
	late_slot_release(slot)
}

// blocking_work_run runs the handler on a pool thread and queues its result for the loop.
@(private)
blocking_work_run :: proc(work: ^work_pool.Work) {
	slot := cast(^Late_Slot)work.data
	block := slot.block
	if block == nil {
		return
	}
	res: Res
	if sync.atomic_load_explicit(&block.cancel_flag, .Acquire) == 0 {
		res = block.handler(rawptr(&block.hctx))
		switch v in res {
		case nil:
		case Body:
		case Http_Error:
		case Later:
			res = Http_Error{status = 500, message = "deferred reply in a blocking handler"}
		case Streamed:
			res = Http_Error{status = 500, message = "stream not supported in a blocking handler"}
		}
	}
	sync.mutex_lock(&block.guard.mu)
	block.result = res
	block.handler_done = true
	ctrl := block.loop
	closing := block.loop_closing
	sync.mutex_unlock(&block.guard.mu)
	if !closing && ctrl != nil {
		should_wake := false
		sync.mutex_lock(&ctrl.mu)
		block.done_next = nil
		if ctrl.done_tail != nil {
			ctrl.done_tail.block.done_next = slot
		} else {
			ctrl.done_head = slot
		}
		ctrl.done_tail = slot
		if !ctrl.wake_pending {
			ctrl.wake_pending = true
			should_wake = true
		}
		sync.mutex_unlock(&ctrl.mu)
		if should_wake && ctrl.ll != nil && ctrl.ll.lp != nil {
			ctrl.wake.run = blocking_done_job
			ctrl.wake.data = ctrl
			if err := loop.loop_post(ctrl.ll.lp, &ctrl.wake); err != .None && err != .System {
				// The loop is closed: its cleanup waits for active work and frees the slots.
				sync.mutex_lock(&ctrl.mu)
				ctrl.wake_pending = false
				sync.mutex_unlock(&ctrl.mu)
			}
		}
	}
	blocking_work_finished(ctrl)
}

// blocking_done_job drains all finished blocking handlers of a loop in one loop callback.
@(private)
blocking_done_job :: proc(l: ^loop.Loop, post: ^loop.Post) {
	ctrl := cast(^Block_Loop)post.data
	if ctrl == nil {
		return
	}
	sync.mutex_lock(&ctrl.mu)
	ctrl.wake_pending = false
	first := ctrl.done_head
	ctrl.done_head, ctrl.done_tail = nil, nil
	sync.mutex_unlock(&ctrl.mu)
	for slot := first; slot != nil; {
		next: ^Late_Slot
		if block := slot.block; block != nil {
			next = block.done_next
		}
		blocking_complete(slot, l)
		slot = next
	}
}

// blocking_complete applies a finished handler result or discards it after a timeout or abort.
@(private)
blocking_complete :: proc(slot: ^Late_Slot, lp: ^loop.Loop) {
	block := slot.block
	if block == nil {
		return
	}
	sync.mutex_lock(&block.guard.mu)
	loop_done := block.guard.loop_done
	cancelled := sync.atomic_load_explicit(&block.cancel_flag, .Acquire) != 0
	result := block.result
	callbacks: ^Cancel_Node
	finish_503 := false
	if !loop_done && cancelled {
		// stop cancelled the handler before it finished; no answer is sent.
		block.guard.loop_done = true
		block.cancel_requested = true
		callbacks = block.on_cancel_head
		block.on_cancel_head, block.on_cancel_tail = nil, nil
		finish_503 = true
		loop_done = true
	} else if !loop_done {
		block.guard.loop_done = true
	}
	sync.mutex_unlock(&block.guard.mu)
	if loop_done && !finish_503 {
		blocking_release_slot(slot)
		return
	}
	if lp != nil && loop.timer_active(&slot.timer) {
		loop.timer_stop(lp, &slot.timer)
	}
	if finish_503 {
		late_detach_req(slot)
		blocking_run_cancel_callbacks(slot, callbacks)
		if slot.landed && slot.ctx.request._hooks != nil {
			late_hooks_finish(slot, 503, 0)
		}
		blocking_release_slot(slot)
		return
	}
	blocking_apply_handler(slot)
	if block.ops.finish != nil {
		block.ops.finish(slot, result)
	} else {
		late_detach_req(slot)
		_, _ = flush_outcome(&slot.ctx.request, result)
	}
	blocking_release_slot(slot)
}

// blocking_apply_handler copies the response parts of a finished handler back to the answer side.
@(private)
blocking_apply_handler :: proc(slot: ^Late_Slot) {
	block := slot.block
	if block == nil {
		return
	}
	ans := &slot.ctx
	hc := &block.hctx
	n := min(hc.resp_hdr_len, INLINE_RESP_HEADERS)
	if len(hc._more_headers) == 0 {
		copy(ans.resp_headers[:n], hc.resp_headers[:n])
	}
	ans.resp_hdr_len = hc.resp_hdr_len
	ans._more_headers = hc._more_headers
	ans._hooks = hc._hooks
	ans._values = hc._values
	ans._form = hc._form
	ans.jwt_claims = hc.jwt_claims
	ans.jwt_header = hc.jwt_header
	ans.jwt_payload = hc.jwt_payload
	ans.jwt_verified = hc.jwt_verified
}

// blocking_release_slot removes one finished blocking slot from its loop and releases it. A held
// slot is unlinked only: its answer goes out through the held path, which releases it at the end.
@(private)
blocking_release_slot :: proc(slot: ^Late_Slot) {
	if slot == nil {
		return
	}
	if block := slot.block; block != nil && block.loop != nil {
		ctrl := block.loop
		block.loop = nil
		blocking_ctrl_unlink(ctrl, slot)
	}
	late_slot_release(slot)
}

// blocking_timeout_slot answers 504 at the time limit while the handler keeps running. Loop thread only.
@(private)
blocking_timeout_slot :: proc(slot: ^Late_Slot) {
	block := slot.block
	if block == nil {
		return
	}
	sync.mutex_lock(&block.guard.mu)
	if block.guard.loop_done || block.handler_done {
		sync.mutex_unlock(&block.guard.mu)
		return
	}
	block.guard.loop_done = true
	block.cancel_requested = true
	// Release publishes the flag to the handler's Acquire load in cancelled().
	sync.atomic_store_explicit(&block.cancel_flag, 1, .Release)
	callbacks := block.on_cancel_head
	block.on_cancel_head, block.on_cancel_tail = nil, nil
	sync.mutex_unlock(&block.guard.mu)
	blocking_run_cancel_callbacks(slot, callbacks)
	status := slot.timeout_status
	if status == 0 {
		status = 504
	}
	message := slot.timeout_message
	if len(message) == 0 {
		message = "Gateway Timeout"
	}
	if block.ops.finish != nil {
		block.ops.finish(slot, Http_Error{status = status, message = message})
	} else {
		late_detach_req(slot)
		_, _ = flush_outcome(&slot.ctx.request, Http_Error{status = status, message = message})
	}
}

// blocking_on_abort ends a blocking request whose client left. Loop thread only.
@(private)
blocking_on_abort :: proc(slot: ^Late_Slot) {
	slot.raw_req = nil
	block := slot.block
	if block == nil {
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&block.guard.mu)
	if block.guard.loop_done {
		sync.mutex_unlock(&block.guard.mu)
		return
	}
	block.guard.loop_done = true
	block.cancel_requested = true
	// Release publishes the flag to the handler's Acquire load in cancelled().
	sync.atomic_store_explicit(&block.cancel_flag, 1, .Release)
	callbacks := block.on_cancel_head
	block.on_cancel_head, block.on_cancel_tail = nil, nil
	sync.mutex_unlock(&block.guard.mu)
	if ll != nil && ll.lp != nil && loop.timer_active(&slot.timer) {
		loop.timer_stop(ll.lp, &slot.timer)
	}
	blocking_run_cancel_callbacks(slot, callbacks)
	if slot.landed && slot.ctx.request._hooks != nil {
		stopped := false
		if ll != nil {
			sync.mutex_lock(&ll.mu)
			stopped = ll.stopping
			sync.mutex_unlock(&ll.mu)
		}
		late_hooks_finish(slot, 503 if stopped else 499, 0)
	}
}

// blocking_ctx_of casts a context pointer to Ctx(S), whose layout is the same for every state.
@(private)
blocking_ctx_of :: proc(p: rawptr, $S: typeid) -> ^Ctx(S) {
	return cast(^Ctx(S))p
}
