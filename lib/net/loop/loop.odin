// Single-owner readiness loop. Cross-thread entry is limited to wakeup, defer and post.
package loop

import "core:mem"
import "core:sync"

Error :: enum {
	None,
	Invalid,
	Unsupported,
	Permission_Denied,
	System,
	Capacity,
	Allocation,
	Backpressure,
	Closed,
}

Hook :: proc(l: ^Loop, data: rawptr)

@(private = "package")
Job :: struct {
	run: Hook,
	data: rawptr,
}

@(private = "package")
RECEIVE_PAD :: 32

RECEIVE_CAPACITY :: 512 * 1024

@(private = "package")
CORK_CAPACITY :: 16384

// Shared receive and cork buffers are allocated lazily and independently.
@(private = "package")
Buffers :: struct {
	receive, cork: []u8,
}

@(private, require_results)
alloc_receive_buffer :: #force_no_inline proc(l: ^Loop) -> bool {
	data, err := mem.alloc_bytes_non_zeroed(RECEIVE_CAPACITY + 2 * RECEIVE_PAD, 16, l.allocator)
	if err != nil {
		return false
	}
	l.buffers.receive = data
	return true
}

@(private, require_results)
alloc_cork_buffer :: #force_no_inline proc(l: ^Loop) -> bool {
	data, err := mem.alloc_bytes_non_zeroed(CORK_CAPACITY, 16, l.allocator)
	if err != nil {
		return false
	}
	l.buffers.cork = data
	return true
}

@(thread_local, private = "package")
owner: rawptr

// Keep at a stable address. The caller may set pre, post and user_data.
Loop :: struct {
	backend: Backend,
	echo_server_ctx, echo_client_ctx: Context,
	pre, post: Hook,
	user_data: rawptr,
	allocator: mem.Allocator,
	memory: []u8,
	buffers: Buffers,
	stride, capacity, used, active: int,
	free_head, closed_head: u32,
	corked, hot_socket: Socket,
	cork_len: int,
	hot_slot: ^Slot,
	hot_ext: rawptr, // Extension of hot_slot, computed once when the event starts.
	cork_slot: ^Slot, // Slot of the corked socket, set exactly while corked is.
	cork_auto: bool,
	phase: u64,
	lock: sync.Mutex,
	jobs: [256]Job,
	head, pending: int,
	initialized, stopped, running, dispatching: bool,
	// Zero, or the highest slot that held a paused listener. Resume looks no further (see accept.odin).
	paused_top: u32,
	// Open sockets with output that the kernel refused; it changes only when a socket starts or stops waiting.
	waiting_count: int,
	// on_sweep, when set, runs on the owner thread at the end of each timeout sweep (about every 4 s).
	on_sweep: Hook,
	sweep_data: rawptr,
	timers: Wheel,
	// Keep these two last. loop_destroy clears every field before them and leaves these
	// to the atomic calls of threads that still post (see post.odin).
	post_head: ^Post,
	wakers: int,
}

// loop_init reserves stable slots including max_ext_size bytes of inline storage.
@(require_results)
loop_init :: proc(l: ^Loop, capacity := 4096, max_ext_size := 64, allocator := context.allocator) -> Error {
	if l == nil || l.initialized || owner != nil || capacity <= 0 || u64(capacity) > u64(max(u32)) ||
	   max_ext_size < 0 || max_ext_size > max(int) - HEADER - 15 {
		return .Invalid
	}
	stride := (HEADER + max_ext_size + 15) &~ 15
	if capacity > max(int) / stride {
		return .Invalid
	}
	if err := backend_init(&l.backend); err != .None {
		return err
	}
	memory, err := mem.alloc_bytes_non_zeroed(capacity * stride, 16, allocator)
	if err != nil {
		backend_destroy(&l.backend)
		return .Allocation
	}
	l.memory = memory
	l.allocator = allocator
	l.stride = stride
	l.capacity = capacity
	l.buffers = {}
	l.initialized = true
	owner = rawptr(l)
	post_start(l)
	return .None
}

// loop_destroy cancels jobs, timers and posts and releases all descriptors without invoking
// callbacks. Join producers first. Call outside dispatch on the owner thread.
// Afterwards no timer is running and loop_post returns `.Closed`.
loop_destroy :: proc(l: ^Loop) {
	if l == nil || owner != l || l.dispatching {
		return
	}
	post_close(l)
	timers_reset(l)
	for i in 0 ..< l.used {
		p := slot(l, u32(i + 1))
		if p.kind != .Free && p.kind != .Closed {
			backend_close(p.fd)
		}
		if p.queue != nil {
			delete(p.queue, l.allocator)
		}
	}
	backend_destroy(&l.backend)
	if len(l.buffers.receive) != 0 {
		delete(l.buffers.receive, l.allocator)
	}
	if len(l.buffers.cork) != 0 {
		delete(l.buffers.cork, l.allocator)
	}
	delete(l.memory, l.allocator)
	owner = nil
	mem.zero(l, int(offset_of(Loop, post_head)))
}

// loop_wakeup is thread-safe until destruction begins.
@(require_results)
loop_wakeup :: proc(l: ^Loop) -> Error {
	if l == nil || !l.initialized {
		return .Invalid
	}
	return backend_wakeup(&l.backend)
}

// loop_defer queues a callback from any thread. Keep data alive through execution.
@(require_results)
loop_defer :: proc(l: ^Loop, run: Hook, data: rawptr = nil) -> Error {
	if l == nil || !l.initialized || run == nil {
		return .Invalid
	}
	sync.mutex_lock(&l.lock)
	defer sync.mutex_unlock(&l.lock)
	if l.pending == len(l.jobs) {
		return .Capacity
	}
	// The consumer takes the same lock after draining eventfd. A failed
	// nonblocking wake thus leaves no unannounced work in the queue.
	if err := loop_wakeup(l); err != .None {
		return err
	}
	l.jobs[(l.head + l.pending) % len(l.jobs)] = {run, data}
	l.pending += 1
	return .None
}

@(private)
job_count :: proc(l: ^Loop) -> int {
	sync.mutex_lock(&l.lock)
	defer sync.mutex_unlock(&l.lock)
	return l.pending
}

@(private = "package")
run_jobs :: proc(l: ^Loop) {
	count := job_count(l)
	for _ in 0 ..< count {
		sync.mutex_lock(&l.lock)
		job := l.jobs[l.head]
		l.head = (l.head + 1) % len(l.jobs)
		l.pending -= 1
		sync.mutex_unlock(&l.lock)
		job.run(l, job.data)
	}
	// The same wake announces posts. The eventfd was read before this call.
	run_posts(l)
}

// loop_stop completes the current iteration. The next loop_run may resume.
loop_stop :: proc(l: ^Loop) {
	if l != nil && owner == l {
		l.stopped = true
	}
}

// loop_run waits until stop or no live sockets, queued callbacks, posts and running timers remain.
@(require_results)
loop_run :: proc(l: ^Loop) -> Error {
	if l == nil || owner != l || l.dispatching {
		return .Invalid
	}
	l.running = true
	defer l.running = false
	l.stopped = false
	for !l.stopped && (l.active > 0 || job_count(l) > 0 || l.timers.count != 0 || post_pending(l)) {
		if err := loop_run_once(l, -1); err != .None {
			return err
		}
	}
	reclaim(l)
	return .None
}

// loop_run_once waits up to timeout_ms milliseconds, or indefinitely for -1.
@(require_results)
loop_run_once :: proc(l: ^Loop, timeout_ms: i32) -> Error {
	if l == nil || owner != l || l.dispatching || timeout_ms < -1 {
		return .Invalid
	}
	l.dispatching = true
	l.stopped = false
	if l.pre != nil {
		l.pre(l, l.user_data)
	}
	// A loop without timers pays this one compare. With timers the wait ends at the next one.
	timed := l.timers.count != 0
	err := Error.None
	if !l.stopped && (!l.running || l.active > 0 || job_count(l) > 0 || timed || post_pending(l)) {
		wait := timeout_ms
		if timed {
			wait = timer_wait(l, timeout_ms)
		}
		err = backend_wait(l, wait)
	}
	if timed {
		timers_fire(l)
	}
	if l.post != nil {
		l.post(l, l.user_data)
	}
	if l.closed_head != 0 {
		reclaim(l)
	}
	l.dispatching = false
	return err
}
