package task

// onaz:task stage 1: the inline task pool. Caller-controlled storage,
// bounded queues, publish + coalesced wake, reserved terminals, no OS
// imports and no threads yet (see docs/code/onaz-task.md in FDM, and
// README.md here). Jobs run only when the consumer calls pump, on the
// caller's thread. Stage 2 adds the threaded executor behind the same
// contract.

import "base:runtime"
import sync "core:sync"

// Error is the complete failure vocabulary of this package.
Error :: enum {
	None,
	Invalid_Config,
	Bad_Size,
	Queue_Full,
	Shutting_Down,
	Unsupported,
}

// Config sizes and wires one pool. workers must be 0 in stage 1 (the
// inline executor); init_context must be nil in stage 1. wake may be nil
// (consumer drains by calling next_result directly); wake_ctx is passed
// to wake unchanged and may itself be nil.
Config :: struct {
	workers:          int,
	submit_capacity:  int,
	result_capacity:  int,
	max_result_bytes: int,
	wake:             proc "contextless" (ctx: rawptr), // signal-only, see fire_wake
	wake_ctx:         rawptr,
	init_context:     Maybe(runtime.Context),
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
	job:       u32,
	tombstone: bool,
	_pad:      [3]byte,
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
	mu:            sync.Mutex,
	submit_cond:   sync.Cond,
	state:         Pool_State,
	closing:       bool,
	destroying:    bool,
	wake_armed:    bool,
	in_pump:       bool,
	in_job:        bool,
	submit_head:   int,
	submit_count:  int,
	result_head:   int,
	result_count:  int,
	borrowed_valid: bool,
	borrowed:      Result,
	next_seq:      u64,
	owned:         bool,
}

@(private)
Layout :: struct {
	total:        int,
	header_span:  int,
	submit_off:   int,
	slots_off:    int,
	results_off:  int,
	arena_off:    int,
	arena_bytes:  int,
	max_align:    int,
}

@(private)
config_validate :: proc(config: Config) -> Error {
	if config.workers < 0 || config.submit_capacity < 1 ||
		config.result_capacity < 1 || config.max_result_bytes < 0 {
		return .Invalid_Config
	}
	if config.workers > 0 {
		return .Unsupported
	}
	if config.init_context != nil {
		return .Invalid_Config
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
	l.max_align = max(align_of(Pool), align_of(Submit_Entry), align_of(Job_Slot), align_of(Result_Entry))
	header, ok1 := align_up_checked(size_of(Pool), align_of(Pool))
	submit_bytes, ok2 := checked_mul(config.submit_capacity, size_of(Submit_Entry))
	slots_bytes, ok3 := checked_mul(config.submit_capacity, size_of(Job_Slot))
	results_bytes, ok4 := checked_mul(config.result_capacity, size_of(Result_Entry))
	arena_bytes, ok5 := checked_mul(config.result_capacity, config.max_result_bytes)
	if !(ok1 && ok2 && ok3 && ok4 && ok5) {
		return {}, .Bad_Size
	}
	l.header_span = header
	off := header
	steps := [4]struct {
		size, align: int,
		dst:         ^int,
	}{
		{submit_bytes, align_of(Submit_Entry), &l.submit_off},
		{slots_bytes, align_of(Job_Slot), &l.slots_off},
		{results_bytes, align_of(Result_Entry), &l.results_off},
		{arena_bytes, align_of(u8), &l.arena_off},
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
// It allocates nothing and copies config by value.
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
		slots = (cast([^]Job_Slot)raw_data(storage[sl_rel:]))[:config.submit_capacity],
		submit_ring = (cast([^]Submit_Entry)raw_data(storage[s_rel:]))[:config.submit_capacity],
		results = (cast([^]Result_Entry)raw_data(storage[r_rel:]))[:config.result_capacity],
		arena = storage[a_rel:][:l.arena_bytes],
		state = .Live,
	}
	for &slot in pool.slots {
		slot = Job_Slot{generation = 1}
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
	if ierr := pool_init_into(p, storage[l.header_span:], config); ierr != .None {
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
// nothing: queued jobs still run via pump. Idempotent; safe in any
// state (a no-op on an empty/destroyed pool).
shutdown :: proc(pool: ^Pool) {
	if !pool_live(pool) {
		return
	}
	sync.mutex_lock(&pool.mu)
	pool.closing = true
	sync.cond_broadcast(&pool.submit_cond)
	sync.mutex_unlock(&pool.mu)
}

// destroy is teardown, owner-thread only: never call from a job proc and
// never while a borrowed Result is outstanding. It abandons queued
// jobs (they never run), discards undrained records, and — for a
// pool_make pool — frees the one allocation (the pointer must not be
// used afterwards). For a pool_init_into pool it zeroes the header to
// the Destroyed state, so a second destroy is a no-op. Legal and
// expected after shutdown: shutdown does not join or free, destroy does.
destroy :: proc(pool: ^Pool) {
	if pool == nil || pool.state == .Empty || pool.state == .Destroyed {
		return
	}
	sync.mutex_lock(&pool.mu)
	assert(!pool.in_job, "task.destroy must not be called from a job proc")
	assert(!pool.in_pump, "task.destroy must not be called from inside pump or a wake callback")
	assert(!pool.borrowed_valid, "task.destroy with a borrowed Result outstanding")
	pool.destroying = true
	pool.closing = true
	sync.cond_broadcast(&pool.submit_cond)
	owned := pool.owned
	storage := pool.owned_base
	allocator := pool.allocator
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
// when in_pump/in_job, destroy asserts) but relying on the guard is a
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
