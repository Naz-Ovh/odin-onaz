package task

// Stage 1 executor: pump runs queued jobs inline on the calling
// (consumer) thread. There are no worker threads in stage 1.

import sync "core:sync"

// pump executes queued jobs on the calling thread and returns how many
// job procs ran. Bounded: with max_jobs < 0 it executes at most the
// entries queued at entry (snapshot — jobs submitted during pump wait
// for a later pump); with max_jobs >= 0 it executes at most max_jobs
// (tombstones from queued cancellation are skipped and do not count).
// The pool mutex is never held across a job proc. A job may call
// submit, cancel and shutdown; it must not call pump, next_result,
// release_result or destroy (debug-asserted via in_job). After
// shutdown, pump still drains already-queued jobs.
pump :: proc(pool: ^Pool, max_jobs: int = -1) -> int {
	if !pool_live(pool) {
		return 0
	}
	sync.mutex_lock(&pool.mu)
	if pool.in_pump {
		// Re-entrant call (in_job implies in_pump in stage 1): from a
		// job proc, or synchronously from a wake callback fired during
		// pump. The outer pump owns the queue; refuse rather than
		// recurse. Wake callbacks are signal-only (see fire_wake).
		sync.mutex_unlock(&pool.mu)
		return 0
	}
	pool.in_pump = true
	snapshot := pool.submit_count
	sync.mutex_unlock(&pool.mu)
	defer {
		sync.mutex_lock(&pool.mu)
		pool.in_pump = false
		sync.mutex_unlock(&pool.mu)
	}

	executed := 0
	processed := 0
	for {
		sync.mutex_lock(&pool.mu)
		if processed >= snapshot || pool.submit_count == 0 {
			sync.mutex_unlock(&pool.mu)
			break
		}
		if max_jobs >= 0 && executed >= max_jobs {
			sync.mutex_unlock(&pool.mu)
			break
		}
		entry := pool.submit_ring[pool.submit_head]
		pool.submit_ring[pool.submit_head] = {}
		pool.submit_head = (pool.submit_head + 1) % len(pool.submit_ring)
		pool.submit_count -= 1
		processed += 1
		if entry.tombstone {
			sync.mutex_unlock(&pool.mu)
			continue
		}
		slot := &pool.slots[entry.job]
		assert(slot.state == .Queued, "task.pump: live submit entry for non-queued slot")
		slot.state = .Running
		job_proc := slot.job_proc
		ctx := Job_Ctx{
			pool = pool,
			job = {index = entry.job, generation = slot.generation},
			user_data = slot.user_data,
		}
		pool.in_job = true
		sync.mutex_unlock(&pool.mu)

		job_proc(&ctx)

		sync.mutex_lock(&pool.mu)
		pool.in_job = false
		fire := false
		// The slot is still ours: it cannot be freed until its terminal
		// is released, and only this pump transitions Running -> ready.
		if slot.state == .Running && slot.generation == ctx.job.generation {
			slot.state = .Terminal_Ready
			slot.terminal_kind = .Finished
			slot.terminal_cancelled = slot.cancel_requested
			slot.terminal_seq = next_seq_locked(pool)
			fire = arm_wake_locked(pool)
		} else {
			assert(slot.state == .Terminal_Ready,
				"task.pump: job slot changed state under a running job")
		}
		sync.mutex_unlock(&pool.mu)
		fire_wake(pool, fire)
		executed += 1
	}
	return executed
}