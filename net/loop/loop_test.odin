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

@(test)
test_queued_bytes :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 4, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows {
		testing.expect_value(t, err, .None)
		if err != .None {
			return
		}
		defer loop_destroy(&l)
		left := Context{max_backpressure = 1024}
		right := Context{max_backpressure = 1024}
		a, b, perr := socket_pair(&l, &left, &right)
		testing.expect_value(t, perr, .None)
		if perr != .None {
			return
		}
		for _ in 0 ..< 10 {
			_ = loop_run_once(&l, 10)
		}
		testing.expect_value(t, queued_bytes(&l, a), 0)
		testing.expect_value(t, queued_bytes(&l, Socket(999999)), 0)
		// Corked bytes count as queued until the flush.
		testing.expect_value(t, cork(&l, a), .None)
		hello := transmute([]u8)string("hello")
		n, werr := write(&l, a, hello)
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, n, 5)
		testing.expect_value(t, queued_bytes(&l, a), 5)
		testing.expect_value(t, uncork(&l, a), .None)
		testing.expect_value(t, queued_bytes(&l, a), 0)
		// Fill until the bounded queue is full: at the first
		// Backpressure the queued amount is exactly the queue size.
		chunk := make([]u8, 64 * 1024)
		defer delete(chunk)
		for &v, i in chunk {
			v = u8(i)
		}
		full := false
		for _ in 0 ..< 1024 {
			_, e2 := write(&l, a, chunk)
			if e2 == .Backpressure {
				full = true
				break
			}
			testing.expect_value(t, e2, .None)
		}
		testing.expect(t, full, "queue filled")
		testing.expect_value(t, queued_bytes(&l, a), 1024)
		// Draining (the peer discards) empties the queue again.
		for _ in 0 ..< 4000 {
			if queued_bytes(&l, a) == 0 {
				break
			}
			_ = loop_run_once(&l, 1)
		}
		testing.expect_value(t, queued_bytes(&l, a), 0)
		close(&l, a)
		close(&l, b)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

@(private)
test_hook :: proc(l: ^Loop, data: rawptr) {
	calls := cast(^int)data
	calls^ += 1
}
