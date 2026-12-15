package loop

import "core:testing"

@(test)
test_uninitialized :: proc(t: ^testing.T) {
	l: Loop
	testing.expect_value(t, loop_run_once(&l, 0), .Invalid)
	testing.expect_value(t, loop_wakeup(&l), .Invalid)
	loop_destroy(&l)
}

@(test)
test_wakeup_and_hooks :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l)
	when ODIN_OS == .Linux || ODIN_OS == .Windows {
		testing.expect_value(t, err, .None)
		if err != .None {
			return
		}
		defer loop_destroy(&l)
		calls := 0
		l.user_data = &calls
		l.pre = test_hook
		l.post = test_hook
		testing.expect_value(t, loop_wakeup(&l), .None)
		testing.expect_value(t, loop_run_once(&l, 1000), .None)
		testing.expect_value(t, calls, 2)
		testing.expect_value(t, loop_init(&l), .Invalid)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

@(private)
test_hook :: proc(l: ^Loop, data: rawptr) {
	calls := cast(^int)data
	calls^ += 1
}
