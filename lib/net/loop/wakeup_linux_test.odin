#+build linux
package loop

import "core:testing"
import "core:thread"
import "core:time"

@(private = "package")
Wake_Test :: struct {
	loop: ^Loop,
	err: Error,
}

@(private)
wake_thread :: proc(data: rawptr) {
	state := cast(^Wake_Test)data
	state.err = loop_wakeup(state.loop)
}

@(test)
test_wakeup_from_thread :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	state := Wake_Test{loop = &l}
	worker := thread.create_and_start_with_data(&state, wake_thread)
	start := time.tick_now()
	testing.expect_value(t, loop_run_once(&l, 5000), .None)
	elapsed := time.tick_diff(start, time.tick_now())
	testing.expect(t, elapsed < 4 * time.Second, "wakeup did not interrupt the wait")
	thread.join(worker)
	thread.destroy(worker)
	testing.expect_value(t, state.err, .None)
}
