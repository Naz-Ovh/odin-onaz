package async

import "core:sync"
import "core:testing"
import "core:time"

@(private = "file")
sleep_hit_100 :: proc(p: ^int) {
	sleep(100 * time.Millisecond)
	_ = sync.atomic_add(p, 1)
}

test_hundred_thousand_sleeping_tasks_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 1}))
	hits: int
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	started_at := time.tick_now()
	for _ in 0 ..< 100_000 {
		_ = append(&handles, async(sleep_hit_100, &hits))
	}
	for h in handles {
		await(h)
	}
	elapsed := time.tick_since(started_at)
	testing.expect_value(t, sync.atomic_load(&hits), 100_000)
	testing.expectf(t, elapsed < 2 * time.Second, "100,000 sleeping tasks took %v, want less than 2s", elapsed)
}

@(test)
test_hundred_thousand_sleeping_tasks :: proc(t: ^testing.T) {
	serial_run(t, test_hundred_thousand_sleeping_tasks_body)
}

@(private = "file")
splitmix_step :: proc(x_in: u64) -> u64 {
	x := x_in + 0x9E3779B97F4A7C15
	x = (x ~ (x >> 30)) * 0xBF58476D1CE4E5B9
	x = (x ~ (x >> 27)) * 0x94D049BB133111EB
	return x ~ (x >> 31)
}

@(private = "file")
random_task :: proc(seed: u64) -> int {
	values: [64]int
	for i in 0 ..< len(values) {
		values[i] = int(seed) + i * 3
	}
	x := seed
	steps := 1 + int(seed % 5)
	for _ in 0 ..< steps {
		x = splitmix_step(x)
		switch x % 3 {
		case 0:
			for _ in 0 ..< int((x >> 20) % 20) {
				yield()
			}
		case 1:
			sleep(time.Duration((x >> 20) % 2) * time.Millisecond)
		case 2:
			child_value := int(x % 100)
			if await(async(add1, child_value)) != child_value + 1 {
				return -1
			}
		}
		if values[0] != int(seed) || values[len(values) - 1] != int(seed) + (len(values) - 1) * 3 {
			return -1
		}
	}
	return int(seed)
}

// test_random_work_body runs two seconds of seeded yielding, sleeping and nested tasks.
test_random_work_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 4}))
	handles := make([dynamic]Task(int), context.allocator)
	defer delete(handles)
	started_at := time.tick_now()
	base: u64
	done := 0
	for time.tick_since(started_at) < 2 * time.Second {
		clear(&handles)
		for i in 0 ..< 32 {
			testing.expect(t, reserve(&handles, len(handles) + 1) == nil)
			_ = append(&handles, async(random_task, base + u64(i)))
		}
		for h, idx in handles {
			got := await(h)
			testing.expectf(t, got == int(base) + idx, "random task %d returned %d", int(base) + idx, got)
		}
		base += 32
		done += 32
	}
	elapsed := time.tick_since(started_at)
	testing.expectf(t, elapsed >= 2 * time.Second && elapsed < 5 * time.Second, "random work ran for %v, want about 2 seconds", elapsed)
	testing.expect(t, done > 0)
}

@(test)
test_random_work_two_seconds :: proc(t: ^testing.T) {
	serial_run(t, test_random_work_body)
}
