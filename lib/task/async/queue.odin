package async

import "core:sync"

// Ring_Result says where a ring push put the task.
Ring_Result :: enum {
	Ring,
	Shared,
}

// SHARED_PORTION is the most tasks a worker takes from the shared list at once. More would open more branches of a task tree at the same time and need more stacks.
SHARED_PORTION :: 8

// append_shared_locked links one task at the shared tail. The caller holds the shared lock.
append_shared_locked :: proc(h: ^Header) {
	h.link = nil
	if rt.shared_tail != nil {
		rt.shared_tail.link = h
	} else {
		rt.shared_head = h
	}
	rt.shared_tail = h
}

// push_shared_one puts one task on the shared list and counts it.
push_shared_one :: proc(h: ^Header) {
	sync.mutex_lock(&rt.shared_lock)
	append_shared_locked(h)
	// Seq_Cst count increment publishes the linked task before wake_check runs.
	sync.atomic_add_explicit(&rt.shared_count, 1, .Seq_Cst)
	sync.mutex_unlock(&rt.shared_lock)
}

// push_shared_many puts claimed ring slots and one extra task on the shared list in one lock hold.
push_shared_many :: proc(words: []uintptr, extra: ^Header) {
	sync.mutex_lock(&rt.shared_lock)
	n: i32 = i32(len(words))
	for word in words {
		append_shared_locked(dec_ptr(word))
	}
	if extra != nil {
		append_shared_locked(extra)
		n += 1
	}
	// Seq_Cst count increment publishes the linked tasks before wake_check runs.
	sync.atomic_add_explicit(&rt.shared_count, n, .Seq_Cst)
	sync.mutex_unlock(&rt.shared_lock)
}

// pop_shared_one takes the oldest shared task, or nil when the list is empty.
pop_shared_one :: proc() -> ^Header {
	sync.mutex_lock(&rt.shared_lock)
	h := rt.shared_head
	if h == nil {
		sync.mutex_unlock(&rt.shared_lock)
		return nil
	}
	rt.shared_head = h.link
	if rt.shared_head == nil {
		rt.shared_tail = nil
	}
	h.link = nil
	sync.mutex_unlock(&rt.shared_lock)
	// Seq_Cst count decrement pairs with the increment in push_shared_one.
	sync.atomic_add_explicit(&rt.shared_count, -1, .Seq_Cst)
	return h
}

// pop_shared_some takes this worker's fair part of the shared list: it returns the oldest task and puts the rest on its own ring.
pop_shared_some :: proc(w: ^Worker) -> ^Header {
	// Seq_Cst live load: every worker should find a part.
	live := max(1, sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	sync.mutex_lock(&rt.shared_lock)
	first := rt.shared_head
	if first == nil {
		sync.mutex_unlock(&rt.shared_lock)
		return nil
	}
	want := clamp(shared_count_now() / live + 1, 1, SHARED_PORTION)
	last := first
	taken: i32 = 1
	for taken < want && last.link != nil {
		last = last.link
		taken += 1
	}
	rt.shared_head = last.link
	if rt.shared_head == nil {
		rt.shared_tail = nil
	}
	last.link = nil
	// Seq_Cst count decrement pairs with the increment in push_shared_one.
	sync.atomic_add_explicit(&rt.shared_count, -taken, .Seq_Cst)
	sync.mutex_unlock(&rt.shared_lock)
	rest := first.link
	first.link = nil
	if rest == nil {
		return first
	}
	for rest != nil {
		// The next link is read first: after the push another worker may own the task.
		next := rest.link
		rest.link = nil
		_ = ring_push_owner(w, rest)
		rest = next
	}
	// Seq_Cst fence orders the ring pushes before the idle count is read.
	sync.atomic_thread_fence(.Seq_Cst)
	wake_check()
	return first
}

// shared_count_now reads the shared list count.
shared_count_now :: #force_inline proc "contextless" () -> i32 {
	// Seq_Cst load pairs with the Seq_Cst increments that publish shared tasks.
	return sync.atomic_load_explicit(&rt.shared_count, .Seq_Cst)
}

// ring_push_owner stores one task at the owner's tail, spilling half the ring when it is full.
ring_push_owner :: proc(w: ^Worker, h: ^Header) -> Ring_Result {
	// Relaxed tail load reads the owner's own index.
	tail := sync.atomic_load_explicit(&w.tail, .Relaxed)
	// Acquire head load pairs with the claims, so a claimant has read its slot before this owner reuses it.
	head := sync.atomic_load_explicit(&w.head, .Acquire)
	if tail - head >= 256 {
		ring_spill_half(w, h)
		return .Shared
	}
	// Relaxed slot store happens before the Release tail store below publishes it.
	sync.atomic_store_explicit(&w.ring[int(tail & 255)], enc_ptr(h), .Relaxed)
	// Release tail store publishes the slot to every claimant that acquires tail.
	sync.atomic_store_explicit(&w.tail, tail + 1, .Release)
	return .Ring
}

// ring_spill_half moves the oldest half of a full ring, plus the new task, to the shared list.
ring_spill_half :: proc(w: ^Worker, h: ^Header) {
	slots: [128]uintptr
	for {
		// Relaxed head load reads the oldest unclaimed slot.
		head := sync.atomic_load_explicit(&w.head, .Relaxed)
		// Acquire tail load pairs with the owner's Release tail store.
		tail := sync.atomic_load_explicit(&w.tail, .Acquire)
		n := tail - head
		if n == 0 {
			push_shared_one(h)
			return
		}
		move_n := n / 2
		if move_n == 0 {
			move_n = 1
		}
		// Relaxed slot reads collect the claimed half before the head claim below.
		for i in 0 ..< int(move_n) {
			slots[i] = sync.atomic_load_explicit(&w.ring[int((head + u64(i)) & 255)], .Relaxed)
		}
		// Acq_Rel head claim wins the half against thieves. Relaxed failure only reloads.
		if _, ok := sync.atomic_compare_exchange_strong_explicit(&w.head, head, head + move_n, .Acq_Rel, .Relaxed); ok {
			push_shared_many(slots[:int(move_n)], h)
			return
		}
	}
}

// ring_pop claims the oldest ring task for any caller, or returns nil when empty.
ring_pop :: proc(w: ^Worker) -> ^Header {
	for {
		// Acquire head load comes before the tail load, so tail is never older than head.
		head := sync.atomic_load_explicit(&w.head, .Acquire)
		// Acquire tail load pairs with the owner's Release tail store.
		tail := sync.atomic_load_explicit(&w.tail, .Acquire)
		if tail <= head {
			return nil
		}
		// Relaxed slot read collects the task before the head claim below.
		word := sync.atomic_load_explicit(&w.ring[int(head & 255)], .Relaxed)
		// Acq_Rel head claim wins this slot against other claimants. Relaxed failure retries.
		if _, ok := sync.atomic_compare_exchange_strong_explicit(&w.head, head, head + 1, .Acq_Rel, .Relaxed); ok {
			if word == 0 {
				continue
			}
			return dec_ptr(word)
		}
	}
}

// steal_half takes half of a victim ring, returns the oldest stolen task, and queues the rest.
steal_half :: proc(thief: ^Worker, victim: ^Worker) -> ^Header {
	if thief == victim {
		return nil
	}
	slots: [128]uintptr
	for _ in 0 ..< 8 {
		// Acquire head load comes before the tail load and pairs with the claims, so tail is never older than head.
		head := sync.atomic_load_explicit(&victim.head, .Acquire)
		// Acquire tail load pairs with the victim owner's Release tail store.
		tail := sync.atomic_load_explicit(&victim.tail, .Acquire)
		n := tail - head
		if n == 0 {
			return nil
		}
		move_n := (n + 1) / 2
		if move_n > 128 {
			move_n = 128
		}
		// Relaxed slot reads collect the stolen half before the head claim below.
		for i in 0 ..< int(move_n) {
			slots[i] = sync.atomic_load_explicit(&victim.ring[int((head + u64(i)) & 255)], .Relaxed)
		}
		// Acq_Rel head claim wins the half against the owner and other thieves. Relaxed failure retries.
		if _, ok := sync.atomic_compare_exchange_strong_explicit(&victim.head, head, head + move_n, .Acq_Rel, .Relaxed); ok {
			first := dec_ptr(slots[0])
			for i in 1 ..< int(move_n) {
				// The thief owns its ring, so plain owner pushes queue the stolen rest.
				_ = ring_push_owner(thief, dec_ptr(slots[i]))
			}
			return first
		}
	}
	return nil
}

// put_next puts a task in a worker's fast slot. The displaced task goes to the back of its ring.
put_next :: proc(w: ^Worker, h: ^Header) {
	// Relaxed store: only the owner writes the sequence. It is a hint for thieves, and the exchange below orders it.
	sync.atomic_store_explicit(&w.next_seq, sync.atomic_load_explicit(&w.next_seq, .Relaxed) + 1, .Relaxed)
	// Seq_Cst exchange publishes the task and is the full barrier before wake_check.
	old := sync.atomic_exchange_explicit(&w.next, enc_ptr(h), .Seq_Cst)
	if old != 0 {
		// The displaced task keeps its place at the back of the owner's ring.
		_ = ring_push_owner(w, dec_ptr(old))
	}
}

// take_next takes the fast-slot task for its owner, or returns nil when the slot is empty.
take_next :: proc(w: ^Worker) -> ^Header {
	// Seq_Cst load avoids an exchange when the slot is empty.
	word := sync.atomic_load_explicit(&w.next, .Seq_Cst)
	if word == 0 {
		return nil
	}
	// Seq_Cst exchange pairs with the Seq_Cst exchange in put_next.
	old := sync.atomic_exchange_explicit(&w.next, 0, .Seq_Cst)
	if old == 0 {
		return nil
	}
	return dec_ptr(old)
}

// steal_next_after_stable claims a fast-slot task whose sequence stayed unchanged for the searcher.
steal_next_after_stable :: proc(victim: ^Worker) -> ^Header {
	// Seq_Cst load pairs with the Seq_Cst exchange in put_next.
	word := sync.atomic_load_explicit(&victim.next, .Seq_Cst)
	if word == 0 {
		return nil
	}
	// Acq_Rel claim wins the slot against the owner. Relaxed failure means somebody else took it.
	if _, ok := sync.atomic_compare_exchange_strong_explicit(&victim.next, word, 0, .Acq_Rel, .Relaxed); ok {
		return dec_ptr(word)
	}
	return nil
}

// pick_task takes the next ready task for a worker.
pick_task :: proc(w: ^Worker) -> ^Header {
	w.tick += 1
	if w.tick % 61 == 0 {
		if shared_count_now() != 0 {
			if t := pop_shared_one(); t != nil {
				w.streak = 0
				return t
			}
		}
		// Seq_Cst earliest load gates the timer lock to turns where a deadline exists.
		if sync.atomic_load_explicit(&rt.earliest, .Seq_Cst) != 0 {
			if t := pop_due_timers(w); t != nil {
				w.streak = 0
				return t
			}
		}
	}
	if w.streak < 3 {
		if t := take_next(w); t != nil {
			w.streak += 1
			return t
		}
	}
	w.streak = 0
	if t := ring_pop(w); t != nil {
		return t
	}
	if shared_count_now() != 0 {
		if t := pop_shared_some(w); t != nil {
			w.streak = 0
			return t
		}
	}
	// Seq_Cst earliest load gates the timer lock to turns where a deadline exists.
	if sync.atomic_load_explicit(&rt.earliest, .Seq_Cst) != 0 {
		if t := pop_due_timers(w); t != nil {
			return t
		}
	}
	// The fast slot was skipped after three turns in a row. Nothing else is ready, so it goes on.
	return take_next(w)
}
