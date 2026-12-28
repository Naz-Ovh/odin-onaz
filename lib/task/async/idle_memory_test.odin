package async

import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"

// timed_sleep reports whether a sleep lasted at least as long as it was asked for.
@(private = "file")
timed_sleep :: proc(d: time.Duration) -> bool {
	started := clock_now()
	sleep(d)
	return since_tick(started) >= d
}

@(test)
test_sleep_is_never_shorter_when_memory_is_full :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		flaky_state.backing = context.allocator
		sync.atomic_store(&flaky_state.fail, 0)
		saved := context.allocator
		context.allocator = mem.Allocator{procedure = flaky_allocator_proc, data = rawptr(&flaky_state)}
		started := start(Options{workers = 2, shrink_after = -1})
		context.allocator = saved
		testing.expect(t, started)
		// The timer list has room for 1,024 tasks and cannot grow now.
		sync.atomic_store(&flaky_state.fail, 1)
		tasks: [1500]Task(bool)
		for &task in tasks {
			task = async(timed_sleep, 30 * time.Millisecond)
		}
		for task in tasks {
			testing.expect(t, await(task))
		}
		sync.atomic_store(&flaky_state.fail, 0)
		stop()
	})
}

@(test)
test_idle_workers_give_stacks_back :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		testing.expect(t, start(Options{workers = 4}))
		tasks: [4000]Task(bool)
		for &task in tasks {
			task = async(timed_sleep, 20 * time.Millisecond)
		}
		for task in tasks {
			testing.expect(t, await(task))
		}
		sync.mutex_lock(&rt.stacks.lock)
		busy := rt.stacks.stacks
		sync.mutex_unlock(&rt.stacks.lock)
		// Every worker trims after its first 100 ms without work.
		sleep(400 * time.Millisecond)
		sync.mutex_lock(&rt.stacks.lock)
		idle := rt.stacks.stacks
		warm := len(rt.stacks.warm)
		sync.mutex_unlock(&rt.stacks.lock)
		testing.expect(t, busy >= 1000)
		testing.expectf(t, warm <= IDLE_WARM_STACKS, "%d warm stacks are left", warm)
		testing.expectf(t, idle < busy / 2, "%d of %d stacks are left", idle, busy)
		testing.expect(t, await(async(timed_sleep, time.Millisecond)))
		stop()
	})
}
