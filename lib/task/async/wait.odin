package async

import "core:mem"
import "core:sync"
import thr "core:thread"
import "core:time"

import tstack "onaz:task/stack"
import workpool "onaz:task/work_pool"

// wake_after_done exchanges the word to DONE and wakes whoever claimed it, if anyone did.
wake_after_done :: proc(h: ^Header, alloc: mem.Allocator) {
	// Seq_Cst exchange pairs with every Seq_Cst claim on the word and publishes the result.
	old := sync.atomic_exchange_explicit(&h.word, WORD_DONE, .Seq_Cst)
	if old == WORD_DETACHED {
		mem.free(rawptr(h), alloc)
	} else if old == WORD_OWNER {
		unpark(rt.main_worker)
	} else if old != WORD_NONE && old != WORD_DONE {
		if (old & 1) != 0 {
			pw := dec_plain(old)
			// Seq_Cst park store changes the futex value before the signal below.
			sync.atomic_store_explicit(&pw.park, sync.Futex(1), .Seq_Cst)
			sync.futex_signal(&pw.park)
			// Release done store is the last touch: after it the waiter's stack may be gone.
			sync.atomic_store_explicit(&pw.done, 1, .Release)
		} else {
			waiter := dec_ptr(old)
			if w := current_worker(); w != nil {
				put_next(w, waiter)
			} else {
				// A pool thread owns no ring, so the shared list takes the waiter.
				push_shared_one(waiter)
			}
			wake_check()
		}
	}
	// Seq_Cst stopping load pairs with the store in stop and wakes the draining starting thread.
	if sync.atomic_load_explicit(&rt.stopping, .Seq_Cst) != 0 {
		unpark(rt.main_worker)
	}
}

// suspend_task switches the current light task back to its worker. The caller set pending and arg.
suspend_task :: proc(h: ^Header) -> bool {
	w := current_worker()
	if w == nil || current_task() != h {
		return false
	}
	resume_to := current_resume_to()
	if resume_to == nil {
		return false
	}
	tstack.switch_to(&h.storage.stack.sp, resume_to^)
	return true
}

// await_in_task stops a light task until its target finishes, then lets its worker run it again.
await_in_task :: proc(target: ^Header) {
	h := current_task()
	set_pending_target(h, target)
	h.pending = .Await
	_ = suspend_task(h)
	for {
		// Seq_Cst word load pairs with the finisher's Seq_Cst exchange to DONE.
		if sync.atomic_load_explicit(&target.word, .Seq_Cst) == WORD_DONE {
			return
		}
		set_pending_target(h, target)
		h.pending = .Await
		_ = suspend_task(h)
	}
}

// await_plain waits for a target on a thread that is no worker.
await_plain :: proc(target: ^Header) {
	waiter: Plain_Waiter
	// Seq_Cst word claim pairs with the finisher's Seq_Cst exchange to DONE.
	if _, ok := sync.atomic_compare_exchange_strong_explicit(&target.word, 0, enc_plain(&waiter), .Seq_Cst, .Seq_Cst); !ok {
		// Acquire word load pairs with the finisher's Seq_Cst exchange to DONE.
		for sync.atomic_load_explicit(&target.word, .Acquire) != WORD_DONE {
			sync.cpu_relax()
		}
		return
	}
	// Acquire park load pairs with the finisher's store before its signal.
	for sync.atomic_load_explicit(&waiter.park, .Acquire) == 0 {
		sync.futex_wait(&waiter.park, 0)
	}
	// Acquire done load: the finisher is a few instructions from its last touch of this stack.
	for sync.atomic_load_explicit(&waiter.done, .Acquire) == 0 {
		sync.cpu_relax()
	}
}

// await is the one use of a task that returns its result.
await :: proc(t: Task($R)) -> R {
	if t.inline {
		return t.inline_result
	}
	h := t.rec
	cur_task := current_task()
	cur_worker := current_worker()
	if cur_task != nil && cur_worker != nil {
		await_in_task(h)
	} else if cur_worker != nil {
		worker_loop(cur_worker, .Await_Main, h, {})
	} else {
		await_plain(h)
	}
	result: R
	if t.result_ptr != nil {
		result = t.result_ptr^
	}
	free_box(h)
	return result
}

// detach is the one use of a task that nobody reads.
detach :: proc(t: Task($R)) {
	if t.inline {
		return
	}
	h := t.rec
	for {
		// Seq_Cst word load pairs with the finisher's Seq_Cst exchange to DONE.
		cur := sync.atomic_load_explicit(&h.word, .Seq_Cst)
		if cur == WORD_DONE {
			free_box(h)
			return
		}
		if cur != WORD_NONE {
			// Another owner claimed the word, so that owner frees the box. Valid code never reaches this.
			return
		}
		// Seq_Cst word claim pairs with the finisher's Seq_Cst exchange. The finisher frees on DETACHED.
		if _, ok := sync.atomic_compare_exchange_strong_explicit(&h.word, 0, WORD_DETACHED, .Seq_Cst, .Seq_Cst); ok {
			return
		}
	}
}

// sleep waits in a task without holding its worker. On a plain thread it blocks that thread.
sleep :: proc(d: time.Duration) {
	h := current_task()
	w := current_worker()
	if h != nil && w != nil {
		if d <= 0 {
			yield()
			return
		}
		now := clock_now()
		deadline := time.tick_add(now, d)
		// The decision uses the sleep length from this same now, so the worker reads no second clock.
		set_want_shrink(h, rt.shrink_after > 0 && i64(d) > i64(rt.shrink_after))
		for {
			set_pending_deadline(h, deadline)
			h.pending = .Sleep
			_ = suspend_task(h)
			if !sleep_refused(h) {
				return
			}
			set_sleep_refused(h, false)
			if tick_ns(clock_now()) >= tick_ns(deadline) {
				return
			}
		}
	}
	if d <= 0 {
		thr.yield()
		return
	}
	if w != nil {
		worker_loop(w, .Sleep_Main, nil, time.tick_add(clock_now(), d))
		return
	}
	time.sleep(d)
}

// yield gives other ready tasks a turn on this worker. On a plain thread it yields the OS thread.
yield :: proc() {
	h := current_task()
	w := current_worker()
	if h == nil || w == nil {
		thr.yield()
		return
	}
	h.pending = .Yield
	h.arg = 0
	_ = suspend_task(h)
}

// thread_run finishes one blocking task on a pool thread and publishes completion.
thread_run :: proc(work: ^workpool.Work) {
	h := cast(^Header)work.data
	saved := context
	ctx := h.ctx
	local: Temp_Local
	local.alloc = ctx.allocator
	ctx.temp_allocator = temp_allocator_for(&local)
	context = ctx
	prev_task := current_task()
	prev_worker := current_worker()
	prev_resume := current_resume_to()
	set_current_task(nil)
	set_current_worker(nil)
	set_current_resume_to(nil)
	h.run(rawptr(h))
	destroy_temp_local(&local)
	context = saved
	set_current_task(prev_task)
	set_current_worker(prev_worker)
	set_current_resume_to(prev_resume)
	alloc := h.ctx.allocator
	// Release ext_ended increment pairs with Seq_Cst ended loads in counts_equal.
	sync.atomic_add_explicit(&rt.ext_ended, 1, .Release)
	wake_after_done(h, alloc)
}
