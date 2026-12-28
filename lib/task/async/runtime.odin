package async

import "core:mem"
import "core:os"
import "core:sync"
import thr "core:thread"
import "core:time"

import tstack "onaz:task/stack"
import workpool "onaz:task/work_pool"

// Runtime_Parts holds the allocations and pools built by start. free_runtime_parts frees what was built.
Runtime_Parts :: struct {
	allocator:    mem.Allocator,
	workers_raw:  rawptr,
	workers:      rawptr,
	handles:      rawptr,
	timer_heap:   [dynamic]Timer_Entry,
	heap_ready:   bool,
	stacks_ready: bool,
	pool_ready:   bool,
}

// free_runtime_parts frees the pools and allocations built by start. warm is the starting worker in stop, or nil after a failed start.
free_runtime_parts :: proc(parts: Runtime_Parts, warm: ^Worker) {
	if parts.pool_ready {
		workpool.pool_destroy(&rt.pool)
	}
	if warm != nil && warm.has_warm {
		warm_stack := warm.warm
		tstack.stack_release(&rt.stacks, &warm_stack)
		warm.has_warm = false
	}
	if parts.stacks_ready {
		tstack.pool_destroy(&rt.stacks)
	}
	if parts.heap_ready {
		delete(parts.timer_heap)
	}
	if parts.workers_raw != nil {
		mem.free(parts.workers_raw, parts.allocator)
	}
	if parts.workers != nil {
		mem.free(parts.workers, parts.allocator)
	}
	if parts.handles != nil {
		mem.free(parts.handles, parts.allocator)
	}
}

// fill_runtime stores the built parts in the runtime. start publishes the running state after it. The caller holds the lifecycle lock.
fill_runtime :: proc(
	alloc: mem.Allocator,
	max_workers: int,
	shrink_after: time.Duration,
	workers: []^Worker,
	workers_raw: []u8,
	handles: []^thr.Thread,
	heap: [dynamic]Timer_Entry,
) {
	rt.allocator = alloc
	rt.max_workers = max_workers
	rt.shrink_after = shrink_after
	rt.workers = workers
	rt.workers_raw = workers_raw
	rt.thread_handles = handles
	rt.main_worker = workers[0]
	rt.shared_head = nil
	rt.shared_tail = nil
	rt.timer_heap = heap
	rt.timer_seq = 0
	// Seq_Cst stopping store initializes the flag every loop load reads.
	sync.atomic_store_explicit(&rt.stopping, 0, .Seq_Cst)
	// Seq_Cst free_slots store counts worker 0 running and every other slot free.
	sync.atomic_store_explicit(&rt.free_slots, i32(max_workers - 1), .Seq_Cst)
	// Seq_Cst searching store initializes the searcher count wake_one claims.
	sync.atomic_store_explicit(&rt.searching, 0, .Seq_Cst)
	// Seq_Cst live_workers store publishes worker 0 to scanners.
	sync.atomic_store_explicit(&rt.live_workers, 1, .Seq_Cst)
	// Seq_Cst next_slot store reserves slot 0 for the starting thread.
	sync.atomic_store_explicit(&rt.next_slot, 1, .Seq_Cst)
	// Seq_Cst shared_count store initializes the shared list count.
	sync.atomic_store_explicit(&rt.shared_count, 0, .Seq_Cst)
	// Seq_Cst ext_started store initializes the plain-thread spawn count.
	sync.atomic_store_explicit(&rt.ext_started, 0, .Seq_Cst)
	// Seq_Cst ext_ended store initializes the plain-thread finish count.
	sync.atomic_store_explicit(&rt.ext_ended, 0, .Seq_Cst)
	// Seq_Cst earliest store with zero says no timer deadline is set.
	sync.atomic_store_explicit(&rt.earliest, 0, .Seq_Cst)
	// Seq_Cst timer_worker store with -1 says no worker holds the timer role.
	sync.atomic_store_explicit(&rt.timer_worker, -1, .Seq_Cst)
}

// start_worker_zero gives worker 0 a thread of its own. The caller holds the lifecycle lock and has not published the runtime yet.
start_worker_zero :: proc() -> bool {
	saved := context
	context.allocator = rt.allocator
	t := thr.create(worker_thread_entry)
	context = saved
	if t == nil {
		return false
	}
	t.data = rawptr(rt.workers[0])
	rt.thread_handles[0] = t
	return true
}

// start starts the runtime with options. The calling thread becomes worker 0, unless options ask for own_threads.
start :: proc(options := Options{}) -> bool {
	if options.workers < 0 || options.max_threads < 0 || options.stack_size < 0 {
		return false
	}
	sync.mutex_lock(&lifecycle_lock)
	// Seq_Cst state load pairs with Seq_Cst state stores in start and stop.
	if state := sync.atomic_load_explicit(&rt.state, .Seq_Cst); state != STATE_STOPPED {
		sync.mutex_unlock(&lifecycle_lock)
		// While stop frees the runtime there is nothing to use.
		return state == STATE_RUNNING
	}
	alloc := context.allocator
	parts := Runtime_Parts{allocator = alloc}
	max_workers := options.workers
	if max_workers == 0 {
		max_workers = max(2, os.get_processor_core_count())
	}
	if max_workers > 1024 {
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	shrink_after := options.shrink_after
	if shrink_after == 0 {
		shrink_after = 10 * time.Millisecond
	}
	stride := ((size_of(Worker) + 127) / 128) * 128
	raw_bytes, aerr := mem.alloc_bytes(stride * max_workers, 128, alloc)
	if aerr != nil {
		free_runtime_parts(parts, nil)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	parts.workers_raw = rawptr(raw_data(raw_bytes))
	workers_bytes, werr := mem.alloc_bytes(size_of(^Worker) * max_workers, align_of(^Worker), alloc)
	if werr != nil {
		free_runtime_parts(parts, nil)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	parts.workers = rawptr(raw_data(workers_bytes))
	workers := (cast([^]^Worker)raw_data(workers_bytes))[:max_workers]
	for i in 0 ..< max_workers {
		w := cast(^Worker)rawptr(&raw_bytes[i * stride])
		w.id = i
		workers[i] = w
	}
	handles_bytes, herr := mem.alloc_bytes(size_of(^thr.Thread) * max_workers, align_of(^thr.Thread), alloc)
	if herr != nil {
		free_runtime_parts(parts, nil)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	parts.handles = rawptr(raw_data(handles_bytes))
	handles := (cast([^]^thr.Thread)raw_data(handles_bytes))[:max_workers]
	heap := make([dynamic]Timer_Entry, alloc)
	if e := reserve(&heap, 1024); e != nil {
		free_runtime_parts(parts, nil)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	parts.timer_heap = heap
	parts.heap_ready = true
	// Zero means the default. Below 16 KB not even a formatted print fits.
	stack_size := tstack.DEFAULT_STACK_SIZE if options.stack_size == 0 else max(options.stack_size, 16 * 1024)
	if e := tstack.pool_init(&rt.stacks, stack_size, alloc); e != .None {
		free_runtime_parts(parts, nil)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	parts.stacks_ready = true
	if e := workpool.pool_init(&rt.pool, workpool.Options{max_threads = options.max_threads}, alloc); e != .None {
		free_runtime_parts(parts, nil)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	fill_runtime(alloc, max_workers, shrink_after, workers, raw_bytes, handles, heap)
	if options.own_threads {
		rt.own_threads = true
		if !start_worker_zero() {
			free_runtime_parts(parts, nil)
			rt = {}
			sync.mutex_unlock(&lifecycle_lock)
			return false
		}
	} else {
		set_current_worker(workers[0])
		set_current_task(nil)
		set_current_resume_to(&workers[0].resume_sp)
	}
	// Seq_Cst state store publishes the fully built runtime to ensure_started.
	sync.atomic_store_explicit(&rt.state, STATE_RUNNING, .Seq_Cst)
	if options.own_threads {
		thr.start(rt.thread_handles[0])
	}
	sync.mutex_unlock(&lifecycle_lock)
	return true
}

// runs_alone tells whether tasks run while the thread that called start never waits in this package.
// It is false without a runtime, and with one worker that is the starting thread itself.
runs_alone :: proc() -> bool {
	sync.mutex_lock(&lifecycle_lock)
	defer sync.mutex_unlock(&lifecycle_lock)
	// Seq_Cst state load pairs with Seq_Cst state stores in start and stop.
	if sync.atomic_load_explicit(&rt.state, .Seq_Cst) != STATE_RUNNING {
		return false
	}
	return rt.own_threads || rt.max_workers > 1
}

// ensure_started starts the runtime with defaults when needed. Spawns take this fast path.
ensure_started :: proc() -> bool {
	// Acquire state load pairs with the Seq_Cst state store at the end of start.
	if sync.atomic_load_explicit(&rt.state, .Acquire) == STATE_RUNNING {
		return true
	}
	return start(Options{})
}

// stop waits until all tasks ended, then ends and frees the runtime. With own_threads any plain thread may call it, else only the starting thread.
stop :: proc() {
	assert(current_task() == nil, "stop must not be called from a task")
	// A second stop waits here until the first one is done, and then finds nothing to stop.
	sync.mutex_lock(&stop_lock)
	defer sync.mutex_unlock(&stop_lock)
	// Under the lifecycle lock no start is half done, so worker 0 has been started.
	sync.mutex_lock(&lifecycle_lock)
	// Seq_Cst state load pairs with Seq_Cst state stores in start and stop.
	if sync.atomic_load_explicit(&rt.state, .Seq_Cst) == STATE_STOPPED {
		sync.mutex_unlock(&lifecycle_lock)
		return
	}
	if rt.own_threads {
		assert(current_worker() == nil, "stop must not be called by a worker")
	} else {
		assert(current_worker() == rt.main_worker, "stop must be called by the starting thread")
	}
	// Seq_Cst stopping store pairs with Seq_Cst stopping loads in every worker loop.
	sync.atomic_store_explicit(&rt.stopping, 1, .Seq_Cst)
	w := rt.main_worker
	// Draining may start more workers, which takes this lock.
	sync.mutex_unlock(&lifecycle_lock)
	if rt.own_threads {
		// Worker 0 leaves its loop when every task ended. Whoever ends the last one wakes it.
		unpark(w)
		thr.join(rt.thread_handles[0])
		thr.destroy(rt.thread_handles[0])
		w = nil
	} else {
		worker_loop(w, .Extra, nil, {})
	}
	sync.mutex_lock(&lifecycle_lock)
	// Seq_Cst state store blocks new worker creation while teardown reads the handle table.
	sync.atomic_store_explicit(&rt.state, STATE_TEARDOWN, .Seq_Cst)
	// Seq_Cst live load under the lock reads the creation count create_extra_worker publishes.
	live := sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst)
	sync.mutex_unlock(&lifecycle_lock)
	// Teardown state blocks new workers, so the tables stay as they are with the lock released. No copy is needed.
	for i in 1 ..< int(live) {
		unpark(rt.workers[i])
		sync.futex_signal(&rt.workers[i].park)
	}
	for i in 1 ..< int(live) {
		h := rt.thread_handles[i]
		if h != nil {
			thr.join(h)
			thr.destroy(h)
		}
	}
	parts := Runtime_Parts{
		allocator    = rt.allocator,
		workers_raw  = rawptr(raw_data(rt.workers_raw)),
		workers      = rawptr(raw_data(rt.workers)),
		handles      = rawptr(raw_data(rt.thread_handles)),
		timer_heap   = rt.timer_heap,
		heap_ready   = true,
		stacks_ready = true,
		pool_ready   = true,
	}
	free_runtime_parts(parts, w)
	if w != nil {
		set_current_worker(nil)
		set_current_task(nil)
		set_current_resume_to(nil)
	}
	// A start on another thread sees either the teardown state or the empty runtime.
	sync.mutex_lock(&lifecycle_lock)
	rt = {}
	sync.mutex_unlock(&lifecycle_lock)
}
