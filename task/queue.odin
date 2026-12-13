package task

// Bounded queues, publication, drain and cancellation for stage 1.
// One mutex guards everything on the pool (submit ring, result ring,
// progress slots, job slots/terminals, wake_armed, closing/destroying);
// see docs/code/onaz-task.md section 3.4 for the no-lost-wake protocol.
// No proc here allocates.

import "core:mem"
import sync "core:sync"

// submit enqueues job for a later pump. It never blocks: a full submit
// ring or no free job slot yields .Queue_Full, a shut pool yields
// .Shutting_Down. user_data is borrowed (see README lifetime rules).
// Callable from the consumer thread and from inside a job proc (the
// job is deferred to a later pump; see pump).
@(require_results)
submit :: proc(pool: ^Pool, job: Job_Proc, user_data: rawptr) -> (id: Job_Id, err: Error) {
	if !pool_live(pool) || job == nil {
		return {}, .Invalid_Config
	}
	sync.mutex_lock(&pool.mu)
	defer sync.mutex_unlock(&pool.mu)
	if pool.destroying || pool.state != .Live {
		return {}, .Shutting_Down
	}
	if pool.closing {
		return {}, .Shutting_Down
	}
	if pool.submit_count >= len(pool.submit_ring) {
		return {}, .Queue_Full
	}
	free_idx := -1
	for idx in 0 ..< len(pool.slots) {
		if pool.slots[idx].state == .Free {
			free_idx = idx
			break
		}
	}
	if free_idx < 0 {
		return {}, .Queue_Full
	}
	slot := &pool.slots[free_idx]
	slot.state = .Queued
	slot.job_proc = job
	slot.user_data = user_data
	slot.cancel_requested = false
	slot.progress_dirty = false
	slot.terminal_cancelled = false
	tail := (pool.submit_head + pool.submit_count) % len(pool.submit_ring)
	pool.submit_ring[tail] = Submit_Entry{job = u32(free_idx)}
	pool.submit_count += 1
	// Signal under mu: a worker re-checks submit_count under mu
	// before waiting, so this wake-up cannot be lost between the
	// enqueue above and the worker's wait.
	sync.cond_signal(&pool.submit_cond)
	return {index = u32(free_idx), generation = slot.generation}, .None
}

// pop_submit_locked assumes pool.mu is held. Pops the head entry
// (possibly a cancellation tombstone) and shrinks the ring.
@(private)
pop_submit_locked :: proc(pool: ^Pool) -> (entry: Submit_Entry, ok: bool) {
	if pool.submit_count == 0 {
		return {}, false
	}
	entry = pool.submit_ring[pool.submit_head]
	pool.submit_ring[pool.submit_head] = {}
	pool.submit_head = (pool.submit_head + 1) % len(pool.submit_ring)
	pool.submit_count -= 1
	return entry, true
}

// finish_job_locked assumes pool.mu is held and the job proc has
// returned. Writes the reserved .Finished terminal exactly once and
// reports whether the wake must fire after unlocking. Shared by the
// inline pump and the threaded workers. The slot is still the
// executor's: it cannot be freed until its terminal is released, and
// only the executor that ran the job transitions Running -> ready.
@(private)
finish_job_locked :: proc(pool: ^Pool, slot: ^Job_Slot, job: Job_Id) -> bool {
	if slot.state == .Running && slot.generation == job.generation {
		slot.state = .Terminal_Ready
		slot.terminal_kind = .Finished
		slot.terminal_cancelled = slot.cancel_requested
		slot.terminal_seq = next_seq_locked(pool)
		return arm_wake_locked(pool)
	}
	assert(slot.state == .Terminal_Ready,
		"task: job slot changed state under a running job")
	return false
}

// cancel requests cancellation. Queued: the job never runs, a reserved
// .Cancelled terminal is written now (slot held until it is drained and
// released), the submit entry becomes a tombstone. Running: only the
// flag is set (cooperative; publishes are then rejected). Unknown,
// stale, or already-terminal ids return false and change nothing.
cancel :: proc(pool: ^Pool, id: Job_Id) -> bool {
	if !pool_live(pool) || id.generation == 0 || !job_index_valid(pool, id.index) {
		return false
	}
	sync.mutex_lock(&pool.mu)
	slot := &pool.slots[id.index]
	if slot.generation != id.generation {
		sync.mutex_unlock(&pool.mu)
		return false
	}
	fire := false
	switch slot.state {
	case .Queued:
		slot.state = .Terminal_Ready
		slot.terminal_kind = .Cancelled
		slot.terminal_cancelled = true
		slot.terminal_seq = next_seq_locked(pool)
		for i in 0 ..< pool.submit_count {
			e := &pool.submit_ring[(pool.submit_head+i) % len(pool.submit_ring)]
			if e.job == id.index && !e.tombstone {
				e.tombstone = true
				break
			}
		}
		fire = arm_wake_locked(pool)
	case .Running:
		slot.cancel_requested = true
	case .Free, .Terminal_Ready, .Retired:
		sync.mutex_unlock(&pool.mu)
		return false
	}
	sync.mutex_unlock(&pool.mu)
	fire_wake(pool, fire)
	return true
}

// publish_result copies size bytes into a free result-ring record.
// Returns false (changing nothing) for a cancelled/finished job, an
// oversize or nil-with-size payload, or a full ring. Accepted records
// are never evicted or overwritten, borrowed ones included.
publish_result :: proc(ctx: ^Job_Ctx, data: rawptr, size: int) -> bool {
	if ctx == nil || !pool_live(ctx.pool) {
		return false
	}
	if size < 0 || (size > 0 && data == nil) {
		return false
	}
	pool := ctx.pool
	if size > pool.config.max_result_bytes {
		return false
	}
	sync.mutex_lock(&pool.mu)
	slot, ok := slot_of(pool, ctx)
	if !ok || slot.cancel_requested {
		sync.mutex_unlock(&pool.mu)
		return false
	}
	if pool.result_count >= len(pool.results) {
		sync.mutex_unlock(&pool.mu)
		return false
	}
	idx := (pool.result_head + pool.result_count) % len(pool.results)
	off := idx * pool.config.max_result_bytes
	if size > 0 {
		mem.copy(cast(rawptr)&pool.arena[off], data, size)
	}
	pool.results[idx] = Result_Entry{
		seq = next_seq_locked(pool),
		job = u32(ctx.job.index),
		off = u32(off),
		len = u32(size),
	}
	pool.result_count += 1
	fire := arm_wake_locked(pool)
	sync.mutex_unlock(&pool.mu)
	fire_wake(pool, fire)
	return true
}

// publish_progress records the latest permille (0..1000) for the job,
// overwriting any undelivered value. Returns false for a cancelled or
// finished job or an out-of-range value.
publish_progress :: proc(ctx: ^Job_Ctx, permille: u32) -> bool {
	if ctx == nil || !pool_live(ctx.pool) || permille > 1000 {
		return false
	}
	pool := ctx.pool
	sync.mutex_lock(&pool.mu)
	slot, ok := slot_of(pool, ctx)
	if !ok || slot.cancel_requested {
		sync.mutex_unlock(&pool.mu)
		return false
	}
	slot.permille = permille
	slot.progress_dirty = true
	slot.progress_seq = next_seq_locked(pool)
	fire := arm_wake_locked(pool)
	sync.mutex_unlock(&pool.mu)
	fire_wake(pool, fire)
	return true
}

// cancelled reports whether cancellation was requested for this job.
// It briefly takes the pool mutex; never call it while holding that
// mutex (no library proc does).
cancelled :: proc(ctx: ^Job_Ctx) -> bool {
	if ctx == nil || !pool_live(ctx.pool) {
		return false
	}
	pool := ctx.pool
	sync.mutex_lock(&pool.mu)
	defer sync.mutex_unlock(&pool.mu)
	slot, ok := slot_of(pool, ctx)
	return ok && slot.cancel_requested
}

// next_result_locked assumes pool.mu is held. Drain order: result-ring
// head, then oldest dirty progress, then oldest ready terminal. When
// nothing is available it disarms wake_armed in the same hold — the
// final empty-check and disarm are atomic with respect to publication.
@(private)
next_result_locked :: proc(pool: ^Pool) -> (Result, bool) {
	if pool.borrowed_valid {
		return {}, false
	}
	if pool.result_count > 0 {
		e := pool.results[pool.result_head]
		slot := &pool.slots[e.job]
		rec := Result{
			kind = .Result,
			job = {index = e.job, generation = slot.generation},
			seq = e.seq,
			bytes = pool.arena[e.off:][:e.len],
		}
		pool.borrowed_valid = true
		pool.borrowed = rec
		return rec, true
	}
	best := -1
	for idx in 0 ..< len(pool.slots) {
		s := &pool.slots[idx]
		if s.progress_dirty &&
			(best < 0 || s.progress_seq < pool.slots[best].progress_seq) {
			best = idx
		}
	}
	if best >= 0 {
		s := &pool.slots[best]
		s.progress_dirty = false
		rec := Result{
			kind = .Progress,
			job = {index = u32(best), generation = s.generation},
			seq = s.progress_seq,
			permille = s.permille,
		}
		pool.borrowed_valid = true
		pool.borrowed = rec
		return rec, true
	}
	best = -1
	for idx in 0 ..< len(pool.slots) {
		s := &pool.slots[idx]
		if s.state == .Terminal_Ready &&
			(best < 0 || s.terminal_seq < pool.slots[best].terminal_seq) {
			best = idx
		}
	}
	if best >= 0 {
		s := &pool.slots[best]
		rec := Result{
			kind = s.terminal_kind,
			job = {index = u32(best), generation = s.generation},
			seq = s.terminal_seq,
			cancelled = s.terminal_cancelled,
		}
		pool.borrowed_valid = true
		pool.borrowed = rec
		return rec, true
	}
	pool.wake_armed = false
	return {}, false
}

// next_result returns the next record, borrowing its bytes (for
// .Result) until release_result. Consumer thread only. Returns false
// when drained (this also disarms the wake, section 3.4) or while a
// previous record is still borrowed.
next_result :: proc(pool: ^Pool) -> (Result, bool) {
	if !pool_live(pool) {
		return {}, false
	}
	sync.mutex_lock(&pool.mu)
	defer sync.mutex_unlock(&pool.mu)
	if pool.in_pump || in_job_thread {
		// Re-entrant call from a job proc or a wake callback: refuse
		// (signal-only wake contract), never deadlock or corrupt drain.
		return {}, false
	}
	return next_result_locked(pool)
}

// release_result frees the borrowed record: a .Result ring slot becomes
// reusable, a terminal frees its job slot (generation bumped; a slot at
// u32 max generation retires instead of wrapping). A mismatched or
// double release is a no-op. Never wakes: the releasing consumer calls
// next_result next.
release_result :: proc(pool: ^Pool, rec: Result) {
	if !pool_live(pool) {
		return
	}
	sync.mutex_lock(&pool.mu)
	defer sync.mutex_unlock(&pool.mu)
	if pool.in_pump || in_job_thread {
		return
	}
	if !pool.borrowed_valid {
		return
	}
	b := pool.borrowed
	if b.kind != rec.kind || b.job != rec.job || b.seq != rec.seq {
		return
	}
	pool.borrowed_valid = false
	pool.borrowed = {}
	switch rec.kind {
	case .Result:
		if pool.result_count > 0 {
			pool.results[pool.result_head] = {}
			pool.result_head = (pool.result_head + 1) % len(pool.results)
			pool.result_count -= 1
		}
	case .Progress:
		// Cleared at delivery; nothing held.
	case .Finished, .Cancelled:
		if job_index_valid(pool, rec.job.index) {
			slot := &pool.slots[rec.job.index]
			if slot.generation == rec.job.generation && slot.state == .Terminal_Ready {
				slot.job_proc = nil
				slot.user_data = nil
				slot.cancel_requested = false
				slot.progress_dirty = false
				slot.permille = 0
				if slot.generation == max(u32) {
					slot.state = .Retired
				} else {
					slot.generation += 1
					slot.state = .Free
				}
			}
		}
	}
}