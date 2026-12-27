// Package work_pool runs blocking work on threads that start when work waits and end when idle.
package work_pool

import "base:runtime"
import "core:mem"
import "core:os"
import "core:sync"
import "core:time"

Error :: enum {
	None,
	Invalid,
	// The waiting line is full. Nothing was queued.
	Full,
	// The pool is destroyed or being destroyed. Nothing was queued.
	Closed,
	// No thread could be started and none is there to run the work. Nothing was queued.
	Thread,
}

// Options sizes a pool. Zero means the default.
Options :: struct {
	// Most threads at one time. Default: four for each processor, at least 8.
	max_threads:  int,
	// Most work that may wait for a thread. Default: 4096.
	max_waiting:  int,
	// Seconds without work after which a thread ends. Default: 10.
	idle_seconds: int,
	// Stack of each thread in bytes. Default: the system default.
	stack_size:   int,
}

Work_Hook :: proc(w: ^Work)

// Work is owned by the caller and lives until run has returned.
Work :: struct {
	run:  Work_Hook,
	data: rawptr,
	// The pool owns this field until the work has started. Never write it.
	next: ^Work,
}

// Stats is a snapshot: threads alive, work running, work waiting for a thread.
Stats :: struct {
	threads, running, waiting: int,
}

@(private = "file")
DEFAULT_WAITING :: 4096

@(private = "file")
DEFAULT_IDLE_SECONDS :: 10

@(private = "file")
MAX_IDLE_SECONDS :: 1 << 20

@(private = "file")
MAX_THREADS :: 1 << 16

// Pool keeps its work in a first-in first-out list of the Work records themselves, so
// submitting never allocates. One mutex guards every field after the settings. Keep the
// pool at a fixed address from pool_init to pool_destroy. The zero value is not started.
Pool :: struct {
	mu:                          sync.Mutex,
	// Idle threads wait here. pool_destroy wakes all of them.
	wake:                        sync.Cond,
	// pool_destroy waits here until the last thread has gone.
	gone:                        sync.Cond,
	// Settings, fixed from pool_init on.
	allocator:                   mem.Allocator,
	max_threads, max_waiting:    int,
	stack_size:                  int,
	idle_for:                    time.Duration,
	// State.
	head, tail:                  ^Work,
	threads, running, waiting:   int,
	// Idle threads, and the wakes already promised to some of them.
	idle, promised:              int,
	closed:                      bool,
}

// pool_init prepares a pool. It starts no thread. allocator becomes the allocator of the
// context in each pool thread, so it must be safe to use from several threads.
@(require_results)
pool_init :: proc(p: ^Pool, options := Options{}, allocator := context.allocator) -> Error {
	if p == nil || p.max_threads != 0 || options.max_threads < 0 || options.max_threads > MAX_THREADS ||
	   options.max_waiting < 0 || options.idle_seconds < 0 || options.idle_seconds > MAX_IDLE_SECONDS ||
	   options.stack_size < 0 {
		return .Invalid
	}
	p^ = {
		allocator   = allocator,
		max_threads = options.max_threads,
		max_waiting = options.max_waiting,
		stack_size  = options.stack_size,
		idle_for    = time.Duration(options.idle_seconds) * time.Second,
	}
	if p.max_threads == 0 {
		p.max_threads = max(8, 4 * os.get_processor_core_count())
	}
	if p.max_waiting == 0 {
		p.max_waiting = DEFAULT_WAITING
	}
	if options.idle_seconds == 0 {
		p.idle_for = DEFAULT_IDLE_SECONDS * time.Second
	}
	return .None
}

// pool_submit queues w. It runs on some pool thread, in the order of arrival. Any thread may
// call it. It never blocks for room. On an error w was not queued and stays with the caller.
@(require_results)
pool_submit :: proc(p: ^Pool, w: ^Work) -> Error {
	if p == nil || w == nil || w.run == nil || p.max_threads == 0 {
		return .Invalid
	}
	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	if p.closed {
		return .Closed
	}
	if p.waiting >= p.max_waiting {
		return .Full
	}
	w.next = nil
	if p.tail != nil {
		p.tail.next = w
	} else {
		p.head = w
	}
	p.tail = w
	p.waiting += 1
	if p.idle > p.promised {
		// An idle thread is free: promise it this work and wake that one thread.
		p.promised += 1
		sync.cond_signal(&p.wake)
		return .None
	}
	if p.threads < p.max_threads {
		p.threads += 1
		if !thread_start(p) {
			p.threads -= 1
			if p.threads == 0 {
				// No thread is there to run it: take w back out of the tail. Work queued
				// by pool_submit_accepted before w stays queued.
				if p.head == w {
					p.head, p.tail = nil, nil
				} else {
					prev := p.head
					for prev.next != w {
						prev = prev.next
					}
					prev.next = nil
					p.tail = prev
				}
				p.waiting -= 1
				return .Thread
			}
		}
	}
	// Otherwise every thread is busy and takes w when it is free.
	return .None
}

// pool_submit_accepted queues w like pool_submit, but never refuses because the waiting
// line is full; it fails only when the pool is closed or the arguments are bad. Use it
// only for work that was already admitted once, for example the continuation of an
// accepted upload, and that must not be dropped: at most one entry per admitted unit.
// When no thread could be started it returns .Thread and w stays queued; a later submit
// or pool_destroy then runs it, so the caller must not submit w again.
@(require_results)
pool_submit_accepted :: proc(p: ^Pool, w: ^Work) -> Error {
	if p == nil || w == nil || w.run == nil || p.max_threads == 0 {
		return .Invalid
	}
	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	if p.closed {
		return .Closed
	}
	w.next = nil
	if p.tail != nil {
		p.tail.next = w
	} else {
		p.head = w
	}
	p.tail = w
	p.waiting += 1
	if p.idle > p.promised {
		p.promised += 1
		sync.cond_signal(&p.wake)
		return .None
	}
	if p.threads < p.max_threads {
		p.threads += 1
		if !thread_start(p) {
			p.threads -= 1
			if p.threads == 0 {
				// No thread is there to run the line. The work stays queued.
				return .Thread
			}
		}
	}
	return .None
}

// pool_destroy refuses new work, lets the threads run all work that was accepted, and waits
// until the last thread has gone. Work still waiting when no thread could ever start runs
// here on the calling thread, so nothing accepted is dropped. Never call it from inside
// work, which would wait for itself.
pool_destroy :: proc(p: ^Pool) {
	if p == nil || p.max_threads == 0 {
		return
	}
	sync.mutex_lock(&p.mu)
	p.closed = true
	sync.cond_broadcast(&p.wake)
	for p.threads > 0 {
		sync.cond_wait(&p.gone, &p.mu)
	}
	// Every thread is gone. Accepted work can only remain if no thread ever started.
	for p.head != nil {
		w := p.head
		p.head = w.next
		if p.head == nil {
			p.tail = nil
		}
		p.waiting -= 1
		p.running += 1
		sync.mutex_unlock(&p.mu)
		w.run(w)
		sync.mutex_lock(&p.mu)
		p.running -= 1
	}
	sync.mutex_unlock(&p.mu)
	p^ = {}
}

// pool_stats counts the threads, the work running and the work waiting, at one moment.
pool_stats :: proc(p: ^Pool) -> Stats {
	if p == nil || p.max_threads == 0 {
		return {}
	}
	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	return {threads = p.threads, running = p.running, waiting = p.waiting}
}

// worker_entry is the first call on a new thread, after the thread system made its context.
@(private = "package")
worker_entry :: proc(p: ^Pool) {
	context.allocator = p.allocator
	worker_main(p)
	// The thread owns its temporary memory, so it gives it back before it ends.
	if context.temp_allocator.procedure == runtime.default_temp_allocator_proc {
		runtime.default_temp_allocator_destroy(auto_cast context.temp_allocator.data)
	}
	runtime.run_thread_local_cleaners()
}

// worker_main takes work in order until the pool is closed and empty, or the thread has
// been idle too long. The mutex is held except while work runs and while waiting.
@(private = "file")
worker_main :: proc(p: ^Pool) {
	since: time.Tick
	timing := false
	sync.mutex_lock(&p.mu)
	for {
		if w := p.head; w != nil {
			p.head = w.next
			if p.head == nil {
				p.tail = nil
			}
			p.waiting -= 1
			p.running += 1
			timing = false
			sync.mutex_unlock(&p.mu)
			w.run(w)
			// The work may use the temporary allocator of this thread. Give it back each time.
			free_all(context.temp_allocator)
			sync.mutex_lock(&p.mu)
			p.running -= 1
			continue
		}
		if p.closed {
			break
		}
		if !timing {
			since, timing = time.tick_now(), true
		}
		left := p.idle_for - time.tick_since(since)
		if left <= 0 {
			break
		}
		p.idle += 1
		_ = sync.cond_wait_with_timeout(&p.wake, &p.mu, left)
		p.idle -= 1
		// Any thread that wakes takes one promise. Work in the list is found at the top.
		if p.promised > 0 {
			p.promised -= 1
		}
	}
	p.threads -= 1
	if p.threads == 0 {
		sync.cond_broadcast(&p.gone)
	}
	sync.mutex_unlock(&p.mu)
}
