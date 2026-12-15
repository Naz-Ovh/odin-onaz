// Single-owner readiness loop. Cross-thread entry is limited to wakeup and defer.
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
Buffers :: struct {
	receive: [512 * 1024 + 64]u8,
	cork: [16384]u8,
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
	buffers: ^Buffers,
	stride, capacity, used, active: int,
	free_head, closed_head: u32,
	corked, hot_socket: Socket,
	cork_len: int,
	hot_slot: ^Slot,
	cork_auto: bool,
	phase: u64,
	lock: sync.Mutex,
	jobs: [256]Job,
	head, pending: int,
	initialized, stopped, running, dispatching: bool,
}

// loop_init reserves stable slots including max_ext_size bytes of inline storage.
@(require_results)
loop_init :: proc(l: ^Loop, capacity := 4096, max_ext_size := 64, allocator := context.allocator) -> Error {
	if l == nil || l.initialized || owner != nil || capacity <= 0 || u64(capacity) > u64(max(u32)) ||
	   max_ext_size < 0 || max_ext_size > max(int) - HEADER - 15 {
		return .Invalid
	}
	stride := (HEADER + max_ext_size + 15) &~ 15
	if capacity > (max(int) - size_of(Buffers)) / stride {
		return .Invalid
	}
	if err := backend_init(&l.backend); err != .None {
		return err
	}
	memory, err := mem.alloc_bytes(capacity * stride + size_of(Buffers), 16, allocator)
	if err != nil {
		backend_destroy(&l.backend)
		return .Allocation
	}
	l.memory = memory
	l.allocator = allocator
	l.stride = stride
	l.capacity = capacity
	// The final aligned region is disjoint from all slots and lives until destroy.
	l.buffers = cast(^Buffers)&memory[capacity * stride]
	l.initialized = true
	owner = rawptr(l)
	return .None
}

// loop_destroy cancels jobs and releases all descriptors without invoking callbacks.
// Join producers first. Call outside dispatch on the owner thread.
loop_destroy :: proc(l: ^Loop) {
	if l == nil || owner != l || l.dispatching {
		return
	}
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
	delete(l.memory, l.allocator)
	owner = nil
	l^ = {}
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
}

// loop_stop completes the current iteration. The next loop_run may resume.
loop_stop :: proc(l: ^Loop) {
	if l != nil && owner == l {
		l.stopped = true
	}
}

// loop_run waits until stop or no live sockets and no queued callbacks remain.
@(require_results)
loop_run :: proc(l: ^Loop) -> Error {
	if l == nil || owner != l || l.dispatching {
		return .Invalid
	}
	l.running = true
	defer l.running = false
	l.stopped = false
	for !l.stopped && (l.active > 0 || job_count(l) > 0) {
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
	err := Error.None
	if !l.stopped && (!l.running || l.active > 0 || job_count(l) > 0) {
		err = backend_wait(l, timeout_ms)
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
