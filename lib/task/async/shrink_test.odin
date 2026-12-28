package async

import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"

// Sleep_Check_State collects results from sleeping tasks that run on many workers.
Sleep_Check_State :: struct {
	slept:     int,
	hits:      int,
	bad:       int,
	last_done: i64,
}

// sleep_check_task fills stack locals and a buffer, sleeps, then checks both again.
sleep_check_task :: proc(d: time.Duration, seed: int, s: ^Sleep_Check_State) -> bool {
	values: [512]int
	buffer: [512]u8
	for i in 0 ..< len(values) {
		values[i] = seed * 100000 + i * 17 + 3
		buffer[i] = u8(seed + i * 31)
	}
	sleep(d)
	ok := true
	for i in 0 ..< len(values) {
		if values[i] != seed * 100000 + i * 17 + 3 {
			ok = false
		}
		if buffer[i] != u8(seed + i * 31) {
			ok = false
		}
	}
	if ok {
		_ = sync.atomic_add(&s.hits, 1)
	} else {
		_ = sync.atomic_add(&s.bad, 1)
	}
	return ok
}

// test_sleep_shrink_many_body checks stack locals after 20,000 sleeping tasks in each of three rounds.
test_sleep_shrink_many_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 8, shrink_after = time.Millisecond}))
	state: Sleep_Check_State
	handles := make([dynamic]Task(bool), context.allocator)
	defer delete(handles)
	testing.expect(t, reserve(&handles, 20_000) == nil)
	for round in 0 ..< 3 {
		clear(&handles)
		for i in 0 ..< 20_000 {
			_= append(&handles, async(sleep_check_task, 50 * time.Millisecond, round * 20_000 + i, &state))
		}
		for h in handles {
			testing.expect(t, await(h))
		}
	}
	testing.expect_value(t, sync.atomic_load(&state.hits), 60_000)
	testing.expect_value(t, sync.atomic_load(&state.bad), 0)
	first := clock_now()
	second := clock_now()
	testing.expect(t, tick_ns(second) >= tick_ns(first))
}

@(test)
test_sleep_shrink_many :: proc(t: ^testing.T) {
	serial_run(t, test_sleep_shrink_many_body)
}

// flush_race_task fills small stack locals, sleeps briefly above the threshold, then checks them.
flush_race_task :: proc(seed: int, s: ^Sleep_Check_State) {
	values: [64]int
	for i in 0 ..< len(values) {
		values[i] = seed * 131 + i * 7 + 1
	}
	sleep(50 * time.Microsecond)
	ok := true
	for i in 0 ..< len(values) {
		if values[i] != seed * 131 + i * 7 + 1 {
			ok = false
		}
	}
	if ok {
		_ = sync.atomic_add(&s.hits, 1)
	} else {
		_ = sync.atomic_add(&s.bad, 1)
	}
}

// test_flush_race_body checks 200,000 short sleeps whose deadlines pass while batches flush.
test_flush_race_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 8, shrink_after = time.Nanosecond}))
	state: Sleep_Check_State
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	testing.expect(t, reserve(&handles, 4000) == nil)
	for round in 0 ..< 50 {
		clear(&handles)
		for i in 0 ..< 4000 {
			_= append(&handles, async(flush_race_task, round * 4000 + i, &state))
		}
		for h in handles {
			await(h)
		}
	}
	testing.expect_value(t, sync.atomic_load(&state.hits), 200_000)
	testing.expect_value(t, sync.atomic_load(&state.bad), 0)
}

@(test)
test_flush_race :: proc(t: ^testing.T) {
	serial_run(t, test_flush_race_body)
}

// Stuck_Batch_State carries the stuck-worker batch test between the parent, sleepers and this thread.
Stuck_Batch_State :: struct {
	release:      int,
	stage:        int,
	slept:        int,
	hits:         int,
	bad:          int,
	parent_worker: int,
	last_done:    i64,
	stuck_at:     i64,
	handles:      [dynamic]Task(None),
}

// stuck_sleeper fills stack locals, marks itself asleep, sleeps, then checks its locals.
stuck_sleeper :: proc(s: ^Stuck_Batch_State) {
	values: [256]int
	for i in 0 ..< len(values) {
		values[i] = 12345 + i * 19
	}
	_ = sync.atomic_add(&s.slept, 1)
	sleep(80 * time.Millisecond)
	ok := true
	for i in 0 ..< len(values) {
		if values[i] != 12345 + i * 19 {
			ok = false
		}
	}
	// Seq_Cst last_done store publishes the wake time to the waiting thread.
	sync.atomic_store_explicit(&s.last_done, tick_ns(clock_now()), .Seq_Cst)
	if ok {
		_ = sync.atomic_add(&s.hits, 1)
	} else {
		_ = sync.atomic_add(&s.bad, 1)
	}
}

// stuck_batch_parent spawns sleepers on its own worker, waits until they sleep, then stays busy there.
stuck_batch_parent :: proc(s: ^Stuck_Batch_State) {
	if w := current_worker(); w != nil {
		// Seq_Cst parent_worker store publishes this worker to the waiting thread.
		sync.atomic_store_explicit(&s.parent_worker, w.id, .Seq_Cst)
	}
	for _ in 0 ..< 10 {
		_= append(&s.handles, async(stuck_sleeper, s))
	}
	for sync.atomic_load(&s.slept) < 10 {
		yield()
	}
	// Seq_Cst stuck_at store publishes the busy start time. Stage below releases it to the waiter.
	sync.atomic_store_explicit(&s.stuck_at, tick_ns(clock_now()), .Seq_Cst)
	// Seq_Cst stage store tells the waiting thread that this worker and its batch are stuck.
	sync.atomic_store_explicit(&s.stage, 1, .Seq_Cst)
	for sync.atomic_load(&s.release) == 0 {
		sync.cpu_relax()
	}
}

// test_stuck_worker_batch_body checks that sleepers of a half full batch wake on another worker on time.
test_stuck_worker_batch_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2, shrink_after = time.Millisecond}))
	state: Stuck_Batch_State
	state.handles = make([dynamic]Task(None), context.allocator)
	defer delete(state.handles)
	testing.expect(t, reserve(&state.handles, 10) == nil)
	parent := async(stuck_batch_parent, &state)
	// Blocking this OS thread leaves the created worker as the only one that can run the parent.
	started_at := clock_now()
	for sync.atomic_load(&state.stage) == 0 && since_tick(started_at) < 5 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&state.stage), 1)
	testing.expect_value(t, sync.atomic_load(&state.parent_worker), 1)
	for h in state.handles {
		await(h)
	}
	testing.expect_value(t, sync.atomic_load(&state.hits), 10)
	testing.expect_value(t, sync.atomic_load(&state.bad), 0)
	// Seq_Cst release load verifies the parent worker is still stuck while its sleepers already ran.
	testing.expect_value(t, sync.atomic_load_explicit(&state.release, .Seq_Cst), 0)
	woke_after := time.Duration(sync.atomic_load(&state.last_done) - sync.atomic_load(&state.stuck_at))
	testing.expectf(t, woke_after >= 40 * time.Millisecond && woke_after < 500 * time.Millisecond, "sleepers of the stuck worker woke after %v", woke_after)
	// Seq_Cst release store frees the stuck parent task.
	sync.atomic_store_explicit(&state.release, 1, .Seq_Cst)
	await(parent)
}

@(test)
test_stuck_worker_batch :: proc(t: ^testing.T) {
	serial_run(t, test_stuck_worker_batch_body)
}

// Flaky_State backs a test allocator that can refuse allocations on demand.
Flaky_State :: struct {
	backing: mem.Allocator,
	fail:    i32,
	failed:  i32,
}

flaky_state: Flaky_State

// flaky_allocator_proc forwards to the backing allocator unless fail is set.
flaky_allocator_proc :: proc(allocator_data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, location := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := cast(^Flaky_State)allocator_data
	// Seq_Cst fail load pairs with Seq_Cst fail stores in the test body.
	fail := sync.atomic_load_explicit(&state.fail, .Seq_Cst) != 0
	if fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		// Seq_Cst failed increment counts allocations refused during the flush.
		sync.atomic_add_explicit(&state.failed, 1, .Seq_Cst)
		return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, location)
}

// test_failing_flush_body checks that sleeping tasks still finish when shrink copies cannot allocate.
test_failing_flush_body :: proc(t: ^testing.T) {
	defer stop()
	flaky_state.backing = context.allocator
	// Seq_Cst fail store starts the test with a working allocator for runtime setup.
	sync.atomic_store_explicit(&flaky_state.fail, 0, .Seq_Cst)
	// Seq_Cst failed store clears the refusal count for this test.
	sync.atomic_store_explicit(&flaky_state.failed, 0, .Seq_Cst)
	saved_allocator := context.allocator
	context.allocator = mem.Allocator{procedure = flaky_allocator_proc, data = rawptr(&flaky_state)}
	started := start(Options{workers = 1, shrink_after = time.Millisecond})
	context.allocator = saved_allocator
	testing.expect(t, started)
	state: Sleep_Check_State
	handles := make([dynamic]Task(bool), context.allocator)
	defer delete(handles)
	// Seq_Cst fail store makes the saved-stack copies in the coming flush fail.
	sync.atomic_store_explicit(&flaky_state.fail, 1, .Seq_Cst)
	for i in 0 ..< 40 {
		_= append(&handles, async(sleep_check_task, 20 * time.Millisecond, i, &state))
	}
	for h in handles {
		testing.expect(t, await(h))
	}
	// Seq_Cst fail store restores allocations before the runtime is stopped.
	sync.atomic_store_explicit(&flaky_state.fail, 0, .Seq_Cst)
	testing.expect_value(t, sync.atomic_load(&state.hits), 40)
	testing.expect_value(t, sync.atomic_load(&state.bad), 0)
	// Seq_Cst failed load proves the flush tried to allocate while failures were on.
	testing.expect(t, sync.atomic_load_explicit(&flaky_state.failed, .Seq_Cst) > 0)
}

@(test)
test_failing_flush :: proc(t: ^testing.T) {
	serial_run(t, test_failing_flush_body)
}

// idle_busy_task keeps one worker busy for about a millisecond and counts its start.
idle_busy_task :: proc(s: ^Sleep_Check_State) {
	_ = sync.atomic_add(&s.hits, 1)
	started_at := clock_now()
	for tick_ns(clock_now()) - tick_ns(started_at) < i64(time.Millisecond) {
	}
}

// park_total_now sums the park counts of every live worker.
park_total_now :: proc() -> u64 {
	// Seq_Cst live load bounds the worker sum.
	live := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	total: u64
	for i in 0 ..< live {
		// Relaxed park_count load pairs with the owner's relaxed increment before each wait.
		total += sync.atomic_load_explicit(&rt.workers[i].park_count, .Relaxed)
	}
	return total
}

// test_idle_no_wakeups_body checks that flushed idle workers do not park again while no work arrives.
test_idle_no_wakeups_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 8}))
	state: Sleep_Check_State
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	testing.expect(t, reserve(&handles, 2000) == nil)
	for _ in 0 ..< 2000 {
		_= append(&handles, async(idle_busy_task, &state))
	}
	for h in handles {
		await(h)
	}
	testing.expect_value(t, sync.atomic_load(&state.hits), 2000)
	// Seq_Cst live load reads how many workers the busy round created.
	live := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	testing.expectf(t, live >= 4, "idle test created %d workers, want at least 4", live)
	// Blocking this OS thread lets every extra worker reach its one flush and long park.
	started_at := clock_now()
	for since_tick(started_at) < 5 * time.Second {
		flushed_all := true
		for i in 1 ..< live {
			if !rt.workers[i].idle_flushed {
				flushed_all = false
			}
		}
		if flushed_all {
			break
		}
		time.sleep(10 * time.Millisecond)
	}
	before := park_total_now()
	testing.expect(t, before > 0)
	time.sleep(300 * time.Millisecond)
	testing.expect_value(t, park_total_now(), before)
}

@(test)
test_idle_no_wakeups :: proc(t: ^testing.T) {
	serial_run(t, test_idle_no_wakeups_body)
}
