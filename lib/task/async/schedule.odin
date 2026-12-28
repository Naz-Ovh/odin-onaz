package async

import "base:runtime"
import "core:mem"
import "core:sync"
import thr "core:thread"
import "core:time"

import tstack "onaz:task/stack"
import workpool "onaz:task/work_pool"

// Loop_Mode says why a worker loop is running and when it ends. Extra also drains the starting thread in stop.
Loop_Mode :: enum {
	Extra,
	Await_Main,
	Sleep_Main,
}

// worker_loop picks, searches and parks until the mode end condition holds.
worker_loop :: proc(w: ^Worker, mode: Loop_Mode, target: ^Header, deadline: time.Tick) {
	for {
		if end_reached(mode, target, deadline) {
			break
		}
		t := pick_task(w)
		if t == nil {
			if w.shrink_n > 0 {
				flush_shrink_batch(w)
			}
			t = search(w, mode, target, deadline)
		}
		if t == nil {
			if w.shrink_n > 0 {
				flush_shrink_batch(w)
			}
			park_worker(w, mode, target, deadline)
			continue
		}
		if w.searching {
			stop_searching(w)
		}
		pass_timer_role()
		run_task(w, t)
	}
	if w.shrink_n > 0 {
		flush_shrink_batch(w)
	}
	set_current_task(nil)
	if w.searching {
		stop_searching(w)
	}
	pass_timer_role()
}

// pass_timer_role wakes a helper when timers run and no parked worker waits for them, before this worker gets busy.
pass_timer_role :: #force_inline proc() {
	// Seq_Cst loads pair with insert_timer and with the role claim in park_worker.
	if sync.atomic_load_explicit(&rt.earliest, .Seq_Cst) != 0 && sync.atomic_load_explicit(&rt.timer_worker, .Seq_Cst) == -1 {
		wake_check()
	}
}

// worker_thread_entry runs one extra worker until stop sets stopping.
worker_thread_entry :: proc(t: ^thr.Thread) {
	w := cast(^Worker)t.data
	context.allocator = rt.allocator
	set_current_worker(w)
	set_current_task(nil)
	set_current_resume_to(&w.resume_sp)
	worker_loop(w, .Extra, nil, {})
	if w.has_warm {
		warm := w.warm
		tstack.stack_release(&rt.stacks, &warm)
		w.has_warm = false
	}
	set_current_worker(nil)
	set_current_task(nil)
	set_current_resume_to(nil)
}

// free_box frees a task box with the allocator recorded in its header context.
free_box :: proc(h: ^Header) {
	mem.free(rawptr(h), h.ctx.allocator)
}

// run_task switches to one ready task and acts on what it asked for when it stopped.
run_task :: proc(w: ^Worker, h: ^Header) {
	if !has_stack_flag(h) {
		if w.has_warm {
			h.storage.stack = w.warm
			w.warm = {}
			w.has_warm = false
		} else {
			s, serr := tstack.stack_acquire(&rt.stacks, task_entry)
			if serr != .None {
				hand_to_pool(w, h)
				return
			}
			h.storage.stack = s
		}
		mark_stack_ready(h)
	} else if want_shrink_flag(h) {
		if !resolve_shrink_task(h) {
			// A failed restore keeps the task stopped, so it goes back to the shared list.
			push_shared_one(h)
			wake_check()
			return
		}
	}
	for {
		// The worker and its resume slot never change on a thread, so only the task is set here.
		set_current_task(h)
		tstack.switch_to(&w.resume_sp, stack_of(h).sp)
		switch h.pending {
		case .None:
			h.pending = .None
			_ = ring_push_owner(w, h)
			return
		case .Yield:
			h.pending = .None
			if ring_push_owner(w, h) == .Shared {
				wake_check()
			}
			return
		case .Sleep:
			deadline := pending_deadline(h)
			h.pending = .None
			queued := buffer_sleep_task(w, h, deadline) if want_shrink_flag(h) else insert_timer(h, deadline)
			if !queued {
				// No memory for the timer: the task runs again and asks once more until its time has come.
				set_sleep_refused(h, true)
				if ring_push_owner(w, h) == .Shared {
					wake_check()
				}
			}
			return
		case .Await:
			target := pending_target(h)
			h.pending = .None
			// Seq_Cst word claim pairs with the finisher's Seq_Cst exchange to DONE.
			if _, ok := sync.atomic_compare_exchange_strong_explicit(&target.word, 0, enc_ptr(h), .Seq_Cst, .Seq_Cst); ok {
				return
			}
			// A failed claim means the target ended, so run this task again at once.
		case .Finish:
			finish_light_task(w, h)
			return
		}
	}
}

// task_entry is the first frame on a task stack. It stays as the runner when a warm stack is reused.
task_entry :: proc "c" () {
	context = runtime.default_context()
	for {
		h := current_task()
		local: Temp_Local = ---
		local.alloc = h.ctx.allocator
		local.ready = false
		context = h.ctx
		context.temp_allocator = temp_allocator_for(&local)
		h.run(rawptr(h))
		destroy_temp_local(&local)
		h.pending = .Finish
		resume_to := current_resume_to()
		tstack.switch_to(&stack_of(h).sp, resume_to^)
	}
}

// finish_light_task keeps or releases the finished stack, then publishes completion.
finish_light_task :: proc(w: ^Worker, h: ^Header) {
	s := h.storage.stack
	if !w.has_warm {
		w.warm = s
		w.has_warm = true
	} else {
		tstack.stack_release(&rt.stacks, &s)
	}
	alloc := h.ctx.allocator
	// Release ended store pairs with Seq_Cst ended loads in counts_equal. Only this worker writes it.
	sync.atomic_store_explicit(&w.ended, sync.atomic_load_explicit(&w.ended, .Relaxed) + 1, .Release)
	wake_after_done(h, alloc)
}

// hand_to_pool runs a light task on the blocking pool when no stack can be taken, or here when the pool refuses it.
hand_to_pool :: proc(w: ^Worker, h: ^Header) {
	h.storage.pool = workpool.Work{run = thread_run, data = rawptr(h)}
	if workpool.pool_submit(&rt.pool, &h.storage.pool) == .None {
		return
	}
	// The pool has no room or no thread, so this worker runs the task itself.
	prev_task := current_task()
	prev_worker := current_worker()
	prev_resume := current_resume_to()
	set_current_task(nil)
	set_current_worker(nil)
	set_current_resume_to(nil)
	run_inline_box(h)
	set_current_task(prev_task)
	set_current_worker(prev_worker)
	set_current_resume_to(prev_resume)
	alloc := h.ctx.allocator
	// Release ext_ended increment pairs with Seq_Cst ended loads in counts_equal.
	sync.atomic_add_explicit(&rt.ext_ended, 1, .Release)
	_ = w
	wake_after_done(h, alloc)
}
