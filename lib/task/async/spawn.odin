package async

import "base:runtime"
import "core:mem"
import "core:sync"

import workpool "onaz:task/work_pool"

// Box0 holds a call with no arguments and a result.
Box0 :: struct($R: typeid) {
	hdr:    Header,
	f:      proc() -> R,
	result: R,
}

// Box0V holds a call with no arguments and no result.
Box0V :: struct {
	hdr: Header,
	f:   proc(),
}

// Box1 holds a call with one argument and a result.
Box1 :: struct($R: typeid, $A: typeid) {
	hdr:    Header,
	f:      proc(A) -> R,
	a0:     A,
	result: R,
}

// Box1V holds a call with one argument and no result.
Box1V :: struct($A: typeid) {
	hdr: Header,
	f:   proc(A),
	a0:  A,
}

// Box2 holds a call with two arguments and a result.
Box2 :: struct($R: typeid, $A: typeid, $B: typeid) {
	hdr:    Header,
	f:      proc(A, B) -> R,
	a0:     A,
	a1:     B,
	result: R,
}

// Box2V holds a call with two arguments and no result.
Box2V :: struct($A: typeid, $B: typeid) {
	hdr: Header,
	f:   proc(A, B),
	a0:  A,
	a1:  B,
}

// Box3 holds a call with three arguments and a result.
Box3 :: struct($R: typeid, $A: typeid, $B: typeid, $C: typeid) {
	hdr:    Header,
	f:      proc(A, B, C) -> R,
	a0:     A,
	a1:     B,
	a2:     C,
	result: R,
}

// Box3V holds a call with three arguments and no result.
Box3V :: struct($A: typeid, $B: typeid, $C: typeid) {
	hdr: Header,
	f:   proc(A, B, C),
	a0:  A,
	a1:  B,
	a2:  C,
}

// Box4 holds a call with four arguments and a result.
Box4 :: struct($R: typeid, $A: typeid, $B: typeid, $C: typeid, $D: typeid) {
	hdr:    Header,
	f:      proc(A, B, C, D) -> R,
	a0:     A,
	a1:     B,
	a2:     C,
	a3:     D,
	result: R,
}

// Box4V holds a call with four arguments and no result.
Box4V :: struct($A: typeid, $B: typeid, $C: typeid, $D: typeid) {
	hdr: Header,
	f:   proc(A, B, C, D),
	a0:  A,
	a1:  B,
	a2:  C,
	a3:  D,
}

// Box5 holds a call with five arguments and a result.
Box5 :: struct($R: typeid, $A: typeid, $B: typeid, $C: typeid, $D: typeid, $E: typeid) {
	hdr:    Header,
	f:      proc(A, B, C, D, E) -> R,
	a0:     A,
	a1:     B,
	a2:     C,
	a3:     D,
	a4:     E,
	result: R,
}

// Box5V holds a call with five arguments and no result.
Box5V :: struct($A: typeid, $B: typeid, $C: typeid, $D: typeid, $E: typeid) {
	hdr: Header,
	f:   proc(A, B, C, D, E),
	a0:  A,
	a1:  B,
	a2:  C,
	a3:  D,
	a4:  E,
}

// Box6 holds a call with six arguments and a result.
Box6 :: struct($R: typeid, $A: typeid, $B: typeid, $C: typeid, $D: typeid, $E: typeid, $F: typeid) {
	hdr:    Header,
	f:      proc(A, B, C, D, E, F) -> R,
	a0:     A,
	a1:     B,
	a2:     C,
	a3:     D,
	a4:     E,
	a5:     F,
	result: R,
}

// Box6V holds a call with six arguments and no result.
Box6V :: struct($A: typeid, $B: typeid, $C: typeid, $D: typeid, $E: typeid, $F: typeid) {
	hdr: Header,
	f:   proc(A, B, C, D, E, F),
	a0:  A,
	a1:  B,
	a2:  C,
	a3:  D,
	a4:  E,
	a5:  F,
}

// init_header fills the shared fields of a fresh, not yet zeroed box.
init_header :: proc(h: ^Header, ctx: runtime.Context) {
	// Relaxed word store: nobody else sees the box before it is queued.
	sync.atomic_store_explicit(&h.word, WORD_NONE, .Relaxed)
	h.ctx = ctx
	h.pending = .None
	h.flags = 0
	h.link = nil
	h.arg = 0
}

// submit_light queues a light box. Its stack is taken at the first run, not here.
submit_light :: proc(h: ^Header) -> bool {
	if !ensure_started() {
		return false
	}
	if w := current_worker(); w != nil {
		// Release started store pairs with stop sum reads and comes before the exchange that publishes the task. Only this worker writes it.
		sync.atomic_store_explicit(&w.started, sync.atomic_load_explicit(&w.started, .Relaxed) + 1, .Release)
		put_next(w, h)
	} else {
		// Seq_Cst ext_started increment pairs with stop sum reads and happens before the Seq_Cst shared count.
		sync.atomic_add_explicit(&rt.ext_started, 1, .Seq_Cst)
		push_shared_one(h)
	}
	wake_check()
	return true
}

// submit_thread puts a thread box on the blocking pool. It returns false when the pool refuses it.
submit_thread :: proc(h: ^Header) -> bool {
	if !ensure_started() {
		return false
	}
	h.storage.pool = workpool.Work{run = thread_run, data = rawptr(h)}
	w := current_worker()
	if w != nil {
		// Seq_Cst started increment pairs with stop sum reads and happens before the pool lock that publishes work.
		sync.atomic_add_explicit(&w.started, 1, .Seq_Cst)
	} else {
		// Seq_Cst ext_started increment pairs with stop sum reads and happens before the pool lock that publishes work.
		sync.atomic_add_explicit(&rt.ext_started, 1, .Seq_Cst)
	}
	work := &h.storage.pool
	if e := workpool.pool_submit(&rt.pool, work); e != .None {
		if w != nil {
			// Seq_Cst started rollback pairs with the increment above. No finisher can exist: work was never queued.
			sync.atomic_sub_explicit(&w.started, 1, .Seq_Cst)
		} else {
			// Seq_Cst ext_started rollback pairs with the increment above. No finisher can exist: work was never queued.
			sync.atomic_sub_explicit(&rt.ext_started, 1, .Seq_Cst)
		}
		return false
	}
	return true
}

// run_inline_box runs a box in the caller, with the task context and a local temporary allocator.
run_inline_box :: proc(h: ^Header) {
	saved := context
	ctx := h.ctx
	local: Temp_Local = {alloc = ctx.allocator}
	ctx.temp_allocator = temp_allocator_for(&local)
	context = ctx
	h.run(h)
	context = saved
	destroy_temp_local(&local)
}

// free_inline_box frees a box that was never submitted.
free_inline_box :: proc(h: ^Header) {
	free_box(h)
}

// try_detach starts a light task that nobody awaits. Unlike async it never runs f in the caller:
// without memory or a runtime it returns false. It is for event loops, which must not wait.
@(require_results)
try_detach :: proc(f: proc(data: rawptr), data: rawptr) -> bool {
	raw := alloc_box(size_of(Box1V(rawptr)), align_of(Box1V(rawptr)), context.allocator)
	if raw == nil {
		return false
	}
	box := cast(^Box1V(rawptr))raw
	box.f = f
	box.a0 = data
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box1V(rawptr))rec
		b.f(b.a0)
	}
	init_header(&box.hdr, context)
	// Relaxed word store: nobody else sees the box before it is queued. The finisher frees a detached box.
	sync.atomic_store_explicit(&box.hdr.word, WORD_DETACHED, .Relaxed)
	if !submit_light(&box.hdr) {
		free_box(&box.hdr)
		return false
	}
	return true
}

// alloc_box allocates a box of a type without zeroing it. It returns nil when the allocator fails.
alloc_box :: proc(size: int, alignment: int, allocator: mem.Allocator) -> rawptr {
	raw, e := mem.alloc_bytes_non_zeroed(size, alignment, allocator)
	if e != nil {
		return nil
	}
	return rawptr(raw_data(raw))
}

// async starts a light task. It is a procedure group for 0 to 6 arguments, with and without a result.
async :: proc {
	async_0,
	async_0v,
	async_1,
	async_1v,
	async_2,
	async_2v,
	async_3,
	async_3v,
	async_4,
	async_4v,
	async_5,
	async_5v,
	async_6,
	async_6v,
}

// thread starts a blocking task on the thread pool. It is a procedure group for 0 to 6 arguments, with and without a result.
thread :: proc {
	thread_0,
	thread_0v,
	thread_1,
	thread_1v,
	thread_2,
	thread_2v,
	thread_3,
	thread_3v,
	thread_4,
	thread_4v,
	thread_5,
	thread_5v,
	thread_6,
	thread_6v,
}
