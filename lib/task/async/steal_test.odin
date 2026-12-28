package async

import "core:sync"
import "core:testing"
import "core:time"

@(private = "file")
Stuck_State :: struct {
	release: int,
	hits:    int,
}

@(private = "file")
stuck_child :: proc(s: ^Stuck_State) {
	for _ in 0 ..< 20 {
		yield()
	}
	_ = sync.atomic_add(&s.hits, 1)
}

@(private = "file")
stuck_parent :: proc(s: ^Stuck_State) {
	for _ in 0 ..< 20 {
		detach(async(stuck_child, s))
	}
	for sync.atomic_load(&s.release) == 0 {
	}
}

@(private = "file")
releaser :: proc(s: ^Stuck_State) {
	time.sleep(300 * time.Millisecond)
	sync.atomic_store(&s.release, 1)
}

@(private = "file")
Worker_Counts :: struct {
	counts: [16]int,
}

@(private = "file")
busy_task :: proc(s: ^Worker_Counts) {
	if w := current_worker(); w != nil && w.id >= 0 && w.id < len(s.counts) {
		_ = sync.atomic_add(&s.counts[w.id], 1)
	}
	started_at := time.tick_now()
	for time.tick_since(started_at) < time.Millisecond {
	}
}

test_stuck_task_stealing_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 4}))
	state: Stuck_State
	started_at := time.tick_now()
	release_task := thread(releaser, &state)
	stuck := async(stuck_parent, &state)
	await(stuck)
	await(release_task)
	elapsed := time.tick_since(started_at)
	testing.expectf(t, elapsed < 5 * time.Second, "stuck task test took %v", elapsed)
	testing.expect_value(t, sync.atomic_load(&state.hits), 20)
}

@(test)
test_stuck_task_stealing :: proc(t: ^testing.T) {
	serial_run(t, test_stuck_task_stealing_body)
}

test_stealing_all_workers_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 8}))
	state: Worker_Counts
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	for _ in 0 ..< 2000 {
		_ = append(&handles, async(busy_task, &state))
	}
	for h in handles {
		await(h)
	}
	used_count := 0
	for i in 0 ..< len(state.counts) {
		if sync.atomic_load(&state.counts[i]) > 0 {
			used_count += 1
		}
	}
	testing.expect(t, used_count >= 6)
}

@(test)
test_stealing_all_workers :: proc(t: ^testing.T) {
	serial_run(t, test_stealing_all_workers_body)
}

// test_steal_ring_first checks that stealing a ring preserves the victim's fast-slot task.
@(test)
test_steal_ring_first :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	thief, victim: Worker
	next, queued: Header
	// Seq_Cst publishes the fast-slot task to the thief.
	sync.atomic_store_explicit(&victim.next, enc_ptr(&next), .Seq_Cst)
	testing.expect(t, ring_push_owner(&victim, &queued) == .Ring)
	testing.expect(t, steal_half(&thief, &victim) == &queued)
	// Seq_Cst verifies the fast-slot task was left for the owner.
	testing.expect_value(t, sync.atomic_load_explicit(&victim.next, .Seq_Cst), enc_ptr(&next))
}

// test_stolen_batch_ring checks that stolen tasks do not displace the thief's fast-slot task.
@(test)
test_stolen_batch_ring :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	thief, victim: Worker
	next: Header
	queued: [4]Header
	// Seq_Cst publishes the thief's existing fast-slot task.
	sync.atomic_store_explicit(&thief.next, enc_ptr(&next), .Seq_Cst)
	for i in 0 ..< len(queued) {
		testing.expect(t, ring_push_owner(&victim, &queued[i]) == .Ring)
	}
	testing.expect(t, steal_half(&thief, &victim) == &queued[0])
	// Seq_Cst verifies the thief's fast slot is unchanged.
	testing.expect_value(t, sync.atomic_load_explicit(&thief.next, .Seq_Cst), enc_ptr(&next))
	testing.expect(t, ring_pop(&thief) == &queued[1])
}

// test_steal_next_delay_body checks that a fast-slot task is observed for 3 microseconds before it is claimed.
test_steal_next_delay_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	victim := rt.workers[1]
	next: Header
	// Seq_Cst publishes the simulated second worker to the search scan.
	sync.atomic_store_explicit(&rt.live_workers, 2, .Seq_Cst)
	// Seq_Cst prevents a wake attempt from claiming a third slot during the simulated search.
	sync.atomic_store_explicit(&rt.next_slot, 2, .Seq_Cst)
	// Seq_Cst publishes the victim sequence before the observation starts.
	sync.atomic_store_explicit(&victim.next_seq, 1, .Seq_Cst)
	// Seq_Cst publishes the fast-slot task before the observation starts.
	sync.atomic_store_explicit(&victim.next, enc_ptr(&next), .Seq_Cst)
	start := time.tick_now()
	got := search(rt.main_worker, .Extra, nil, {})
	elapsed := time.tick_since(start)
	testing.expect(t, got == &next)
	testing.expectf(t, elapsed >= 3 * time.Microsecond, "next steal claimed after %v, want at least 3 microseconds", elapsed)
	rt.main_worker.searching = false
	// Seq_Cst restores the searching count search incremented.
	sync.atomic_store_explicit(&rt.searching, 0, .Seq_Cst)
	// Seq_Cst removes the simulated worker before shutdown.
	sync.atomic_store_explicit(&rt.live_workers, 1, .Seq_Cst)
	// Seq_Cst restores the slot claim before shutdown.
	sync.atomic_store_explicit(&rt.next_slot, 1, .Seq_Cst)
}

@(test)
test_steal_next_delay :: proc(t: ^testing.T) {
	serial_run(t, test_steal_next_delay_body)
}
