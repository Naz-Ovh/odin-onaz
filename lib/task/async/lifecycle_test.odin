package async

import "core:sync"
import "core:testing"
import thr "core:thread"

@(test)
test_failed_start_frees_everything :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		// The stack pool refuses this size after the timer heap was allocated. The test runner reports a leak.
		testing.expect(t, !start(Options{workers = 2, stack_size = max(int)}))
		testing.expect(t, start(Options{workers = 2}))
		testing.expect_value(t, await(async(add1, 1)), 2)
		stop()
	})
}

@(test)
test_start_on_another_thread_during_stop :: proc(t: ^testing.T) {
	serial_run(t, proc(t: ^testing.T) {
		done: i32
		// This thread takes and gives back the lifecycle lock all the time, as a start during stop does.
		other := thr.create_and_start_with_poly_data(&done, proc(done: ^i32) {
			for sync.atomic_load(done) == 0 {
				_ = start(Options{workers = -1})
				sync.mutex_lock(&lifecycle_lock)
				sync.cpu_relax()
				sync.mutex_unlock(&lifecycle_lock)
			}
		}, context)
		for i in 0 ..< 300 {
			testing.expect(t, start(Options{workers = 2}))
			testing.expect_value(t, await(async(add1, i)), i + 1)
			stop()
		}
		sync.atomic_store(&done, 1)
		thr.join(other)
		thr.destroy(other)
	})
}
