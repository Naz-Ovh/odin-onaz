package async

import "core:sync"
import "core:time"

// timer_less orders heap entries by deadline, then by insertion sequence.
timer_less :: #force_inline proc "contextless" (a: Timer_Entry, b: Timer_Entry) -> bool {
	an := tick_ns(a.deadline)
	bn := tick_ns(b.deadline)
	if an != bn {
		return an < bn
	}
	return a.seq < b.seq
}

// sift_up_timer moves one heap entry toward the root. The caller holds the timer lock.
sift_up_timer :: proc(idx_in: int) {
	idx := idx_in
	entry := rt.timer_heap[idx]
	for idx > 0 {
		parent := (idx - 1) / 4
		if !timer_less(entry, rt.timer_heap[parent]) {
			break
		}
		rt.timer_heap[idx] = rt.timer_heap[parent]
		idx = parent
	}
	rt.timer_heap[idx] = entry
}

// sift_down_timer moves one heap entry toward the leaves. The caller holds the timer lock.
sift_down_timer :: proc(idx_in: int) {
	idx := idx_in
	entry := rt.timer_heap[idx]
	n := len(rt.timer_heap)
	for {
		child := idx*4 + 1
		if child >= n {
			break
		}
		smallest := child
		hi := child + 4
		if hi > n {
			hi = n
		}
		for j in child + 1 ..< hi {
			if timer_less(rt.timer_heap[j], rt.timer_heap[smallest]) {
				smallest = j
			}
		}
		if !timer_less(rt.timer_heap[smallest], entry) {
			break
		}
		rt.timer_heap[idx] = rt.timer_heap[smallest]
		idx = smallest
	}
	rt.timer_heap[idx] = entry
}

// pop_timer_root_locked removes the earliest heap entry. The caller holds the timer lock.
pop_timer_root_locked :: proc() -> Timer_Entry {
	root := rt.timer_heap[0]
	last := pop(&rt.timer_heap)
	if len(rt.timer_heap) > 0 {
		rt.timer_heap[0] = last
		sift_down_timer(0)
	}
	return root
}

// wake_earlier_timer wakes the timer worker for a new earliest deadline, or runs a normal wake check.
wake_earlier_timer :: proc() {
	// Seq_Cst timer_worker load pairs with the Seq_Cst claim and release of the role.
	tw := sync.atomic_load_explicit(&rt.timer_worker, .Seq_Cst)
	if tw >= 0 {
		// Seq_Cst live load bounds the role id before it indexes the worker table.
		live := sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst)
		if tw < i64(live) {
			unpark(rt.workers[int(tw)])
			return
		}
	}
	wake_check()
}

// release_timer_role gives the timer role back when this worker holds it.
release_timer_role :: proc(w: ^Worker) -> bool {
	// Seq_Cst claim release pairs with the Seq_Cst claim in park_worker.
	_, ok := sync.atomic_compare_exchange_strong_explicit(&rt.timer_worker, i64(w.id), -1, .Seq_Cst, .Seq_Cst)
	return ok
}

// insert_timer puts one sleeping task in the 4-ary heap and publishes the new earliest deadline.
insert_timer :: proc(h: ^Header, deadline: time.Tick) -> bool {
	sync.mutex_lock(&rt.timer_lock)
	entry := Timer_Entry{deadline = deadline, task = h, seq = rt.timer_seq}
	rt.timer_seq += 1
	_, aerr := append(&rt.timer_heap, entry)
	if aerr != nil {
		sync.mutex_unlock(&rt.timer_lock)
		return false
	}
	sift_up_timer(len(rt.timer_heap) - 1)
	new_earliest := tick_ns(rt.timer_heap[0].deadline)
	// Seq_Cst earliest load reads the bound insert_timer compares against.
	old_earliest := sync.atomic_load_explicit(&rt.earliest, .Seq_Cst)
	// Seq_Cst earliest store publishes the heap root before any wake runs.
	sync.atomic_store_explicit(&rt.earliest, new_earliest, .Seq_Cst)
	sync.mutex_unlock(&rt.timer_lock)
	if old_earliest == 0 || new_earliest < old_earliest {
		wake_earlier_timer()
	}
	return true
}

// pop_due_timers returns the first due task in a portion of at most 64 and queues the rest of that portion.
pop_due_timers :: proc(w: ^Worker) -> ^Header {
	// Seq_Cst earliest load keeps the timer lock out of turns with no deadlines.
	bound := sync.atomic_load_explicit(&rt.earliest, .Seq_Cst)
	if bound == 0 {
		return nil
	}
	now := tick_ns(clock_now())
	if now < bound {
		return nil
	}
	sync.mutex_lock(&rt.timer_lock)
	if len(rt.timer_heap) == 0 {
		// Seq_Cst earliest store clears a bound that another pop already drained.
		sync.atomic_store_explicit(&rt.earliest, 0, .Seq_Cst)
		sync.mutex_unlock(&rt.timer_lock)
		return nil
	}
	if tick_ns(rt.timer_heap[0].deadline) > now {
		// Seq_Cst earliest store republishes the authoritative heap root.
		sync.atomic_store_explicit(&rt.earliest, tick_ns(rt.timer_heap[0].deadline), .Seq_Cst)
		sync.mutex_unlock(&rt.timer_lock)
		return nil
	}
	first: ^Header
	queued := false
	more_due := false
	popped := 0
	for popped < 64 && len(rt.timer_heap) > 0 && tick_ns(rt.timer_heap[0].deadline) <= now {
		entry := pop_timer_root_locked()
		popped += 1
		if first == nil {
			first = entry.task
		} else {
			// Due tasks beyond the first wait at the back of this worker's ring.
			_ = ring_push_owner(w, entry.task)
			queued = true
		}
	}
	if len(rt.timer_heap) > 0 {
		next_deadline := tick_ns(rt.timer_heap[0].deadline)
		// Seq_Cst earliest store publishes the next deadline before the lock is released.
		sync.atomic_store_explicit(&rt.earliest, next_deadline, .Seq_Cst)
		more_due = next_deadline <= now
	} else {
		// Seq_Cst earliest store with zero says no deadline is set.
		sync.atomic_store_explicit(&rt.earliest, 0, .Seq_Cst)
	}
	sync.mutex_unlock(&rt.timer_lock)
	if more_due || queued {
		// Seq_Cst fence orders the ring pushes before the idle count is read.
		sync.atomic_thread_fence(.Seq_Cst)
		wake_check()
	}
	return first
}
