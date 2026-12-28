package async

import "core:sync"
import "core:testing"
import "core:time"

RACE_N: int : 100_000 when ODIN_DEBUG else 1_000_000

@(private = "file")
race_task :: proc(x: int) -> int {
	yield()
	yield()
	yield()
	return x
}

@(private = "file")
race_hit_task :: proc(p: ^int) {
	yield()
	yield()
	yield()
	_ = sync.atomic_add(p, 1)
}

@(private = "file")
race_plain_loop :: proc(iters: int, base: int, bad: ^int) {
	for i in 0 ..< iters {
		h := async(race_task, base + i)
		yield()
		if await(h) != base + i {
			_ = sync.atomic_add(bad, 1)
		}
	}
}

@(private = "file")
race_detach_loop :: proc(iters: int, p: ^int) {
	for _ in 0 ..< iters {
		detach(async(race_hit_task, p))
	}
}

test_race_await_end_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 8, max_threads = 16}))
	bad: int
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	iters := RACE_N / 8
	started_at := time.tick_now()
	for k in 0 ..< 8 {
		_ = append(&handles, thread(race_plain_loop, iters, k * iters, &bad))
	}
	for h in handles {
		await(h)
	}
	elapsed := time.tick_since(started_at)
	testing.expectf(t, elapsed < 15 * time.Second, "await race of %d tasks took %v", RACE_N, elapsed)
	testing.expect_value(t, sync.atomic_load(&bad), 0)
}

@(test)
test_race_await_end :: proc(t: ^testing.T) {
	serial_run(t, test_race_await_end_body)
}

test_race_detach_end_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 8, max_threads = 16}))
	hits: int
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	iters := RACE_N / 8
	started_at := time.tick_now()
	for _ in 0 ..< 8 {
		_ = append(&handles, thread(race_detach_loop, iters, &hits))
	}
	for h in handles {
		await(h)
	}
	stop()
	elapsed := time.tick_since(started_at)
	testing.expectf(t, elapsed < 15 * time.Second, "detach race of %d tasks took %v", RACE_N, elapsed)
	testing.expect_value(t, sync.atomic_load(&hits), RACE_N)
}

@(test)
test_race_detach_end :: proc(t: ^testing.T) {
	serial_run(t, test_race_detach_end_body)
}
