package async

import "core:sync"
import thr "core:thread"
import "core:time"

import tstack "onaz:task/stack"

// IDLE_WARM_STACKS is how many stacks keep their memory while workers are idle.
IDLE_WARM_STACKS :: 64

// SEARCH_PAUSE is the time between two looks of a searching worker. Looking more often slows the busy workers down.
SEARCH_PAUSE :: 2 * time.Microsecond

// Search_Spot remembers one fast slot a searcher is watching for stability.
Search_Spot :: struct {
	victim: int,
	seq:    u64,
	since:  time.Tick,
	valid:  bool,
}

// wake_check starts one helper when a slot is free and nobody is searching.
wake_check :: proc() {
	// Seq_Cst free_slots load pairs with Seq_Cst park increments, closing the park race.
	if sync.atomic_load_explicit(&rt.free_slots, .Seq_Cst) == 0 {
		return
	}
	// Seq_Cst searching load pairs with the Seq_Cst claim in wake_one.
	if sync.atomic_load_explicit(&rt.searching, .Seq_Cst) != 0 {
		return
	}
	wake_one()
}

// unpark wakes one parked worker as a non-searcher. A running worker ignores it and rechecks before parking.
unpark :: proc(w: ^Worker) {
	if w == nil {
		return
	}
	// Seq_Cst park claim pairs with the Seq_Cst park announcement in park_worker.
	if _, ok := sync.atomic_compare_exchange_strong_explicit(&w.park, 1, 3, .Seq_Cst, .Seq_Cst); ok {
		// Seq_Cst free_slots decrement pairs with the increment in park_worker.
		sync.atomic_add_explicit(&rt.free_slots, -1, .Seq_Cst)
		sync.futex_signal(&w.park)
	}
}

// stop_searching ends this worker's searcher role and wakes a helper when it was the last searcher.
stop_searching :: proc(w: ^Worker) {
	if !w.searching {
		return
	}
	w.searching = false
	// Seq_Cst searching decrement pairs with Seq_Cst claims in wake_one and search.
	old := sync.atomic_add_explicit(&rt.searching, -1, .Seq_Cst)
	if old == 1 {
		wake_check()
	}
}

// wake_one claims the single searcher slot, then unparks a worker or creates one.
wake_one :: proc() {
	// Seq_Cst searching claim serializes wake attempts. The count itself represents the new searcher.
	if _, ok := sync.atomic_compare_exchange_strong_explicit(&rt.searching, 0, 1, .Seq_Cst, .Seq_Cst); !ok {
		return
	}
	// Seq_Cst live load bounds the parked-worker scan.
	live := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	if live > 0 {
		// The starting thread is asked last: it leaves the loop as soon as its own wait is over.
		for k in 1 ..= live {
			cand := rt.workers[k % live]
			// Seq_Cst park claim pairs with the Seq_Cst park announcement in park_worker.
			if _, ok := sync.atomic_compare_exchange_strong_explicit(&cand.park, 1, 2, .Seq_Cst, .Seq_Cst); ok {
				// Seq_Cst free_slots decrement pairs with the increment in park_worker.
				sync.atomic_add_explicit(&rt.free_slots, -1, .Seq_Cst)
				sync.futex_signal(&cand.park)
				return
			}
		}
	}
	if create_extra_worker() {
		return
	}
	// Seq_Cst searching decrement rolls back the claim when no helper could start.
	sync.atomic_add_explicit(&rt.searching, -1, .Seq_Cst)
}

// create_extra_worker claims a fresh worker slot and starts its thread. The caller holds the searching claim.
create_extra_worker :: proc() -> bool {
	sync.mutex_lock(&lifecycle_lock)
	// Seq_Cst stopping load under the lock pairs with the store in stop.
	if sync.atomic_load_explicit(&rt.stopping, .Seq_Cst) != 0 {
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	// Seq_Cst state load under the lock pairs with the teardown store in stop.
	if sync.atomic_load_explicit(&rt.state, .Seq_Cst) != STATE_RUNNING {
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	// Seq_Cst next_slot claim reserves one worker id for this creation.
	id := sync.atomic_add_explicit(&rt.next_slot, 1, .Seq_Cst)
	if id < 0 || int(id) >= rt.max_workers {
		// Seq_Cst next_slot rollback pairs with the claim above.
		sync.atomic_add_explicit(&rt.next_slot, -1, .Seq_Cst)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	claimed_free := false
	for {
		// Seq_Cst free_slots load reads the slot count before reserving one.
		free_now := sync.atomic_load_explicit(&rt.free_slots, .Seq_Cst)
		if free_now <= 0 {
			break
		}
		// Seq_Cst free_slots claim reserves the new worker slot. Relaxed failure reloads.
		if _, ok := sync.atomic_compare_exchange_strong_explicit(&rt.free_slots, free_now, free_now - 1, .Seq_Cst, .Relaxed); ok {
			claimed_free = true
			break
		}
	}
	if !claimed_free {
		// Seq_Cst next_slot rollback pairs with the claim above.
		sync.atomic_add_explicit(&rt.next_slot, -1, .Seq_Cst)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	// Seq_Cst live_workers increment publishes the slot before its thread starts.
	sync.atomic_add_explicit(&rt.live_workers, 1, .Seq_Cst)
	w := rt.workers[int(id)]
	w.searching = true
	saved := context
	context.allocator = rt.allocator
	t := thr.create(worker_thread_entry)
	context = saved
	if t == nil {
		// Seq_Cst live_workers rollback pairs with the increment above.
		sync.atomic_add_explicit(&rt.live_workers, -1, .Seq_Cst)
		// Seq_Cst free_slots rollback pairs with the claim above.
		sync.atomic_add_explicit(&rt.free_slots, 1, .Seq_Cst)
		// Seq_Cst next_slot rollback pairs with the claim above.
		sync.atomic_add_explicit(&rt.next_slot, -1, .Seq_Cst)
		sync.mutex_unlock(&lifecycle_lock)
		return false
	}
	t.data = rawptr(w)
	rt.thread_handles[int(id)] = t
	thr.start(t)
	sync.mutex_unlock(&lifecycle_lock)
	return true
}

// counts_equal reads ended first, then started, for the stop condition.
counts_equal :: proc() -> bool {
	// Seq_Cst ext_ended load is read first, as the stop condition requires.
	ended := sync.atomic_load_explicit(&rt.ext_ended, .Seq_Cst)
	// Seq_Cst live load bounds the worker sum.
	live := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	for i in 0 ..< live {
		// Seq_Cst ended load reads one worker's finished count.
		ended += sync.atomic_load_explicit(&rt.workers[i].ended, .Seq_Cst)
	}
	// Seq_Cst ext_started load is read second, as the stop condition requires.
	started := sync.atomic_load_explicit(&rt.ext_started, .Seq_Cst)
	live2 := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	for i in 0 ..< live2 {
		// Seq_Cst started load reads one worker's spawned count.
		started += sync.atomic_load_explicit(&rt.workers[i].started, .Seq_Cst)
	}
	return ended == started
}

// end_reached reports the loop end condition for its mode.
end_reached :: proc(mode: Loop_Mode, target: ^Header, deadline: time.Tick) -> bool {
	switch mode {
	case .Extra:
		// Seq_Cst stopping load pairs with the store in stop. Extra workers and the stopping starting thread drain until every task ended.
		return sync.atomic_load_explicit(&rt.stopping, .Seq_Cst) != 0 && counts_equal()
	case .Await_Main:
		// Seq_Cst target word load is the one completion check for the starting thread.
		return sync.atomic_load_explicit(&target.word, .Seq_Cst) == WORD_DONE
	case .Sleep_Main:
		return tick_ns(clock_now()) >= tick_ns(deadline)
	}
	return false
}

// relax_until spins until a tick, keeping the cache lines of busy workers quiet, and returns the time it read last.
relax_until :: proc(t: time.Tick) -> time.Tick {
	for {
		now := clock_now()
		if tick_ns(now) >= tick_ns(t) {
			return now
		}
		sync.cpu_relax()
	}
}

// search steals work for up to 20 microseconds, then returns nil so the caller can park.
search :: proc(w: ^Worker, mode: Loop_Mode, target: ^Header, deadline: time.Tick) -> ^Header {
	if end_reached(mode, target, deadline) {
		return nil
	}
	// Seq_Cst live load: a lone worker has nobody to steal from, and it looks at the rest again before it parks.
	if sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst) == 1 {
		return nil
	}
	if !w.searching {
		// Seq_Cst free_slots load derives how many workers are running.
		free_now := sync.atomic_load_explicit(&rt.free_slots, .Seq_Cst)
		running := rt.max_workers - int(free_now)
		// Seq_Cst searching load gates becoming a searcher to at most half the runners.
		sc := sync.atomic_load_explicit(&rt.searching, .Seq_Cst)
		if running <= 0 || 2*int(sc) >= running {
			return nil
		}
		// Seq_Cst searching increment claims this worker as a searcher.
		sync.atomic_add_explicit(&rt.searching, 1, .Seq_Cst)
		w.searching = true
	}
	// Seq_Cst live load bounds the victim scan.
	live := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	if live <= 0 {
		return nil
	}
	spots: [16]Search_Spot
	spot_next := 0
	started := clock_now()
	limit := time.tick_add(started, 20 * time.Microsecond)
	start_victim := int((tick_ns(started) / 1000 + i64(w.id * 7919)) % i64(live))
	if start_victim < 0 {
		start_victim = -start_victim
	}
	round_tick := started
	for {
		// The pause comes first: a look at a worker that is in the middle of small tasks only slows it down.
		round_tick = relax_until(time.tick_add(round_tick, SEARCH_PAUSE))
		if tick_ns(round_tick) >= tick_ns(limit) {
			break
		}
		if end_reached(mode, target, deadline) {
			return nil
		}
		if shared_count_now() != 0 {
			if t := pop_shared_one(); t != nil {
				return t
			}
		}
		// Seq_Cst earliest load gates the timer lock to rounds with a deadline.
		if sync.atomic_load_explicit(&rt.earliest, .Seq_Cst) != 0 {
			if t := pop_due_timers(w); t != nil {
				return t
			}
		}
		for k in 0 ..< live {
			vid := (start_victim + k) % live
			if vid == w.id {
				continue
			}
			v := rt.workers[vid]
			if t := steal_half(w, v); t != nil {
				return t
			}
			// Seq_Cst next load pairs with the Seq_Cst exchange in put_next.
			nw := sync.atomic_load_explicit(&v.next, .Seq_Cst)
			if nw == 0 {
				continue
			}
			// Seq_Cst next_seq load pairs with the increment in put_next.
			seq := sync.atomic_load_explicit(&v.next_seq, .Seq_Cst)
			found := -1
			for sidx in 0 ..< len(spots) {
				if spots[sidx].valid && spots[sidx].victim == vid {
					found = sidx
					break
				}
			}
			if found >= 0 {
				spot := spots[found]
				if spot.seq != seq {
					spots[found].seq = seq
					spots[found].since = round_tick
				} else if tick_ns(round_tick) - tick_ns(spot.since) >= i64(3 * time.Microsecond) {
					if t := steal_next_after_stable(v); t != nil {
						return t
					}
				}
			} else {
				spots[spot_next] = Search_Spot{victim = vid, seq = seq, since = round_tick, valid = true}
				spot_next = (spot_next + 1) % len(spots)
			}
		}
	}
	return nil
}

// has_work_or_end scans every source once after a park announcement.
has_work_or_end :: proc(w: ^Worker, mode: Loop_Mode, target: ^Header, deadline: time.Tick) -> bool {
	_ = w
	if end_reached(mode, target, deadline) {
		return true
	}
	if shared_count_now() != 0 {
		return true
	}
	// Seq_Cst earliest load pairs with Seq_Cst earliest stores under the timer lock.
	earliest := sync.atomic_load_explicit(&rt.earliest, .Seq_Cst)
	if earliest != 0 && tick_ns(clock_now()) >= earliest {
		return true
	}
	// Seq_Cst live load bounds the full scan.
	live := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	for i in 0 ..< live {
		cand := rt.workers[i]
		// Seq_Cst next load pairs with the Seq_Cst exchange in put_next.
		if sync.atomic_load_explicit(&cand.next, .Seq_Cst) != 0 {
			return true
		}
		// Seq_Cst tail load pairs with the owner's Release tail store.
		tail := sync.atomic_load_explicit(&cand.tail, .Seq_Cst)
		// Seq_Cst head load pairs with Acq_Rel head claims.
		head := sync.atomic_load_explicit(&cand.head, .Seq_Cst)
		if tail > head {
			return true
		}
	}
	return false
}

// park_self_wake converts a parked announcement back to running, releasing the timer role when held.
park_self_wake :: proc(w: ^Worker, role: bool) {
	// Seq_Cst park claim converts this worker's own announcement back to running.
	if _, ok := sync.atomic_compare_exchange_strong_explicit(&w.park, 1, 0, .Seq_Cst, .Seq_Cst); ok {
		// Seq_Cst free_slots decrement pairs with the increment in park_worker.
		sync.atomic_add_explicit(&rt.free_slots, -1, .Seq_Cst)
	} else {
		// Seq_Cst park load reads the waker's claim after the lost self claim.
		cur := sync.atomic_load_explicit(&w.park, .Seq_Cst)
		if cur == 2 {
			w.searching = true
		}
		if cur == 2 || cur == 3 {
			// Seq_Cst park store clears the waker claim this worker consumed.
			sync.atomic_store_explicit(&w.park, 0, .Seq_Cst)
		}
	}
	if role {
		_ = release_timer_role(w)
	}
}

// park_finish_wake settles a futex wake or timeout and releases the timer role when held.
park_finish_wake :: proc(w: ^Worker, role: bool) {
	// Seq_Cst park load reads the claim that ended a futex wait.
	cur := sync.atomic_load_explicit(&w.park, .Seq_Cst)
	if cur == 2 {
		w.searching = true
		// Seq_Cst park store clears the searcher wake claim this worker consumed.
		sync.atomic_store_explicit(&w.park, 0, .Seq_Cst)
	} else if cur == 3 {
		// Seq_Cst park store clears the targeted wake claim this worker consumed.
		sync.atomic_store_explicit(&w.park, 0, .Seq_Cst)
	} else if _, ok := sync.atomic_compare_exchange_strong_explicit(&w.park, 1, 0, .Seq_Cst, .Seq_Cst); ok {
		// Seq_Cst free_slots decrement pairs with the increment in park_worker.
		sync.atomic_add_explicit(&rt.free_slots, -1, .Seq_Cst)
	} else {
		// Seq_Cst park load rereads the claim that beat the timeout claim.
		cur2 := sync.atomic_load_explicit(&w.park, .Seq_Cst)
		if cur2 == 2 {
			w.searching = true
		}
		if cur2 == 2 || cur2 == 3 {
			// Seq_Cst park store clears the waker claim this worker consumed.
			sync.atomic_store_explicit(&w.park, 0, .Seq_Cst)
		}
	}
	if role {
		_ = release_timer_role(w)
	}
}

// flush_idle_worker gives this worker's stacks to the pool after one long idle park, and the idle memory of the pool to the system.
flush_idle_worker :: proc(w: ^Worker) {
	w.idle_flushed = true
	if w.has_warm {
		warm := w.warm
		// Releasing puts the warm stack in this thread's cache. The flush below moves it to the pool.
		tstack.stack_release(&rt.stacks, &warm)
		w.has_warm = false
	}
	tstack.pool_flush()
	// Every worker trims after its own flush, so the last one finds the stacks of all of them.
	tstack.pool_trim(&rt.stacks, IDLE_WARM_STACKS)
}

// park_worker announces free, rechecks everything, then waits on the futex.
park_worker :: proc(w: ^Worker, mode: Loop_Mode, target: ^Header, deadline: time.Tick) {
	// Seq_Cst park store announces parked to wake_one and unpark.
	sync.atomic_store_explicit(&w.park, 1, .Seq_Cst)
	// Seq_Cst free_slots increment pairs with waker and self decrements.
	sync.atomic_add_explicit(&rt.free_slots, 1, .Seq_Cst)
	if w.searching {
		w.searching = false
		// Seq_Cst searching decrement pairs with claims in wake_one and search.
		sync.atomic_add_explicit(&rt.searching, -1, .Seq_Cst)
	}
	if has_work_or_end(w, mode, target, deadline) {
		park_self_wake(w, false)
		return
	}
	if mode == .Await_Main {
		// Seq_Cst target word load checks for an owner claim from an earlier park.
		cur := sync.atomic_load_explicit(&target.word, .Seq_Cst)
		claimed := cur == WORD_OWNER
		if cur == WORD_NONE {
			// Seq_Cst word claim pairs with the finisher's Seq_Cst exchange to DONE.
			_, claimed = sync.atomic_compare_exchange_strong_explicit(&target.word, 0, WORD_OWNER, .Seq_Cst, .Seq_Cst)
		}
		if !claimed {
			park_self_wake(w, false)
			return
		}
	}
	role := false
	// Seq_Cst earliest load tests whether timers exist before claiming the role.
	if sync.atomic_load_explicit(&rt.earliest, .Seq_Cst) != 0 {
		// Seq_Cst timer_worker claim pairs with release_timer_role.
		if _, ok := sync.atomic_compare_exchange_strong_explicit(&rt.timer_worker, -1, i64(w.id), .Seq_Cst, .Seq_Cst); ok {
			role = true
		}
	}
	now := clock_now()
	timeout_inf := true
	timeout: time.Duration
	if role {
		// Seq_Cst earliest load bounds this wait by the heap root.
		earliest := sync.atomic_load_explicit(&rt.earliest, .Seq_Cst)
		if earliest == 0 || earliest <= tick_ns(now) {
			park_self_wake(w, true)
			return
		}
		timeout = time.Duration(earliest - tick_ns(now))
		timeout_inf = false
	}
	if mode == .Sleep_Main {
		own := tick_ns(deadline) - tick_ns(now)
		if own <= 0 {
			park_self_wake(w, role)
			return
		}
		if timeout_inf || time.Duration(own) < timeout {
			timeout = time.Duration(own)
			timeout_inf = false
		}
	}
	// The first park of an idle spell lasts at most 100 ms, unless a timer or this wait ends it sooner.
	idle_capped := false
	if !w.idle_flushed && (timeout_inf || timeout > 100 * time.Millisecond) {
		timeout = 100 * time.Millisecond
		timeout_inf = false
		idle_capped = true
	}
	// Relaxed park_count increment counts this wait. Only the owner writes it; idle tests read it.
	sync.atomic_add_explicit(&w.park_count, 1, .Relaxed)
	woke := true
	if timeout_inf {
		sync.futex_wait(&w.park, 1)
	} else {
		woke = sync.futex_wait_with_timeout(&w.park, 1, timeout)
	}
	park_finish_wake(w, role)
	if idle_capped && !woke {
		flush_idle_worker(w)
	} else {
		// Work or a timer ended this park, so the next idle time gives memory back again.
		w.idle_flushed = false
	}
}
