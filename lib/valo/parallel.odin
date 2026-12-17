#+build !js
#+build !freestanding
// Reusable OS-thread worker pool for valo batch validation and parsing.
package valo

import "base:builtin"
import "base:runtime"
import "core:os"
import "core:sync"
import "core:thread"

// Default thresholds for automatic single-core vs parallel dispatch, calibrated
// from tools/bench_valo release sweep (-o:speed -lto:thin).
DEFAULT_PARALLEL_MIN_ITEMS :: 128
DEFAULT_PARALLEL_MIN_BYTES :: 4096
DEFAULT_MIN_SHARD_ITEMS :: 32

@(private)
MAX_POOL_WORKERS :: 64

// Pool_Config sizes a batch pool. Zero fields use defaults:
// workers = processor cores clamped to 1..64, min_items = 128,
// min_bytes = 4096 and min_shard_items = 32 (at least 1).
Pool_Config :: struct {
	workers:         int,
	min_items:       int,
	min_bytes:       int,
	min_shard_items: int,
}

// Batch_Issue pairs one failure with the input item index that produced it.
Batch_Issue :: struct {
	item_index: int,
	issue:      Issue,
}

// Batch_Report holds batch results and allocator-owned issues/strings.
Batch_Report :: struct {
	ok:            bool,
	total_items:   int,
	failed_items:  int,
	used_parallel: bool,
	shards:        int,
	issues:        []Batch_Issue,
	owned_issues:  [dynamic]Batch_Issue,
	owned_strings: [dynamic]string,
	allocator:     runtime.Allocator,
}

// batch_report_destroy frees every allocator-owned string and issue buffer.
batch_report_destroy :: proc(r: ^Batch_Report) {
	if r == nil {
		return
	}
	for s in r.owned_strings {
		delete(s, r.allocator)
	}
	delete(r.owned_strings)
	delete(r.owned_issues)
	r^ = {}
}

@(private)
Shard_Run_Proc :: #type proc(
	ctx: rawptr,
	state: ^Batch_Shard_State,
	cancel: ^bool,
	start, end: int,
)

// Batch_Shard_State is cache-line separated so concurrent shard writes do
// not share a cache line. Each shard owns its issues, strings and counter.
@(private)
Batch_Shard_State :: struct #align(64) {
	issues:       [dynamic]Batch_Issue,
	strings:      [dynamic]string,
	failed_items: int,
}

@(private)
Batch_Job :: struct {
	run_shard:        Shard_Run_Proc,
	ctx:              rawptr,
	work_count:       int,
	shard_count:      int,
	expected_workers: int,
	// cancel is touched only through sync.atomic_load_explicit and
	// sync.atomic_store_explicit with .Relaxed. Relaxed is correct because
	// the flag is a best-effort early-stop hint; no payload memory is
	// published through it, and shard results are ordered later by the
	// job.done_mutex acquire/release pair and the caller's final merge.
	cancel:           bool,
	done_mutex:       sync.Mutex,
	done_cond:        sync.Cond,
	done_workers:     int,
	states:           [MAX_POOL_WORKERS]Batch_Shard_State,
}

@(private)
Worker_Arg :: struct {
	pool:        ^Pool,
	shard_index: int,
}

// Pool is a reusable OS-thread worker pool. The calling thread executes
// shard 0 while worker_count - 1 background threads execute the remaining
// shards; idle workers sleep on state_cond with 0% CPU. A Pool must stay at
// one fixed address from pool_init until pool_destroy because worker threads
// point into its worker_args and mutexes; never copy or move it by value
// after pool_init. Concurrent batch calls on one Pool serialize through
// dispatch_mutex while below-threshold calls bypass it entirely.
Pool :: struct {
	worker_count:    int,
	min_items:       int,
	min_bytes:       int,
	min_shard_items: int,
	allocator:       runtime.Allocator,
	threads:         []^thread.Thread,
	dispatch_mutex:  sync.Mutex,
	state_mutex:     sync.Mutex,
	state_cond:      sync.Cond,
	active_job:      ^Batch_Job,
	job_generation:  u64,
	shutdown:        bool,
	worker_args:     [MAX_POOL_WORKERS]Worker_Arg,
}

// pool_init configures a pool and starts worker_count - 1 background threads.
// The caller must keep p at a stable address until pool_destroy.
@(require_results)
pool_init :: proc(p: ^Pool, cfg: Pool_Config = {}, allocator := context.allocator) -> bool {
	if p == nil {
		return false
	}
	workers := cfg.workers
	if workers <= 0 {
		workers = os.get_processor_core_count()
	}
	workers = builtin.clamp(workers, 1, MAX_POOL_WORKERS)
	min_items := cfg.min_items if cfg.min_items > 0 else DEFAULT_PARALLEL_MIN_ITEMS
	min_bytes := cfg.min_bytes if cfg.min_bytes > 0 else DEFAULT_PARALLEL_MIN_BYTES
	min_shard := cfg.min_shard_items if cfg.min_shard_items > 0 else DEFAULT_MIN_SHARD_ITEMS
	min_shard = builtin.max(min_shard, 1)
	p^ = Pool{
		worker_count    = workers,
		min_items       = min_items,
		min_bytes       = min_bytes,
		min_shard_items = min_shard,
		allocator       = allocator,
	}
	if workers <= 1 {
		return true
	}
	thread_count := workers - 1
	threads, aerr := make([]^thread.Thread, thread_count, allocator)
	if aerr != nil {
		p^ = {}
		return false
	}
	p.threads = threads
	for i in 0 ..< thread_count {
		p.worker_args[i] = Worker_Arg{pool = p, shard_index = i + 1}
		th := thread.create_and_start_with_data(rawptr(&p.worker_args[i]), pool_worker_main)
		if th == nil {
			pool_rollback_init(p)
			return false
		}
		p.threads[i] = th
	}
	return true
}

// pool_destroy stops and joins every worker thread and frees internal storage.
// It is safe on a zero-initialized Pool and on a pool with no worker threads.
pool_destroy :: proc(p: ^Pool) {
	if p == nil {
		return
	}
	sync.mutex_lock(&p.dispatch_mutex)
	alloc := p.allocator
	sync.mutex_lock(&p.state_mutex)
	p.shutdown = true
	sync.cond_broadcast(&p.state_cond)
	sync.mutex_unlock(&p.state_mutex)
	pool_join_workers(p)
	sync.mutex_unlock(&p.dispatch_mutex)
	delete(p.threads, alloc)
	p^ = {}
}

@(private)
pool_join_workers :: proc(p: ^Pool) {
	for th in p.threads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
}

@(private)
pool_rollback_init :: proc(p: ^Pool) {
	alloc := p.allocator
	sync.mutex_lock(&p.state_mutex)
	p.shutdown = true
	sync.cond_broadcast(&p.state_cond)
	sync.mutex_unlock(&p.state_mutex)
	pool_join_workers(p)
	delete(p.threads, alloc)
	p^ = {}
}

// pool_worker_main sleeps until a new job generation is published, runs its
// assigned shard, then reports completion before sleeping again.
@(private)
pool_worker_main :: proc(data: rawptr) {
	arg := cast(^Worker_Arg)data
	p := arg.pool
	shard_index := arg.shard_index
	last_gen: u64 = 0
	sync.mutex_lock(&p.state_mutex)
	for {
		for !p.shutdown && (p.job_generation == last_gen || p.active_job == nil) {
			sync.cond_wait(&p.state_cond, &p.state_mutex)
		}
		if p.shutdown {
			sync.mutex_unlock(&p.state_mutex)
			return
		}
		job := p.active_job
		last_gen = p.job_generation
		sync.mutex_unlock(&p.state_mutex)
		if job != nil {
			if shard_index < job.shard_count {
				start, end := batch_shard_range(job.work_count, job.shard_count, shard_index)
				job.run_shard(job.ctx, &job.states[shard_index], &job.cancel, start, end)
			}
			sync.mutex_lock(&job.done_mutex)
			job.done_workers += 1
			if job.done_workers == job.expected_workers {
				sync.cond_signal(&job.done_cond)
			}
			sync.mutex_unlock(&job.done_mutex)
		}
		sync.mutex_lock(&p.state_mutex)
	}
}

// batch_shard_range splits total items across shards with sizes differing by
// at most one. The caller keeps shard in [0, shards).
@(private, require_results)
batch_shard_range :: proc(total, shards, shard: int) -> (start, end: int) {
	if shards <= 0 || shard < 0 || shard >= shards {
		return 0, 0
	}
	base := total / shards
	extra := total % shards
	if shard < extra {
		start = shard * (base + 1)
		end = start + base + 1
	} else {
		start = extra * (base + 1) + (shard - extra) * base
		end = start + base
	}
	return
}

// batch_shard_count computes clamp(count / min_shard_items, 1, worker_count).
@(private, require_results)
batch_shard_count :: proc(count, min_shard_items, worker_count: int) -> int {
	if count <= 0 || worker_count <= 1 {
		return 1
	}
	stride := builtin.max(min_shard_items, 1)
	shards := count / stride
	if shards < 1 {
		shards = 1
	}
	if shards > worker_count {
		shards = worker_count
	}
	if shards > count {
		shards = count
	}
	return shards
}

// pool_dispatch_job publishes job to idle workers, runs shard 0 on the
// caller, and waits on job.done_cond until every worker has reported done.
@(private)
pool_dispatch_job :: proc(pool: ^Pool, job: ^Batch_Job, allocator: runtime.Allocator) {
	for s in 0 ..< job.shard_count {
		job.states[s].issues.allocator = allocator
		job.states[s].strings.allocator = allocator
	}
	sync.mutex_lock(&pool.dispatch_mutex)
	defer sync.mutex_unlock(&pool.dispatch_mutex)
	sync.mutex_lock(&pool.state_mutex)
	pool.job_generation += 1
	pool.active_job = job
	sync.cond_broadcast(&pool.state_cond)
	sync.mutex_unlock(&pool.state_mutex)

	start, end := batch_shard_range(job.work_count, job.shard_count, 0)
	job.run_shard(job.ctx, &job.states[0], &job.cancel, start, end)

	sync.mutex_lock(&job.done_mutex)
	for job.done_workers < job.expected_workers {
		sync.cond_wait(&job.done_cond, &job.done_mutex)
	}
	sync.mutex_unlock(&job.done_mutex)

	sync.mutex_lock(&pool.state_mutex)
	pool.active_job = nil
	sync.mutex_unlock(&pool.state_mutex)
}
