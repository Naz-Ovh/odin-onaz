package job_pool

// Bounded queues, publication, drain and cancellation for stage 1.
// One mutex guards everything on the pool (submit ring, result ring,
// progress slots, job slots/terminals, wake_armed, closing/destroying);
// see docs/code/onaz-task.md section 3.4 for the no-lost-wake protocol.
// No proc here allocates.

import "core:mem"
import sync "core:sync"
import "core:time"

// enqueue_locked assumes pool.mu is held. Claims a free slot and
// appends the submit-ring entry at its priority, stamped with the
// current dequeue clock for aging. .Queue_Full when the ring is
// full or no slot is free (undrained terminals hold their slots).
@(private)
enqueue_locked :: proc(pool: ^Pool, job: Job_Proc, user_data: rawptr, priority: Priority) -> (Job_Id, Error) {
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
	slot.failed = false
	tail := (pool.submit_head + pool.submit_count) % len(pool.submit_ring)
	pool.submit_ring[tail] = Submit_Entry{
		job = u32(free_idx),
		enqueued_at = pool.dequeue_seq,
		priority = priority,
	}
	pool.submit_count += 1
	return {index = u32(free_idx), generation = slot.generation}, .None
}

// submit enqueues job with the default options (Normal priority,
// fail fast). It never blocks: a full submit ring or no free job
// slot yields .Queue_Full, a shut pool yields .Shutting_Down.
// user_data is borrowed (see README lifetime rules). Callable from
// the consumer thread and from inside a job proc (the job is
// deferred to a later pump; see pump).
@(require_results)
submit :: proc(pool: ^Pool, job: Job_Proc, user_data: rawptr) -> (id: Job_Id, err: Error) {
	return submit_with(pool, job, user_data, Submit_Options{})
}

// submit_with enqueues job under options. Fail_Fast (the default) is
// exactly submit: one attempt under the mutex, .Queue_Full when
// full, never a wait. Block waits on pool.space_cond (releasing
// pool.mu while waiting, so workers, pump and the consumer can make
// progress) until a ring/slot space opens, then retries; the wait
// ends with .Shutting_Down on shutdown/destroy and with .Queue_Full
// when options.timeout (> 0) expires. timeout == 0 with Block waits
// indefinitely. Blocking is opt-in per call, never the default, so
// a UI thread using submit/submit_with defaults can never block
// here; a caller that chooses Block owns the deadline. Note an
// inline (workers == 0) pool has nobody to free space while its
// sole consumer thread sits in this wait, so Block there simply
// expires by timeout (or, with timeout == 0, waits for shutdown
// from another thread) — Block is meant for threaded pools and for
// non-consumer producer threads. Never choose Block from inside a
// job proc without a timeout: if every worker blocks here, only
// the deadline (or shutdown) frees them. Destroying a pool while
// Block submitters are still waiting is a caller error, like any
// use of the pool concurrent with destroy: join the submitters
// (shutdown wakes them with .Shutting_Down) before destroying.
@(require_results)
submit_with :: proc(pool: ^Pool, job: Job_Proc, user_data: rawptr, options: Submit_Options = Submit_Options{}) -> (id: Job_Id, err: Error) {
	if !pool_live(pool) || job == nil {
		return {}, .Invalid_Config
	}
	if options.policy != .Block {
		sync.mutex_lock(&pool.mu)
		defer sync.mutex_unlock(&pool.mu)
		if pool.destroying || pool.closing || pool.state != .Live {
			return {}, .Shutting_Down
		}
		id2, err2 := enqueue_locked(pool, job, user_data, options.priority)
		if err2 == .None {
			// Signal under mu: a worker re-checks submit_count under
			// mu before waiting, so this wake-up cannot be lost.
			sync.cond_signal(&pool.submit_cond)
		}
		return id2, err2
	}
	start := time.now()
	sync.mutex_lock(&pool.mu)
	for {
		if pool.destroying || pool.closing || pool.state != .Live {
			sync.mutex_unlock(&pool.mu)
			return {}, .Shutting_Down
		}
		id2, err2 := enqueue_locked(pool, job, user_data, options.priority)
		if err2 == .None {
			sync.cond_signal(&pool.submit_cond)
			sync.mutex_unlock(&pool.mu)
			return id2, .None
		}
		if err2 != .Queue_Full {
			sync.mutex_unlock(&pool.mu)
			return {}, err2
		}
		if options.timeout <= 0 {
			sync.cond_wait(&pool.space_cond, &pool.mu)
		} else {
			remaining := options.timeout - time.since(start)
			if remaining <= 0 {
				sync.mutex_unlock(&pool.mu)
				return {}, .Queue_Full
			}
			// Spurious or early wake-ups are fine: the loop
			// re-checks space, shutdown and the deadline.
			_ = sync.cond_wait_with_timeout(&pool.space_cond, &pool.mu, remaining)
		}
	}
}

// priority_rank maps a Priority to its scheduling rank
// (Low 0, Normal 1, High 2). Out-of-range values read as Normal.
@(private)
priority_rank :: proc(p: Priority) -> u64 {
	switch p {
	case .Low:
		return 0
	case .Normal:
		return 1
	case .High:
		return 2
	}
	return 1
}

// effective_rank is the rank pop_submit_locked schedules entry at:
// its base rank plus one level per PRIORITY_AGING_DEQUEUES dequeues
// since it was stamped, capped at High. Pure integer arithmetic on
// the dequeue clock, so selection is deterministic (no wall clock).
@(private)
effective_rank :: proc(pool: ^Pool, entry: Submit_Entry) -> u64 {
	age := u64(0)
	if pool.dequeue_seq > entry.enqueued_at {
		age = pool.dequeue_seq - entry.enqueued_at
	}
	rank := priority_rank(entry.priority) + age / u64(PRIORITY_AGING_DEQUEUES)
	if rank > 2 {
		rank = 2
	}
	return rank
}

// pop_submit_locked assumes pool.mu is held. Selects the next entry
// by effective priority (base priority aged by the dequeue clock,
// see effective_rank), FIFO within one effective priority, and
// removes it from the ring by shifting later logical entries one
// slot towards the head — the ring stays a compact logical queue,
// pop is O(submit_capacity). The popped entry may be a cancellation
// tombstone. Every pop advances the dequeue clock (the aging input)
// and broadcasts space_cond: a ring slot just freed for a blocked
// submitter. Never held across a job proc (callers unlock first).
@(private)
pop_submit_locked :: proc(pool: ^Pool) -> (entry: Submit_Entry, ok: bool) {
	return pop_submit_locked_upto(pool, max(u64))
}

// pop_submit_locked_upto is pop_submit_locked restricted to entries
// stamped at or before stamp_limit. pump uses it with the dequeue
// clock captured at pump entry, so jobs submitted during the pump
// (stamped later) wait for the next pump even at High priority —
// the snapshot guarantee FIFO used to give structurally. Returns
// false when no eligible entry is queued (ring empty, or holding
// only post-snapshot entries).
@(private)
pop_submit_locked_upto :: proc(pool: ^Pool, stamp_limit: u64) -> (entry: Submit_Entry, ok: bool) {
	if pool.submit_count == 0 {
		return {}, false
	}
	capacity := len(pool.submit_ring)
	best := -1
	best_rank := u64(0)
	best_stamp := u64(0)
	for i in 0 ..< pool.submit_count {
		e := pool.submit_ring[(pool.submit_head + i) % capacity]
		if e.enqueued_at > stamp_limit {
			continue
		}
		rank := effective_rank(pool, e)
		// Strict improvement only: on an equal rank and stamp the
		// earlier logical entry (submitted first) wins, which is
		// exactly FIFO within a priority.
		if best < 0 || rank > best_rank ||
			(rank == best_rank && e.enqueued_at < best_stamp) {
			best = i
			best_rank = rank
			best_stamp = e.enqueued_at
		}
	}
	if best < 0 {
		return {}, false
	}
	entry = pool.submit_ring[(pool.submit_head + best) % capacity]
	for i in best ..< pool.submit_count - 1 {
		src := (pool.submit_head + i + 1) % capacity
		dst := (pool.submit_head + i) % capacity
		pool.submit_ring[dst] = pool.submit_ring[src]
	}
	last := (pool.submit_head + pool.submit_count - 1) % capacity
	pool.submit_ring[last] = {}
	pool.submit_count -= 1
	pool.dequeue_seq += 1
	sync.cond_broadcast(&pool.space_cond)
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
		if slot.failed {
			slot.terminal_kind = .Failed
		} else {
			slot.terminal_kind = .Finished
		}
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
	if !ok || slot.cancel_requested || slot.failed {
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
	if !ok || slot.cancel_requested || slot.failed {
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
	case .Finished, .Cancelled, .Failed:
		if job_index_valid(pool, rec.job.index) {
			slot := &pool.slots[rec.job.index]
			if slot.generation == rec.job.generation && slot.state == .Terminal_Ready {
				slot.job_proc = nil
				slot.user_data = nil
				slot.cancel_requested = false
				slot.progress_dirty = false
				slot.failed = false
				slot.permille = 0
				// A job slot just freed: wake Block-policy
				// submitters waiting for exactly this.
				sync.cond_broadcast(&pool.space_cond)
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