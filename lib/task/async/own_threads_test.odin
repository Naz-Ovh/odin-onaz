package async

import "core:mem"
import "core:sync"
import "core:testing"
import thr "core:thread"
import "core:time"

@(private = "file")
hits: int

@(private = "file")
count_hit :: proc() {
	sync.atomic_add(&hits, 1)
}

@(private = "file")
start_many :: proc() {
	for _ in 0 ..< 25_000 {
		detach(async(count_hit))
	}
}

@(private = "file")
await_nested :: proc(x: int) -> int {
	sleep(time.Millisecond)
	return await(async(add1, x)) + await(thread(add1, x))
}

@(test)
test_own_threads_start_and_stop :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		for i in 0 ..< 200 {
			testing.expect(t, start(Options{workers = 1 + i % 4, own_threads = true}))
			testing.expect(t, current_worker() == nil)
			if i % 2 == 0 {
				testing.expect_value(t, await(async(await_nested, i)), 2 * i + 2)
			}
			stop()
		}
	})
}

@(test)
test_own_threads_many_starters_then_stop :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		sync.atomic_store(&hits, 0)
		testing.expect(t, start(Options{own_threads = true}))
		starters: [8]^thr.Thread
		for &starter in starters {
			starter = thr.create_and_start(start_many)
		}
		for starter in starters {
			thr.join(starter)
			thr.destroy(starter)
		}
		stop()
		testing.expect_value(t, sync.atomic_load(&hits), 200_000)
	})
}

@(test)
test_own_threads_stop_on_another_thread :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		sync.atomic_store(&hits, 0)
		testing.expect(t, start(Options{workers = 3, own_threads = true}))
		for _ in 0 ..< 500 {
			detach(async(proc() {
				sleep(20 * time.Millisecond)
				count_hit()
			}))
		}
		stopper := thr.create_and_start(stop)
		thr.join(stopper)
		thr.destroy(stopper)
		testing.expect_value(t, sync.atomic_load(&hits), 500)
	})
}

@(test)
test_own_threads_idle_and_stuck_task :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		sync.atomic_store(&hits, 0)
		testing.expect(t, start(Options{workers = 2, own_threads = true}))
		release: i32
		stuck := async(proc(release: ^i32) {
			for sync.atomic_load(release) == 0 {
				sync.cpu_relax()
			}
		}, &release)
		for _ in 0 ..< 1000 {
			detach(async(count_hit))
		}
		for _ in 0 ..< 2000 {
			if sync.atomic_load(&hits) == 1000 {
				break
			}
			time.sleep(time.Millisecond)
		}
		testing.expect_value(t, sync.atomic_load(&hits), 1000)
		sync.atomic_store(&release, 1)
		await(stuck)
		time.sleep(250 * time.Millisecond)
		before := park_total_now()
		time.sleep(300 * time.Millisecond)
		testing.expect_value(t, park_total_now(), before)
		stop()
	})
}

@(private = "file")
Stop_Race :: struct {
	gate:      sync.Barrier,
	second_ran: i32,
	gave_up:   i32,
}

@(test)
test_own_threads_two_threads_stop_at_once :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		race: Stop_Race
		for _ in 0 ..< 200 {
			testing.expect(t, start(Options{workers = 1, own_threads = true}))
			sync.barrier_init(&race.gate, 2)
			stoppers: [2]^thr.Thread
			for &stopper in stoppers {
				stopper = thr.create_and_start_with_poly_data(&race, proc(race: ^Stop_Race) {
					sync.barrier_wait(&race.gate)
					stop()
				})
			}
			for stopper in stoppers {
				thr.join(stopper)
				thr.destroy(stopper)
			}
		}
	})
}

@(test)
test_own_threads_stop_still_starts_helpers :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		race: Stop_Race
		for _ in 0 ..< 300 {
			sync.atomic_store(&race.second_ran, 0)
			testing.expect(t, start(Options{workers = 2, own_threads = true}))
			// The first task holds its worker until the second ran, so stop needs the second worker.
			detach(async(proc(race: ^Stop_Race) {
				for _ in 0 ..< 20_000 {
					if sync.atomic_load(&race.second_ran) != 0 {
						return
					}
					time.sleep(50 * time.Microsecond)
				}
				sync.atomic_store(&race.gave_up, 1)
			}, &race))
			detach(async(proc(race: ^Stop_Race) {
				sync.atomic_store(&race.second_ran, 1)
			}, &race))
			stop()
			if sync.atomic_load(&race.gave_up) != 0 {
				break
			}
		}
		testing.expect_value(t, sync.atomic_load(&race.gave_up), 0)
	})
}

@(test)
test_runs_alone :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		testing.expect(t, !runs_alone(), "runs without a runtime")
		cases := [?]struct {options: Options, alone: bool}{
			{Options{workers = 1}, false},
			{Options{workers = 2}, true},
			{Options{workers = 1, own_threads = true}, true},
		}
		for c in cases {
			testing.expect(t, start(c.options))
			testing.expect_value(t, runs_alone(), c.alone)
			stop()
		}
	})
}

@(test)
test_try_detach_runs_or_refuses :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		sync.atomic_store(&hits, 0)
		testing.expect(t, start(Options{workers = 2, own_threads = true}))
		for _ in 0 ..< 1000 {
			testing.expect(t, try_detach(proc(data: rawptr) {
				sync.atomic_add(cast(^int)data, 1)
			}, &hits))
		}
		context.allocator = mem.nil_allocator()
		testing.expect(t, !try_detach(proc(data: rawptr) {
			sync.atomic_add(cast(^int)data, 1)
		}, &hits), "ran without memory")
		stop()
		testing.expect_value(t, sync.atomic_load(&hits), 1000)
	})
}
