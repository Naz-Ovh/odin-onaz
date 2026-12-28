package async

import "core:sync"
import "core:time"

import tstack "onaz:task/stack"

// encode_shrink_slot encodes a worker id and a batch slot index. Zero stays reserved for none.
encode_shrink_slot :: #force_inline proc "contextless" (worker_id: int, idx: int) -> u16 {
	return u16(worker_id * SHRINK_BATCH + idx + 1)
}

// decode_shrink_slot splits an encoded shrink slot back into worker id and index.
decode_shrink_slot :: #force_inline proc "contextless" (encoded: u16) -> (worker_id: int, idx: int) {
	v := int(encoded - 1)
	return v / SHRINK_BATCH, v % SHRINK_BATCH
}

// The three procedures that run_task and worker_loop call are not inlined, so tasks that never sleep do not pay for them.

// flush_shrink_batch claims every collected stack, shrinks them in one call, then marks each done.
flush_shrink_batch :: #force_no_inline proc(w: ^Worker) {
	if w.shrink_n <= 0 {
		return
	}
	claimed: [SHRINK_BATCH]^Header
	stacks: [SHRINK_BATCH]^tstack.Stack
	n := 0
	for idx in 0 ..< w.shrink_n {
		// Seq_Cst exchange claims the slot against a runner exchange. Nil means a runner has the task.
		got := sync.atomic_exchange_explicit(&w.shrink_slots[idx], 0, .Seq_Cst)
		if got == 0 {
			continue
		}
		h := dec_ptr(got)
		claimed[n] = h
		stacks[n] = stack_of(h)
		n += 1
	}
	w.shrink_n = 0
	if n == 0 {
		return
	}
	tstack.stack_shrink_many(&rt.stacks, stacks[:n])
	for idx in 0 ..< n {
		// Release shrink_done store: it is the last touch of this header, and it publishes the shrunk stack.
		sync.atomic_store_explicit(&claimed[idx].shrink_done, 1, .Release)
	}
}

// buffer_sleep_task records one sleeping task in this worker's batch, then inserts its timer.
buffer_sleep_task :: #force_no_inline proc(w: ^Worker, h: ^Header, deadline: time.Tick) -> bool {
	if w.shrink_n >= SHRINK_BATCH {
		flush_shrink_batch(w)
	}
	idx := w.shrink_n
	// Seq_Cst shrink_done store clears the last episode before any other worker can see this one.
	sync.atomic_store_explicit(&h.shrink_done, 0, .Seq_Cst)
	// Seq_Cst shrink_slot store publishes the owner and slot before the slot store below.
	sync.atomic_store_explicit(&h.shrink_slot, encode_shrink_slot(w.id, idx), .Seq_Cst)
	// Release slot store publishes the header to the flush and to a runner that resolves this task.
	sync.atomic_store_explicit(&w.shrink_slots[idx], enc_ptr(h), .Release)
	w.shrink_n += 1
	if !insert_timer(h, deadline) {
		// Seq_Cst exchange takes the slot back first, so no flush can claim a task that runs from the ring.
		_ = sync.atomic_exchange_explicit(&w.shrink_slots[idx], 0, .Seq_Cst)
		// Seq_Cst shrink_slot store clears the taken-back claim before the task is queued again.
		sync.atomic_store_explicit(&h.shrink_slot, 0, .Seq_Cst)
		set_want_shrink(h, false)
		w.shrink_n = idx
		return false
	}
	if w.shrink_n >= SHRINK_BATCH {
		flush_shrink_batch(w)
	}
	return true
}

// wait_shrink_done spins briefly, then yields, until the flush marks this header done.
wait_shrink_done :: proc(h: ^Header) {
	spins := 0
	for {
		// Acquire shrink_done load pairs with the Release done store that frees the header for its runner.
		if sync.atomic_load_explicit(&h.shrink_done, .Acquire) != 0 {
			return
		}
		if spins < 64 {
			sync.cpu_relax()
			spins += 1
		} else {
			sched_yield_os()
		}
	}
}

// resolve_shrink_task makes the stack of a woken task ready to run. It returns false when there is no memory to restore it; the caller tries again later.
resolve_shrink_task :: #force_no_inline proc(h: ^Header) -> bool {
	// Relaxed load: the timer lock already ordered the stores of buffer_sleep_task before this wake-up.
	if encoded := sync.atomic_load_explicit(&h.shrink_slot, .Relaxed); encoded != 0 {
		worker_id, idx := decode_shrink_slot(encoded)
		slot := &rt.workers[worker_id].shrink_slots[idx]
		// Seq_Cst claim competes with the flush exchange. The slot may hold another task by now, so only this header is taken out.
		if _, untouched := sync.atomic_compare_exchange_strong_explicit(slot, enc_ptr(h), 0, .Seq_Cst, .Relaxed); !untouched {
			wait_shrink_done(h)
		}
		// Relaxed store: only the worker that runs this task looks at it from here on.
		sync.atomic_store_explicit(&h.shrink_slot, 0, .Relaxed)
	}
	if tstack.stack_restore(&rt.stacks, stack_of(h)) != .None {
		return false
	}
	set_want_shrink(h, false)
	return true
}
