package job_pool

// parallel_for (K2): split count indices into balanced chunks, run
// them as ordinary pool jobs, and wait for completion on a
// mutex+cond latch (no busy-waiting, no atomics — the latch mutex
// release/acquire pairs are the happens-before edges between a
// chunk finishing its work and the waiter observing it). The pool
// lock is never held while a chunk runs. Work runs with no pool
// lock held and no Job_Ctx: the chunk proc receives only its index
// range and the caller's data, so it cannot publish results — it
// writes through data (its job is to compute, the caller observes
// data after parallel_for returns).

import sync "core:sync"

// Parallel_For_Proc processes indices [start, end) exactly once per
// call. parallel_for may call it concurrently on several workers
// with disjoint ranges: implementations must keep per-range state
// disjoint (shared state needs the caller's own synchronisation).
Parallel_For_Proc :: proc(start: int, end: int, data: rawptr)

// PARALLEL_FOR_MAX_CHUNKS caps the chunk table kept on the stack
// inside parallel_for; larger worker counts share chunks.
PARALLEL_FOR_MAX_CHUNKS :: 64

@(private)
Parallel_State :: struct {
	mu:   sync.Mutex,
	cond: sync.Cond,
	done: int, // chunks finished; guarded by mu
}

@(private)
Parallel_Chunk :: struct {
	start: int,
	end:   int,
	work:  Parallel_For_Proc,
	data:  rawptr,
	state: ^Parallel_State,
}

@(private)
parallel_chunk_job :: proc(ctx: ^Job_Ctx) {
	chunk := cast(^Parallel_Chunk)ctx.user_data
	chunk.work(chunk.start, chunk.end, chunk.data)
	// The chunk table lives on parallel_for's stack. Null the
	// slot's borrowed user_data before signalling completion, so
	// after parallel_for returns no job slot retains a pointer to
	// that stack frame (the terminal record carries no user_data;
	// release_result clears the field again, harmlessly).
	sync.mutex_lock(&ctx.pool.mu)
	if slot, ok := slot_of(ctx.pool, ctx); ok {
		slot.user_data = nil
	}
	sync.mutex_unlock(&ctx.pool.mu)
	sync.mutex_lock(&chunk.state.mu)
	chunk.state.done += 1
	sync.cond_broadcast(&chunk.state.cond)
	sync.mutex_unlock(&chunk.state.mu)
}

// parallel_for covers every index in [0, count) exactly once across
// balanced chunks (sizes differ by at most one) and returns only
// after every submitted chunk's work proc has returned. Chunk
// count is the pool's worker count (1 for an inline pool), clamped
// to [1, PARALLEL_FOR_MAX_CHUNKS] and to count.
//
// Threaded pools: chunks run on the workers; the caller blocks on
// the latch cond (0% CPU while waiting), never busy-waits. Inline
// pools: chunks are submitted then run on the caller's thread via
// pump (the pool's existing snapshot includes them).
//
// Each chunk is an ordinary Normal-priority job, so its terminal
// record (.Finished) joins the result queue like any job's: the
// consumer must still drain and release those terminals (the
// parallel_for docs in README) or slots stay occupied and later
// submits eventually see .Queue_Full.
//
// If a chunk submit fails (queue full / shutting down), already
// submitted chunks run to completion, the latch wait still happens,
// and the submit error is returned with the remaining indices
// uncovered — check the result before trusting data. Calling
// parallel_for from inside a job proc is refused (.Invalid_Config):
// with few workers it could wait on chunks that can never start.
// shutdown(pool) is safe while parallel_for waits (queued chunks
// drain); destroying the pool concurrently is a caller error,
// like destroy concurrent with any submit.
// count == 0 succeeds without calling work. Allocates nothing.
@(require_results)
parallel_for :: proc(pool: ^Pool, count: int, work: Parallel_For_Proc, data: rawptr) -> Error {
	if !pool_live(pool) || count < 0 || in_job_thread {
		return .Invalid_Config
	}
	if count == 0 {
		return .None
	}
	if work == nil {
		return .Invalid_Config
	}
	chunks_wanted := pool.worker_count
	if chunks_wanted < 1 {
		chunks_wanted = 1
	}
	if chunks_wanted > PARALLEL_FOR_MAX_CHUNKS {
		chunks_wanted = PARALLEL_FOR_MAX_CHUNKS
	}
	if chunks_wanted > count {
		chunks_wanted = count
	}
	base := count / chunks_wanted
	extra := count % chunks_wanted

	state: Parallel_State
	chunks: [PARALLEL_FOR_MAX_CHUNKS]Parallel_Chunk
	submitted := 0
	submit_err := Error.None
	next := 0
	for i in 0 ..< chunks_wanted {
		size := base
		if i < extra {
			size += 1
		}
		chunks[i] = Parallel_Chunk{
			start = next,
			end = next + size,
			work = work,
			data = data,
			state = &state,
		}
		// Explicit rawptr cast: chunks/state are stack frames whose
		// lifetime parallel_for extends until the latch completes
		// (and, per parallel_chunk_job, no slot keeps the pointer
		// past that point).
		_, serr := submit(pool, parallel_chunk_job, cast(rawptr)&chunks[i])
		if serr != .None {
			submit_err = serr
			break
		}
		submitted += 1
		next += size
	}
	if pool.worker_count > 0 {
		sync.mutex_lock(&state.mu)
		for state.done < submitted {
			sync.cond_wait(&state.cond, &state.mu)
		}
		sync.mutex_unlock(&state.mu)
	} else {
		// Inline: pump's snapshot is taken after our submits, so it
		// covers every chunk. Loop only as a guard; pump returns 0
		// when nothing runnable remains.
		for {
			sync.mutex_lock(&state.mu)
			finished := state.done >= submitted
			sync.mutex_unlock(&state.mu)
			if finished {
				break
			}
			if pump(pool) == 0 {
				break
			}
		}
	}
	return submit_err
}
