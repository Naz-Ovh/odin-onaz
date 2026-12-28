package ono

import "core:sync"
import "onaz:net/loop"
import work_pool "onaz:task/work_pool"

// Block_Loop is the active blocking slots and running work of one loop, made on first use.
@(private)
Block_Loop :: struct {
	mu:           sync.Mutex,
	cond:         sync.Cond,
	ll:           ^Late_Loop,
	slots:        [dynamic]^Late_Slot,
	active_works: int,
	async_active: int, // Async handlers in flight on this loop; guarded by mu.
	closing:      bool,
	done_head:    ^Late_Slot, // Finished works that wait for the loop, oldest first.
	done_tail:    ^Late_Slot,
	wake:         loop.Post,
	wake_pending: bool,
}

// blocking_options_check records wrong blocking pool settings for app_error.
@(private)
blocking_options_check :: proc(root: ^App($S)) {
	o := &root.options
	if o.blocking_threads < 0 || o.blocking_threads > 65536 {
		app_note(root, "App_Options", "blocking_threads", "must be between 0 and 65536")
	}
	if o.blocking_waiting < 0 {
		app_note(root, "App_Options", "blocking_waiting", "must not be negative")
	}
}

// blocking_app_destroy stops the pool of the app and waits for its threads to end.
@(private)
blocking_app_destroy :: proc(root: ^App($S)) {
	if root == nil {
		return
	}
	if sync.atomic_load(&root._block_pool_state) == .Ready {
		work_pool.pool_destroy(&root._block_pool)
		sync.atomic_store_explicit(&root._block_pool_state, .Unused, .Release)
	}
}

// blocking_pool_get returns the pool of the app, starting it on first use.
@(private)
blocking_pool_get :: proc(root: ^App($S)) -> (^work_pool.Pool, bool) {
	if sync.atomic_load_explicit(&root._block_pool_state, .Acquire) == .Ready {
		return &root._block_pool, true
	}
	sync.mutex_lock(&root._block_mu)
	state := sync.atomic_load_explicit(&root._block_pool_state, .Acquire)
	if state == .Unused {
		options := work_pool.Options{
			max_threads = root.options.blocking_threads,
			max_waiting = root.options.blocking_waiting,
		}
		allocator := root.allocator
		if allocator.procedure == nil {
			allocator = context.allocator
		}
		err := work_pool.pool_init(&root._block_pool, options, allocator)
		state = .Ready if err == .None else .Failed
		// Release publishes the initialized pool fields to the Acquire load above.
		sync.atomic_store_explicit(&root._block_pool_state, state, .Release)
	}
	sync.mutex_unlock(&root._block_mu)
	return &root._block_pool, state == .Ready
}

// blocking_ctrl_get returns the control block of a loop, making it on first use. Loop thread only.
@(private)
blocking_ctrl_get :: proc(ll: ^Late_Loop) -> (^Block_Loop, bool) {
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	if ctrl := ll.block_ctrl; ctrl != nil {
		return ctrl, true
	}
	ctrl, err := new(Block_Loop, ll.allocator)
	if err != nil {
		return nil, false
	}
	ctrl^ = {}
	ctrl.ll = ll
	slots, serr := make([dynamic]^Late_Slot, 0, 0, ll.allocator)
	if serr != nil {
		free(ctrl, ll.allocator)
		return nil, false
	}
	ctrl.slots = slots
	ll.block_ctrl = ctrl
	return ctrl, true
}

// blocking_ctrl_unlink removes one slot from the active list of its loop.
@(private)
blocking_ctrl_unlink :: proc(ctrl: ^Block_Loop, slot: ^Late_Slot) {
	if ctrl == nil || slot == nil {
		return
	}
	block := slot.block
	if block == nil {
		return
	}
	sync.mutex_lock(&ctrl.mu)
	defer sync.mutex_unlock(&ctrl.mu)
	idx := block.block_index
	n := len(ctrl.slots)
	if idx < 0 || idx >= n || ctrl.slots[idx] != slot {
		block.block_index = -1
		return
	}
	last := ctrl.slots[n - 1]
	if idx != n - 1 {
		ctrl.slots[idx] = last
		if last != nil && last.block != nil {
			last.block.block_index = idx
		}
	}
	_ = pop(&ctrl.slots)
	block.block_index = -1
}

// blocking_work_finished counts one finished handler work on its loop control block.
@(private)
blocking_work_finished :: proc(ctrl: ^Block_Loop, async_mode := false) {
	if ctrl == nil {
		return
	}
	sync.mutex_lock(&ctrl.mu)
	if async_mode && ctrl.async_active > 0 {
		ctrl.async_active -= 1
	}
	if ctrl.active_works > 0 {
		ctrl.active_works -= 1
	}
	if ctrl.active_works == 0 {
		sync.cond_broadcast(&ctrl.cond)
	}
	sync.mutex_unlock(&ctrl.mu)
}

// blocking_mark_cancelled sets the cancel flag of every active blocking slot of a loop. It is
// called with ll.mu held, so cleanup cannot detach the control block.
@(private)
blocking_mark_cancelled :: proc(ctrl: ^Block_Loop) {
	if ctrl == nil {
		return
	}
	sync.mutex_lock(&ctrl.mu)
	for slot in ctrl.slots {
		if slot == nil {
			continue
		}
		if block := slot.block; block != nil {
			// Release publishes cancellation; the handler pairs with Acquire in cancelled().
			sync.atomic_store_explicit(&block.cancel_flag, 1, .Release)
		}
	}
	sync.mutex_unlock(&ctrl.mu)
}

// blocking_mw_name_after returns the middleware name when run needs loop state after blocking.
@(private)
blocking_mw_name_after :: proc(run: proc(c: ^Ctx($S), data: rawptr) -> Res) -> string {
	cache: proc(c: ^Ctx(S), data: rawptr) -> Res = cache_run
	if run == cache {
		return "cache"
	}
	metrics: proc(c: ^Ctx(S), data: rawptr) -> Res = metrics_run
	if run == metrics {
		return "metrics"
	}
	request_id: proc(c: ^Ctx(S), data: rawptr) -> Res = request_id_run
	if run == request_id {
		return "request_id"
	}
	idempotency: proc(c: ^Ctx(S), data: rawptr) -> Res = idempotency_run
	if run == idempotency {
		return "idempotency"
	}
	timeout: proc(c: ^Ctx(S), data: rawptr) -> Res = timeout_run
	if run == timeout {
		return "timeout"
	}
	return ""
}

// blocking_entries_scan checks one chain of entries and records a forbidden middleware after
// a detached entry (blocking or async). seen_detached tells if one was already in the chain.
@(private)
blocking_entries_scan :: proc(root: ^App($S), entries: []Chain_Entry(S), seen_detached: ^bool) -> bool {
	for entry in entries {
		blocking: proc(c: ^Ctx(S), data: rawptr) -> Res = blocking_run
		async_mw: proc(c: ^Ctx(S), data: rawptr) -> Res = async_run_mw
		if entry.run == blocking || entry.run == async_mw {
			seen_detached^ = true
			continue
		}
		if seen_detached^ {
			if name := blocking_mw_name_after(entry.run); len(name) > 0 {
				app_note(root, "middleware", name, "put it before a blocking or async middleware in the chain")
				return false
			}
		}
		some: proc(c: ^Ctx(S), data: rawptr) -> Res = some_run
		if entry.run == some && entry.data != nil {
			for alt in (^Some_Data(S))(entry.data).alts {
				nested := false
				if !blocking_entries_scan(root, alt, &nested) {
					return false
				}
			}
		}
	}
	return true
}

// blocking_chain_check checks one chain for middleware that needs the loop after a detached entry.
@(private)
blocking_chain_check :: proc(root: ^App($S), chain: []Chain_Entry(S)) -> bool {
	seen_detached := false
	return blocking_entries_scan(root, chain, &seen_detached)
}

// blocking_ids_check checks middleware lists in chain order, for the registration calls.
@(private)
blocking_ids_check :: proc(root: ^App($S), lists: ..[]int) -> bool {
	seen_detached := false
	for list in lists {
		for id in list {
			if id < 0 || id >= len(root.mw_items) {
				continue
			}
			if !blocking_entries_scan(root, root.mw_items[id].entries, &seen_detached) {
				return false
			}
		}
	}
	return true
}

// blocking_chains_check checks every compiled route and fallback chain of the app.
@(private)
blocking_chains_check :: proc(root: ^App($S)) -> bool {
	ok := true
	for &route in root.routes {
		ok = blocking_chain_check(root, route.chain) && ok
	}
	for &host in root.hosts {
		for &route in host.routes {
			ok = blocking_chain_check(root, route.chain) && ok
		}
	}
	ok = blocking_chain_check(root, root.not_found_chain) && ok
	ok = blocking_chain_check(root, root.method_not_allowed_chain) && ok
	for &fg in root.fallbacks {
		ok = blocking_chain_check(root, fg.not_found_chain) && ok
		ok = blocking_chain_check(root, fg.method_not_allowed_chain) && ok
	}
	return ok
}

// blocking_loop_cleanup cancels the blocking handlers of one loop, runs their cancel callbacks,
// waits for their pool work to return and releases every slot. Loop thread only.
@(private)
blocking_loop_cleanup :: proc(ll: ^Late_Loop, lp: ^loop.Loop) {
	if ll == nil {
		return
	}
	sync.mutex_lock(&ll.mu)
	ctrl := ll.block_ctrl
	ll.block_ctrl = nil
	sync.mutex_unlock(&ll.mu)
	if ctrl == nil {
		return
	}
	sync.mutex_lock(&ctrl.mu)
	ctrl.closing = true
	slots := ctrl.slots
	ctrl.slots = nil
	sync.mutex_unlock(&ctrl.mu)
	for slot in slots {
		if slot == nil {
			continue
		}
		block := slot.block
		if block == nil {
			continue
		}
		if lp != nil {
			if loop.timer_active(&slot.timer) {
				loop.timer_stop(lp, &slot.timer)
			}
			if loop.timer_active(&slot.after_timer) {
				loop.timer_stop(lp, &slot.after_timer)
			}
		}
		callbacks: ^Cancel_Node
		finish_503 := false
		sync.mutex_lock(&block.guard.mu)
		block.loop_closing = true
		if !block.guard.loop_done {
			block.guard.loop_done = true
			block.cancel_requested = true
			// Release publishes cancellation; the handler pairs with Acquire in cancelled().
			sync.atomic_store_explicit(&block.cancel_flag, 1, .Release)
			callbacks = block.on_cancel_head
			block.on_cancel_head, block.on_cancel_tail = nil, nil
			finish_503 = true
		}
		sync.mutex_unlock(&block.guard.mu)
		if callbacks != nil {
			blocking_run_cancel_callbacks(slot, callbacks)
		}
		if finish_503 {
			late_detach_req(slot)
			if slot.landed && slot.ctx.request._hooks != nil {
				late_hooks_finish(slot, 503, 0)
			}
		}
	}
	sync.mutex_lock(&ctrl.mu)
	for ctrl.active_works > 0 {
		sync.cond_wait(&ctrl.cond, &ctrl.mu)
	}
	ctrl.done_head, ctrl.done_tail = nil, nil
	ctrl.wake_pending = false
	sync.mutex_unlock(&ctrl.mu)
	for slot in slots {
		if slot != nil {
			late_slot_release(slot)
		}
	}
	if slots != nil {
		delete(slots)
	}
	free(ctrl, ll.allocator)
}
