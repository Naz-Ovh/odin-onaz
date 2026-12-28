// Package async runs light tasks on worker threads and blocking tasks on a thread pool.
package async

import "base:runtime"
import "core:mem"
import "core:sync"
import thr "core:thread"
import "core:time"

import tstack "onaz:task/stack"
import workpool "onaz:task/work_pool"

// None is the result type of a task whose procedure has no result.
None :: struct {}

// Options sizes the runtime. The zero value is the default everywhere.
Options :: struct {
	// Most light workers, counting the starting thread as worker 0. Zero means one per processor thread, at least 2.
	workers:      int,
	// Most blocking-pool threads. Zero means the work_pool default.
	max_threads:  int,
	// Address range of each light-task stack in bytes. Zero means the default.
	stack_size:   int,
	// How long a task may wait before its stack is offered for shrinking. Zero means 10 ms, negative disables it.
	shrink_after: time.Duration,
	// The calling thread does not become a worker: worker 0 gets a thread of its own. For programs whose threads never wait in this package, such as servers.
	own_threads:  bool,
}

// Task is a handle to a task. Use each Task exactly once, with await or detach.
Task :: struct($R: typeid) {
	rec:           ^Header,
	result_ptr:    ^R,
	inline:        bool,
	inline_result: R,
}

// Pending is what a stopped task asked its worker to do after the switch back.
Pending :: enum u8 {
	None,
	Yield,
	Sleep,
	Await,
	Finish,
}

// Completion word values. Task and plain-waiter pointers are stored directly, see the encoders below.
WORD_NONE :: 0
WORD_OWNER :: 2
WORD_DETACHED :: 4
WORD_DONE :: 6

// Runtime states, guarded by the lifecycle lock and read with a fast atomic load.
STATE_STOPPED :: 0
STATE_RUNNING :: 1
STATE_TEARDOWN :: 2

// HAS_STACK marks a header whose stack field holds a live task stack.
HAS_STACK :: u8(1)

// SHRINK_WANTED marks a task stopped in sleep whose stack should be offered for shrinking.
SHRINK_WANTED :: u8(2)

// SLEEP_REFUSED tells a sleeping task that it was woken before its time, because the timer list could not grow.
SLEEP_REFUSED :: u8(4)

// SHRINK_BATCH is how many sleeping stacks one worker collects before shrinking them together.
SHRINK_BATCH :: 32

// Plain_Waiter lives on the waiting thread until the finisher has signalled it.
Plain_Waiter :: struct {
	park: sync.Futex,
	// done is the second word: 0 pending, 1 the finisher no longer touches this record.
	done: u32,
}

// Header is the shared record at the start of every task box. Plain fields are only touched by the task and its worker between switches.
Header :: struct {
	// word is the one completion word. Every access is atomic; see the loop, idle and wait code.
	word:    uintptr,
	// run is read once by the first entry, then never again.
	run:     proc(rec: rawptr),
	// ctx is the spawner context. Its temp_allocator is replaced on the task stack.
	ctx:     runtime.Context,
	storage: struct #raw_union {
		stack: tstack.Stack,
		pool:  workpool.Work,
	},
	// link is the next task in the shared list, under the shared lock.
	link:    ^Header,
	// arg holds the pending await target or sleep deadline while the task is stopped.
	arg:          uintptr,
	pending:      Pending,
	flags:        u8,
	// shrink_slot is atomic: 0 means none, else the buffering worker and slot index plus one.
	// Both shrink fields are only valid while flags has SHRINK_WANTED and the task is stopped, so a new task does not set them.
	// It fits in u16 because workers are capped at 1024 and a batch has 32 slots.
	shrink_slot:  u16,
	// shrink_done is atomic: 0 while a flush owns the stack, 1 once that flush is finished.
	shrink_done:  u8,
}

// Worker is one light-task worker. Slot 0 belongs to the thread that started the runtime.
Worker :: struct {
	// next is the owner's fast slot. Only atomic operations touch it and next_seq.
	next:        uintptr,
	next_seq:    u64,
	_pad_next:   [48]u8,
	// head is claimed by everybody. tail is stored by the owner and read by thieves.
	head:        u64,
	tail:        u64,
	_pad_ring:   [48]u8,
	ring:        [256]uintptr,
	// park is the futex word: 0 running, 1 parked, 2 woken as searcher, 3 woken.
	park:        sync.Futex,
	_pad_park:   [4]u8,
	// started counts tasks spawned by this worker. ended counts tasks finished by this worker.
	started:     u64,
	ended:       u64,
	_pad_owner:  [40]u8,
	// The fields below are mainly used by the owning thread. Parked and flushed fields are read by tests.
	id:            int,
	resume_sp:     rawptr,
	warm:          tstack.Stack,
	has_warm:      bool,
	searching:     bool,
	tick:          u64,
	streak:        int,
	idle_flushed:  bool,
	// shrink_n is the owner's count of collected sleeping stacks. Only the owner writes it.
	shrink_n:      int,
	// shrink_slots holds collected headers. The owner writes them; a flush or a runner exchanges them to nil.
	shrink_slots:  [SHRINK_BATCH]uintptr,
	// park_count counts futex waits by this worker. The owner adds to it with a relaxed atomic add.
	park_count:    u64,
}

// Timer_Entry is one sleeping task in the timer heap.
Timer_Entry :: struct {
	deadline: time.Tick,
	task:     ^Header,
	seq:      u64,
}

// Runtime is the one global runtime behind start, stop, async and thread.
Runtime :: struct {
	// Atomic fields are touched only with atomic or futex operations. Those written often have their own cache lines.
	state:          u32,
	stopping:       i32,
	live_workers:   i32,
	next_slot:      i32,
	_pad_state:     [112]u8,
	free_slots:     i32,
	searching:      i32,
	_pad_idle:      [120]u8,
	shared_count:   i32,
	ext_started:    u64,
	ext_ended:      u64,
	earliest:       i64,
	timer_worker:   i64,
	// Plain fields are immutable while running, or guarded by the lock named next to them.
	allocator:      mem.Allocator,
	max_workers:    int,
	shrink_after:   time.Duration,
	workers:        []^Worker,
	workers_raw:    []u8,
	thread_handles: []^thr.Thread,
	main_worker:    ^Worker,
	own_threads:    bool,
	stacks:         tstack.Pool,
	pool:           workpool.Pool,
	// shared_head and shared_tail are guarded by shared_lock.
	shared_lock:    sync.Mutex,
	shared_head:    ^Header,
	shared_tail:    ^Header,
	// timer_heap and timer_seq are guarded by timer_lock.
	timer_lock:     sync.Mutex,
	timer_heap:     [dynamic]Timer_Entry,
	timer_seq:      u64,
}

@(private = "package")
rt: Runtime

// lifecycle_lock guards start, stop and the creation of workers. It stays outside the runtime, which stop resets.
@(private = "package")
lifecycle_lock: sync.Mutex

// stop_lock lets one stop run at a time. It is held while tasks drain, so nothing a worker needs may take it.
@(private = "package")
stop_lock: sync.Mutex

@(thread_local, private = "package")
tls_task: ^Header

@(thread_local, private = "package")
tls_worker: ^Worker

@(thread_local, private = "package")
tls_resume_to: ^rawptr

// current_task reads the task running on this thread. It is not inlined, so a task that moved threads never sees a stale address.
current_task :: #force_no_inline proc "contextless" () -> ^Header {
	return tls_task
}

// set_current_task sets the task running on this thread.
set_current_task :: #force_no_inline proc "contextless" (h: ^Header) {
	tls_task = h
}

// current_worker reads the worker owning this thread.
current_worker :: #force_no_inline proc "contextless" () -> ^Worker {
	return tls_worker
}

// set_current_worker sets the worker owning this thread.
set_current_worker :: #force_no_inline proc "contextless" (w: ^Worker) {
	tls_worker = w
}

// current_resume_to reads where a switch back lands for the current switch.
current_resume_to :: #force_no_inline proc "contextless" () -> ^rawptr {
	return tls_resume_to
}

// set_current_resume_to sets where a switch back lands.
set_current_resume_to :: #force_no_inline proc "contextless" (p: ^rawptr) {
	tls_resume_to = p
}

// enc_ptr encodes a header pointer as a word.
enc_ptr :: #force_inline proc "contextless" (h: ^Header) -> uintptr {
	return uintptr(rawptr(h))
}

// dec_ptr decodes a header pointer from a word.
dec_ptr :: #force_inline proc "contextless" (w: uintptr) -> ^Header {
	return cast(^Header)rawptr(w)
}

// enc_plain encodes a plain waiter pointer as a word.
enc_plain :: #force_inline proc "contextless" (p: ^Plain_Waiter) -> uintptr {
	return uintptr(rawptr(p)) | 1
}

// dec_plain decodes a plain waiter pointer from a word.
dec_plain :: #force_inline proc "contextless" (w: uintptr) -> ^Plain_Waiter {
	return cast(^Plain_Waiter)rawptr(w & ~uintptr(1))
}

// tick_ns reads a tick as nanoseconds.
tick_ns :: #force_inline proc "contextless" (t: time.Tick) -> i64 {
	return transmute(i64)t
}

// tick_from_ns builds a tick from nanoseconds.
tick_from_ns :: #force_inline proc "contextless" (ns: i64) -> time.Tick {
	return transmute(time.Tick)ns
}

// stack_of returns the task stack inside the storage union.
stack_of :: #force_inline proc "contextless" (h: ^Header) -> ^tstack.Stack {
	return &h.storage.stack
}

// has_stack_flag reports whether the header already owns a stack.
has_stack_flag :: #force_inline proc "contextless" (h: ^Header) -> bool {
	return (h.flags & HAS_STACK) != 0
}

// mark_stack_ready records stack ownership in the header.
mark_stack_ready :: #force_inline proc "contextless" (h: ^Header) {
	h.flags |= HAS_STACK
}

// want_shrink_flag reports whether the stopped task asked for its stack to be shrunk.
want_shrink_flag :: #force_inline proc "contextless" (h: ^Header) -> bool {
	return (h.flags & SHRINK_WANTED) != 0
}

// set_want_shrink records the sleep-time shrink decision in the header.
set_want_shrink :: #force_inline proc "contextless" (h: ^Header, want: bool) {
	if want {
		h.flags |= SHRINK_WANTED
	} else {
		h.flags &= ~SHRINK_WANTED
	}
}

// sleep_refused reports whether the last sleep request found no memory.
sleep_refused :: #force_inline proc "contextless" (h: ^Header) -> bool {
	return (h.flags & SLEEP_REFUSED) != 0
}

// set_sleep_refused records whether the last sleep request found no memory.
set_sleep_refused :: #force_inline proc "contextless" (h: ^Header, refused: bool) {
	if refused {
		h.flags |= SLEEP_REFUSED
	} else {
		h.flags &= ~SLEEP_REFUSED
	}
}

// since_tick returns how long has passed since a clock_now tick.
since_tick :: #force_inline proc "contextless" (t: time.Tick) -> time.Duration {
	return time.Duration(tick_ns(clock_now()) - tick_ns(t))
}

// pending_target reads the pending await target from the reused arg storage.
pending_target :: #force_inline proc "contextless" (h: ^Header) -> ^Header {
	return cast(^Header)rawptr(h.arg)
}

// set_pending_target stores the pending await target in the reused arg storage.
set_pending_target :: #force_inline proc "contextless" (h: ^Header, target: ^Header) {
	h.arg = enc_ptr(target)
}

// pending_deadline reads the pending sleep deadline from the reused arg storage.
pending_deadline :: #force_inline proc "contextless" (h: ^Header) -> time.Tick {
	return tick_from_ns(i64(h.arg))
}

// set_pending_deadline stores the pending sleep deadline in the reused arg storage.
set_pending_deadline :: #force_inline proc "contextless" (h: ^Header, deadline: time.Tick) {
	h.arg = uintptr(tick_ns(deadline))
}
