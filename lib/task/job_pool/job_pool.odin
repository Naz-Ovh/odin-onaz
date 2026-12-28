package job_pool

// onaz:task: a bounded task pool with two executors behind one
// contract. workers == 0 runs jobs inline on the consumer thread via
// pump; workers > 0 runs them on that many core:thread workers;
// workers == -1 defaults to max(1, processor cores - 1). See
// docs/code/onaz-task.md in FDM and README.md here. No proc in this
// package allocates after init. Memory ordering is mutex-based: every
// shared pool field lives under pool.mu, so lock release/acquire
// pairs are the happens-before edges (executor_thread.odin).

import "base:runtime"
import sync "core:sync"
import "core:thread"
import "core:time"

// Error is the complete failure vocabulary of this package.
Error :: enum {
	None,
	Invalid_Config,
	Bad_Size,
	Queue_Full,
	Shutting_Down,
	Unsupported,
}

// Config sizes and wires one pool. workers: 0 = inline/pump executor,
// > 0 = that many worker threads, -1 = default workers (processor
// cores - 1, minimum 1). wake may be nil (consumer drains by calling
// next_result directly); wake_ctx is passed to wake unchanged and may
// itself be nil. init_context, when set, becomes every worker
// thread's context; nil leaves core:thread's default context. With
// workers > 0 the allocator in context at pool_make/pool_init_into
// must be thread-safe (it allocates the core:thread.Thread handles).
Config :: struct {
	workers:          int,
	submit_capacity:  int,
	result_capacity:  int,
	max_result_bytes: int,
	wake:             proc "contextless" (ctx: rawptr), // signal-only, see fire_wake
	wake_ctx:         rawptr,
	init_context:     Maybe(runtime.Context),
}

// Priority is a queued job's class (K2); zero is Normal, so plain
// submit is unchanged. FIFO within one effective priority; a
// waiting job gains one level per PRIORITY_AGING_DEQUEUES dequeues.
Priority :: enum {
	Low    = -1,
	Normal = 0,
	High   = 1,
}

// Anti-starvation step (see Priority above), maximum High.
PRIORITY_AGING_DEQUEUES :: 4

// Submit_Policy: what submit_with does when full. Zero Fail_Fast
// never blocks; Block waits (cond var) for space/shutdown/timeout.
Submit_Policy :: enum {
	Fail_Fast,
	Block,
}

// Submit_Options tunes one submit. The zero value is exactly the
// historical submit: Normal priority, fail fast, no wait.
Submit_Options :: struct {
	priority: Priority,    // scheduling class; zero = Normal
	policy:   Submit_Policy, // zero = Fail_Fast
	timeout:  time.Duration, // Block only; 0 = wait until space or shutdown
}

Job_Id :: struct {
	index:      u32,
	generation: u32,
}

Job_Proc :: proc(ctx: ^Job_Ctx)

Job_Ctx :: struct {
	pool:      ^Pool,
	job:       Job_Id,
	user_data: rawptr,
}

Result_Kind :: enum {
	Result,
	Progress,
	Finished,
	Cancelled,
	// Failed: job reported failure (fail_job / assertion handler);
	// like Finished/Cancelled, no payload, frees the slot on release.
	Failed,
}

Result :: struct {
	kind:      Result_Kind,
	job:       Job_Id,
	seq:       u64,
	permille:  u32,
	cancelled: bool,
	bytes:     []u8,
}

Pool_State :: enum {
	Empty,
	Live,
	Destroyed,
}

Job_State :: enum {
	Free,
	Queued,
	Running,
	Terminal_Ready,
	Retired,
}

Submit_Entry :: struct {
	job:         u32,
	enqueued_at: u64, // pool.dequeue_seq at submit time (aging stamp)
	priority:    Priority,
	tombstone:   bool,
	_pad:        [6]byte,
}

Job_Slot :: struct {
	job_proc:          Job_Proc,
	user_data:         rawptr,
	progress_seq:      u64,
	terminal_seq:      u64,
	generation:        u32,
	permille:          u32,
	terminal_kind:     Result_Kind,
	state:             Job_State,
	cancel_requested:  bool,
	progress_dirty:    bool,
	terminal_cancelled: bool,
	failed:            bool, // fail_job / assertion handler marked this job
}

Result_Entry :: struct {
	seq: u64,
	job: u32,
	off: u32,
	len: u32,
}

Pool :: struct {
	config:        Config,
	allocator:     runtime.Allocator,
	owned_storage: []u8,
	owned_base:    []u8,
	slots:         []Job_Slot,
	submit_ring:   []Submit_Entry,
	results:       []Result_Entry,
	arena:         []u8,
	worker_count:   int,
	threads:       []^thread.Thread,
	mu:            sync.Mutex,
	submit_cond:   sync.Cond,
	// space_cond wakes Block-policy submitters when a ring slot is
	// popped or a job slot is freed, and on shutdown/destroy. Waited
	// on only with pool.mu held (cond_wait releases it), signalled
	// only with pool.mu held, so no wake-up can be lost.
	space_cond:    sync.Cond,
	state:         Pool_State,
	closing:       bool,
	destroying:    bool,
	wake_armed:    bool,
	in_pump:       bool,
	submit_head:   int,
	submit_count:  int,
	result_head:   int,
	result_count:  int,
	borrowed_valid: bool,
	borrowed:      Result,
	next_seq:      u64,
	dequeue_seq:   u64, // submit-ring pops so far; the aging clock
	owned:         bool,
}

// in_job_thread is true only on a thread currently inside a job proc
// (a worker thread, or the consumer thread inside pump). It replaces
// the stage-1 pool-global flag: with N workers, one running job must
// not make next_result/release_result refuse on the consumer thread.
// Thread-local storage needs no lock. The drain procs refuse while it
// is set, and destroy asserts on it.
@(thread_local)
in_job_thread: bool

// current_job is the job running on this thread (valid only while
// in_job_thread). The executors set it around every job proc call so
// job_assertion_failure_proc (failure.odin) can mark the asserting
// job Failed. Thread-local storage needs no lock, and the value is
// written only by the thread that later reads it in the handler.
@(thread_local)
current_job: Job_Ctx

@(thread_local)
current_job_valid: bool

@(private)
Layout :: struct {
	total:        int,
	header_span:  int,
	submit_off:   int,
	slots_off:    int,
	results_off:  int,
	arena_off:    int,
	workers_off:   int,
	arena_bytes:  int,
	resolved_workers: int,
	slot_count:       int,
	max_align:    int,
}

@(private)
resolved_workers :: proc(config: Config) -> int {
	switch config.workers {
	case 0:
		return 0
	case -1:
		return default_worker_count()
	case:
		return config.workers
	}
}

@(private)
config_validate :: proc(config: Config) -> Error {
	if config.workers < -1 || config.submit_capacity < 1 ||
		config.result_capacity < 1 || config.max_result_bytes < 0 {
		return .Invalid_Config
	}
	if resolved_workers(config) > 0 && !thread.IS_SUPPORTED {
		return .Unsupported
	}
	return .None
}

@(private)
checked_mul :: proc(a, b: int) -> (int, bool) {
	if a < 0 || b < 0 {
		return 0, false
	}
	if a > 0 && i64(b) > i64(max(int)) / i64(a) {
		return 0, false
	}
	return int(i64(a) * i64(b)), true
}

@(private)
align_up_checked :: proc(v, a: int) -> (int, bool) {
	if v < 0 || a < 1 {
		return 0, false
	}
	ai := i64(a)
	// Pre-check the addition: v near max(int) must fail, never wrap i64.
	if i64(v) > i64(max(int))-(ai-1) {
		return 0, false
	}
	up := (i64(v) + ai - 1) / ai * ai
	if up > i64(max(int)) {
		return 0, false
	}
	return int(up), true
}

@(private)
layout_for :: proc(config: Config) -> (Layout, Error) {
	if err := config_validate(config); err != .None {
		return {}, err
	}
	l: Layout
	l.max_align = max(align_of(Pool), align_of(Submit_Entry), align_of(Job_Slot), align_of(Result_Entry), align_of(^thread.Thread))
	header, ok1 := align_up_checked(size_of(Pool), align_of(Pool))
	resolved := resolved_workers(config)
	if resolved > max(int) - config.submit_capacity {
		return {}, .Bad_Size
	}
	slot_count := config.submit_capacity + resolved
	submit_bytes, ok2 := checked_mul(config.submit_capacity, size_of(Submit_Entry))
	slots_bytes, ok3 := checked_mul(slot_count, size_of(Job_Slot))
	results_bytes, ok4 := checked_mul(config.result_capacity, size_of(Result_Entry))
	arena_bytes, ok5 := checked_mul(config.result_capacity, config.max_result_bytes)
	threads_bytes, ok6 := checked_mul(resolved, size_of(^thread.Thread))
	if !(ok1 && ok2 && ok3 && ok4 && ok5 && ok6) {
		return {}, .Bad_Size
	}
	l.header_span = header
	off := header
	steps := [5]struct {
		size, align: int,
		dst:         ^int,
	}{
		{submit_bytes, align_of(Submit_Entry), &l.submit_off},
		{slots_bytes, align_of(Job_Slot), &l.slots_off},
		{results_bytes, align_of(Result_Entry), &l.results_off},
		{arena_bytes, align_of(u8), &l.arena_off},
		{threads_bytes, align_of(^thread.Thread), &l.workers_off},
	}
	for step in steps {
		aligned, aok := align_up_checked(off, step.align)
		if !aok {
			return {}, .Bad_Size
		}
		step.dst^ = aligned
		// Pre-add check: i64(aligned)+i64(step.size) can itself overflow.
		if i64(step.size) > i64(max(int))-i64(aligned) {
			return {}, .Bad_Size
		}
		off = aligned + step.size
	}
	total, tok := align_up_checked(off, align_of(Pool))
	if !tok {
		return {}, .Bad_Size
	}
	l.total = total
	l.arena_bytes = arena_bytes
	l.resolved_workers = resolved
	l.slot_count = slot_count
	return l, .None
}

// pool_storage_size returns the layout size before base alignment:
// header plus every carved section, alignment padding included.
@(require_results)
pool_storage_size :: proc(config: Config) -> (bytes: int, err: Error) {
	l, lerr := layout_for(config)
	return l.total, lerr
}

@(private)
pool_live :: proc(pool: ^Pool) -> bool {
	return pool != nil && pool.state == .Live
}

// pool_init_into initializes pool over caller storage. storage holds
// everything except the Pool header itself (pool points at storage the
// caller owns, typically a struct field) and must be at least
// pool_storage_size(config) - header bytes long and aligned to the
// widest section alignment (the layout's max_align: align_of(Pool) and
// the section element types, 8 on 64-bit / 4 on 32-bit hosts). Storage
// from an allocator (make([]u8, ...) or an arena) satisfies this;
// a subslice at an odd offset usually does not and is rejected with
// .Bad_Size at runtime in all build modes, before any typed cast.
// It allocates no pool storage and copies config by value. With
// workers > 0 it also starts the worker threads (the caller's context
// allocator must be thread-safe; see README) and returns .Bad_Size if
// a thread cannot be created, after joining any already started.
@(require_results)
pool_init_into :: proc(pool: ^Pool, storage: []u8, config: Config) -> Error {
	if pool == nil {
		return .Invalid_Config
	}
	l, lerr := layout_for(config)
	if lerr != .None {
		return lerr
	}
	need := l.total - l.header_span
	if len(storage) < need {
		return .Bad_Size
	}
	// Alignment is validated in every build mode, before any typed
	// cast over the storage: a misaligned []u8 is a caller error
	// reported as .Bad_Size, never undefined behaviour.
	if uintptr(raw_data(storage)) % uintptr(l.max_align) != 0 {
		return .Bad_Size
	}
	s_rel := l.submit_off - l.header_span
	sl_rel := l.slots_off - l.header_span
	r_rel := l.results_off - l.header_span
	a_rel := l.arena_off - l.header_span
	pool^ = Pool{
		config = config,
		allocator = context.allocator,
		slots = (cast([^]Job_Slot)raw_data(storage[sl_rel:]))[:l.slot_count],
		submit_ring = (cast([^]Submit_Entry)raw_data(storage[s_rel:]))[:config.submit_capacity],
		results = (cast([^]Result_Entry)raw_data(storage[r_rel:]))[:config.result_capacity],
		arena = storage[a_rel:][:l.arena_bytes],
		worker_count = l.resolved_workers,
		state = .Live,
	}
	if l.resolved_workers > 0 {
		w_rel := l.workers_off - l.header_span
		pool.threads = (cast([^]^thread.Thread)raw_data(storage[w_rel:]))[:l.resolved_workers]
	}
	for &slot in pool.slots {
		slot = Job_Slot{generation = 1}
	}
	if l.resolved_workers > 0 {
		if serr := start_workers(pool); serr != .None {
			pool^ = Pool{state = .Destroyed}
			return serr
		}
	}
	return .None
}

// pool_make allocates the layout plus one maximum alignment unit
// in a single allocation and initializes the pool in it.
@(require_results)
pool_make :: proc(config: Config, allocator := context.allocator) -> (pool: ^Pool, err: Error) {
	size, serr := pool_storage_size(config)
	if serr != .None {
		return nil, serr
	}
	l, _ := layout_for(config)
	if size > max(int) - l.max_align {
		return nil, .Bad_Size
	}
	// Request max_align extra bytes and align up inside them: a plain
	// make([]u8, ...) only guarantees byte alignment. The unaligned
	// base allocation is retained and freed as-is (matching free).
	base_alloc, merr := make([]u8, size + l.max_align, allocator)
	if merr != nil {
		return nil, .Bad_Size
	}
	base_addr := uintptr(raw_data(base_alloc))
	off := (uintptr(l.max_align) - base_addr % uintptr(l.max_align)) % uintptr(l.max_align)
	storage := base_alloc[int(off):][:size]
	p := cast(^Pool)raw_data(storage)
	prev_allocator := context.allocator
	context.allocator = allocator
	ierr := pool_init_into(p, storage[l.header_span:], config)
	context.allocator = prev_allocator
	if ierr != .None {
		delete(base_alloc, allocator)
		return nil, ierr
	}
	p.allocator = allocator
	p.owned_storage = storage
	p.owned_base = base_alloc
	p.owned = true
	return p, .None
}

// shutdown stops accepting new jobs (later submit returns
// .Shutting_Down). It joins nothing, frees nothing, and discards
// nothing: queued jobs still run (inline via pump; threaded workers
// drain the submit ring, then exit). Idempotent; safe in any state
// (a no-op on an empty/destroyed pool).
shutdown :: proc(pool: ^Pool) {
	if !pool_live(pool) {
		return
	}
	sync.mutex_lock(&pool.mu)
	pool.closing = true
	sync.cond_broadcast(&pool.submit_cond)
	// Wake Block-policy submitters so they observe closing and
	// return .Shutting_Down instead of waiting forever.
	sync.cond_broadcast(&pool.space_cond)
	sync.mutex_unlock(&pool.mu)
}

// destroy is teardown, owner-thread only: never call from a job proc and
// never while a borrowed Result is outstanding. It abandons queued
// jobs (they never run), discards undrained records, and — for a
// pool_make pool — frees the one allocation (the pointer must not be
// used afterwards). For a pool_init_into pool it zeroes the header to
// the Destroyed state, so a second destroy is a no-op. Legal and
// expected after shutdown: shutdown does not join or free, destroy does.
// Threaded pools: workers are joined (outside the lock, so they can
// finish their current job and observe destroying) before the header
// is zeroed, so no thread touches the pool or user_data afterwards.
destroy :: proc(pool: ^Pool) {
	if pool == nil || pool.state == .Empty || pool.state == .Destroyed {
		return
	}
	sync.mutex_lock(&pool.mu)
	assert(!in_job_thread, "task.destroy must not be called from a job proc")
	assert(!pool.in_pump, "task.destroy must not be called from inside pump or a wake callback")
	assert(!pool.borrowed_valid, "task.destroy with a borrowed Result outstanding")
	pool.destroying = true
	pool.closing = true
	sync.cond_broadcast(&pool.submit_cond)
	sync.cond_broadcast(&pool.space_cond)
	owned := pool.owned
	storage := pool.owned_base
	allocator := pool.allocator
	threads := pool.threads
	sync.mutex_unlock(&pool.mu)
	// Join outside the lock: workers need mu to write their current
	// job's terminal and to observe destroying on exit. The join is
	// also the happens-before edge for freeing below.
	join_workers(threads)
	sync.mutex_lock(&pool.mu)
	pool^ = Pool{state = .Destroyed}
	sync.mutex_unlock(&pool.mu)
	if owned {
		delete(storage, allocator)
	}
}

@(private)
next_seq_locked :: proc(pool: ^Pool) -> u64 {
	pool.next_seq += 1
	return pool.next_seq
}

@(private)
arm_wake_locked :: proc(pool: ^Pool) -> bool {
	if pool.wake_armed {
		return false
	}
	pool.wake_armed = true
	return true
}

// fire_wake calls the consumer's wake proc after the pool mutex has
// been released. The callback runs on the publisher's stack (inside
// publish/cancel, or inside pump between jobs), so it is SIGNAL-ONLY:
// post a message, write a wakeup fd, set a flag — never synchronously
// call pump, next_result, release_result or destroy from inside it.
// Those re-entrant calls are guarded (pump/next/release return empty
// when in_pump/in_job_thread, destroy asserts) but relying on the guard is a
// bug in the callback, not a supported pattern.
@(private)
fire_wake :: proc(pool: ^Pool, fire: bool) {
	if fire && pool.config.wake != nil {
		pool.config.wake(pool.config.wake_ctx)
	}
}

// job_index_valid compares in u64 BEFORE any narrowing to int: on
// 32-bit targets int(u32_value > max(int)) would wrap negative and
// pass a signed bounds check. Every public entry point that takes a
// caller-supplied Job_Id/Result index goes through here first.
@(private)
job_index_valid :: proc(pool: ^Pool, idx: u32) -> bool {
	return u64(idx) < u64(len(pool.slots))
}

@(private)
slot_of :: proc(pool: ^Pool, ctx: ^Job_Ctx) -> (slot: ^Job_Slot, ok: bool) {
	if ctx == nil || ctx.pool != pool {
		return nil, false
	}
	if ctx.job.generation == 0 || !job_index_valid(pool, ctx.job.index) {
		return nil, false
	}
	s := &pool.slots[ctx.job.index]
	if s.generation != ctx.job.generation || s.state != .Running {
		return nil, false
	}
	return s, true
}
