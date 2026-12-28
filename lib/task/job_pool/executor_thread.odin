#+build !js
#+build !wasi
#+build !orca
package job_pool

// Stage-2 threaded executor: N core:thread workers behind the same
// submit/result rings as executor_inline. Memory ordering: no atomics
// are used, so every shared pool field is guarded by pool.mu and the
// mutex release/acquire pairs are the happens-before edges — submit
// enqueue -> worker pop, cancel flag write -> cancelled() read,
// publish -> consumer drain, terminal write -> drain. Workers wait
// on submit_cond with mu held and re-check the predicate in a loop,
// so signals cannot be lost; idle workers block in cond_wait at 0%
// CPU (never polling). mu is never held across a job proc. destroy
// joins every worker before freeing, which orders the last worker
// touch of the pool and of user_data before the free.

import "base:runtime"
import sync "core:sync"
import "core:thread"

@(private)
start_workers :: proc(pool: ^Pool) -> Error {
	for i in 0 ..< pool.worker_count {
		th := thread.create(worker_main)
		if th == nil {
			// Roll back: flag shutdown under mu, then join whatever
			// already started so nothing touches the pool after the
			// caller frees it. Report .Bad_Size (resource failure).
			sync.mutex_lock(&pool.mu)
			pool.destroying = true
			pool.closing = true
			sync.cond_broadcast(&pool.submit_cond)
			sync.cond_broadcast(&pool.space_cond)
			sync.mutex_unlock(&pool.mu)
			join_workers(pool.threads)
			return .Bad_Size
		}
		th.data = pool
		th.user_index = i
		th.init_context = pool.config.init_context
		pool.threads[i] = th
		thread.start(th)
	}
	return .None
}

@(private)
join_workers :: proc(threads: []^thread.Thread) {
	for th in threads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
}

@(private)
worker_main :: proc(th: ^thread.Thread) {
	pool := cast(^Pool)th.data
	if th.init_context != nil {
		// core:thread's entry proc skips its default-temp destroy
		// when init_context is set, leaving that lifetime to us
		// (same condition core:thread uses for its own destroy).
		defer {
			if context.temp_allocator.procedure == runtime.default_temp_allocator_proc {
				runtime.default_temp_allocator_destroy(auto_cast context.temp_allocator.data)
			}
		}
	}
	for {
		sync.mutex_lock(&pool.mu)
		for pool.submit_count == 0 && !pool.closing && !pool.destroying {
			sync.cond_wait(&pool.submit_cond, &pool.mu)
		}
		if pool.destroying {
			sync.mutex_unlock(&pool.mu)
			return
		}
		entry, pok := pop_submit_locked(pool)
		if !pok {
			// closing and the ring is drained: shutdown exit.
			sync.mutex_unlock(&pool.mu)
			return
		}
		if entry.tombstone {
			sync.mutex_unlock(&pool.mu)
			continue
		}
		slot := &pool.slots[entry.job]
		assert(slot.state == .Queued, "task.worker: live submit entry for non-queued slot")
		slot.state = .Running
		job_proc := slot.job_proc
		ctx := Job_Ctx{
			pool = pool,
			job = {index = entry.job, generation = slot.generation},
			user_data = slot.user_data,
		}
		sync.mutex_unlock(&pool.mu)

		in_job_thread = true
		current_job = ctx
		current_job_valid = true
		job_proc(&ctx)
		// Clear before finish_job_locked: an internal assert there
		// must not be attributed to this (already returned) job.
		current_job_valid = false
		current_job = {}

		sync.mutex_lock(&pool.mu)
		fire := finish_job_locked(pool, slot, ctx.job)
		sync.mutex_unlock(&pool.mu)
		fire_wake(pool, fire)
		in_job_thread = false
	}
}
