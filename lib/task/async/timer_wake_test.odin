package async

import "core:sync"
import "core:testing"
import "core:time"

// test_timer_without_parker_body checks that an idle announcement is woken as a searcher for a timer.
test_timer_without_parker_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	other := rt.workers[1]
	// Seq_Cst publishes the simulated second worker to the wake scan.
	sync.atomic_store_explicit(&rt.live_workers, 2, .Seq_Cst)
	// Seq_Cst prevents a wake attempt from claiming a third slot.
	sync.atomic_store_explicit(&rt.next_slot, 2, .Seq_Cst)
	// Seq_Cst publishes the simulated parked worker to wake_earlier_timer.
	sync.atomic_store_explicit(&other.park, sync.Futex(1), .Seq_Cst)
	wake_earlier_timer()
	// Seq_Cst observes the searcher wake claim on the simulated worker.
	testing.expect_value(t, sync.atomic_load_explicit(&other.park, .Seq_Cst), sync.Futex(2))
	// Seq_Cst observes the consumed free slot.
	testing.expect_value(t, sync.atomic_load_explicit(&rt.free_slots, .Seq_Cst), i32(0))
	// Seq_Cst observes the searching claim wake_one took.
	testing.expect_value(t, sync.atomic_load_explicit(&rt.searching, .Seq_Cst), i32(1))
	// Seq_Cst restores the simulated worker before shutdown.
	sync.atomic_store_explicit(&other.park, sync.Futex(0), .Seq_Cst)
	// Seq_Cst restores the free slot count before shutdown.
	sync.atomic_store_explicit(&rt.free_slots, 1, .Seq_Cst)
	// Seq_Cst restores the searching count before shutdown.
	sync.atomic_store_explicit(&rt.searching, 0, .Seq_Cst)
	// Seq_Cst removes the simulated worker before shutdown.
	sync.atomic_store_explicit(&rt.live_workers, 1, .Seq_Cst)
	// Seq_Cst restores the slot claim before shutdown.
	sync.atomic_store_explicit(&rt.next_slot, 1, .Seq_Cst)
}

@(test)
test_timer_without_parker :: proc(t: ^testing.T) {
	serial_run(t, test_timer_without_parker_body)
}

// test_timer_stale_parker_body checks targeted wake behaviour for a role holder that is not parked.
test_timer_stale_parker_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	other := rt.workers[1]
	// Seq_Cst publishes the simulated second worker to the wake scan.
	sync.atomic_store_explicit(&rt.live_workers, 2, .Seq_Cst)
	// Seq_Cst prevents a wake attempt from claiming a third slot.
	sync.atomic_store_explicit(&rt.next_slot, 2, .Seq_Cst)
	// Seq_Cst publishes the simulated parked second worker.
	sync.atomic_store_explicit(&other.park, sync.Futex(1), .Seq_Cst)
	// Seq_Cst leaves the timer claim at worker 0, which is running and rechecks timers in its loop.
	sync.atomic_store_explicit(&rt.timer_worker, 0, .Seq_Cst)
	wake_earlier_timer()
	// Seq_Cst verifies the running role holder was not parked by the targeted wake.
	testing.expect_value(t, sync.atomic_load_explicit(&rt.main_worker.park, .Seq_Cst), sync.Futex(0))
	// Seq_Cst verifies the parked second worker was left parked.
	testing.expect_value(t, sync.atomic_load_explicit(&other.park, .Seq_Cst), sync.Futex(1))
	// Seq_Cst moves the timer claim to the parked pull worker for the targeted case.
	sync.atomic_store_explicit(&rt.timer_worker, 1, .Seq_Cst)
	wake_earlier_timer()
	// Seq_Cst observes the targeted wake claim on the parked role holder.
	testing.expect_value(t, sync.atomic_load_explicit(&other.park, .Seq_Cst), sync.Futex(3))
	// Seq_Cst restores the simulated worker before shutdown.
	sync.atomic_store_explicit(&other.park, sync.Futex(0), .Seq_Cst)
	// Seq_Cst restores the free slot consumed by the targeted wake.
	sync.atomic_store_explicit(&rt.free_slots, 1, .Seq_Cst)
	// Seq_Cst removes the simulated timer claim before shutdown.
	sync.atomic_store_explicit(&rt.timer_worker, -1, .Seq_Cst)
	// Seq_Cst removes the simulated worker before shutdown.
	sync.atomic_store_explicit(&rt.live_workers, 1, .Seq_Cst)
	// Seq_Cst restores the slot claim before shutdown.
	sync.atomic_store_explicit(&rt.next_slot, 1, .Seq_Cst)
}

@(test)
test_timer_stale_parker :: proc(t: ^testing.T) {
	serial_run(t, test_timer_stale_parker_body)
}

// test_single_push_wakes_body checks that a fast-slot push wakes an idle worker through wake_check.
test_single_push_wakes_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	other := rt.workers[1]
	// Seq_Cst publishes the simulated second worker to the wake scan.
	sync.atomic_store_explicit(&rt.live_workers, 2, .Seq_Cst)
	// Seq_Cst prevents a wake attempt from claiming a third slot.
	sync.atomic_store_explicit(&rt.next_slot, 2, .Seq_Cst)
	// Seq_Cst announces the simulated parked worker to the wake path.
	sync.atomic_store_explicit(&other.park, sync.Futex(1), .Seq_Cst)
	h: Header
	put_next(rt.main_worker, &h)
	wake_check()
	// Seq_Cst observes the searcher wake claim on the simulated worker.
	testing.expect_value(t, sync.atomic_load_explicit(&other.park, .Seq_Cst), sync.Futex(2))
	testing.expect(t, take_next(rt.main_worker) == &h)
	// Seq_Cst restores the simulated worker before shutdown.
	sync.atomic_store_explicit(&other.park, sync.Futex(0), .Seq_Cst)
	// Seq_Cst restores the free slot count before shutdown.
	sync.atomic_store_explicit(&rt.free_slots, 1, .Seq_Cst)
	// Seq_Cst restores the searching count before shutdown.
	sync.atomic_store_explicit(&rt.searching, 0, .Seq_Cst)
	// Seq_Cst removes the simulated worker before shutdown.
	sync.atomic_store_explicit(&rt.live_workers, 1, .Seq_Cst)
	// Seq_Cst restores the slot claim before shutdown.
	sync.atomic_store_explicit(&rt.next_slot, 1, .Seq_Cst)
}

@(test)
test_single_push_wakes :: proc(t: ^testing.T) {
	serial_run(t, test_single_push_wakes_body)
}

// test_due_timer_ring_body checks that a due timer is delivered directly, not through the fast slot.
test_due_timer_ring_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 1}))
	w := rt.main_worker
	h: Header
	testing.expect(t, insert_timer(&h, time.tick_add(time.tick_now(), -time.Millisecond)))
	testing.expect(t, pop_due_timers(w) == &h)
	// Seq_Cst verifies the fast slot stayed empty after timer delivery.
	testing.expect_value(t, sync.atomic_load_explicit(&w.next, .Seq_Cst), uintptr(0))
}

@(test)
test_due_timer_ring :: proc(t: ^testing.T) {
	serial_run(t, test_due_timer_ring_body)
}

PLAIN_N: int : 20_000 when ODIN_DEBUG else 200_000

@(private = "file")
plain_loop :: proc(n: int, hits: ^int) {
	for _ in 0 ..< n {
		h := async(hit1, hits)
		yield()
		await(h)
	}
}

test_lost_wake_plain_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 4, max_threads = 4}))
	hits: int
	started_at := time.tick_now()
	plain := thread(plain_loop, PLAIN_N, &hits)
	await(plain)
	elapsed := time.tick_since(started_at)
	testing.expectf(t, elapsed < 15 * time.Second, "plain thread loop of %d tasks took %v", PLAIN_N, elapsed)
	testing.expect_value(t, sync.atomic_load(&hits), PLAIN_N)
}

@(test)
test_lost_wake_plain :: proc(t: ^testing.T) {
	serial_run(t, test_lost_wake_plain_body)
}
