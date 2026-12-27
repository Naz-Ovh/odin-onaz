package loop

import "core:testing"

@(private = "file")
Rebind_Log :: struct {
	old_data, new_data, new_closed: int,
}

@(private = "file")
old_on_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	_ = s
	_ = data
	(cast(^Rebind_Log)l.user_data).old_data += 1
}

@(private = "file")
new_on_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	_ = s
	_ = data
	(cast(^Rebind_Log)l.user_data).new_data += 1
}

@(private = "file")
new_on_close :: proc(l: ^Loop, s: Socket) {
	_ = s
	(cast(^Rebind_Log)l.user_data).new_closed += 1
}

// A rebound socket sends its events to the new context, with a cleared extension and no deadline.
@(test)
test_rebind_moves_events_and_clears_the_extension :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 4, 16)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer loop_destroy(&l)
		log: Rebind_Log
		l.user_data = &log
		left := Context{ext_size = 16, on_data = old_on_data}
		right := Context{ext_size = 16, on_data = old_on_data}
		taker := Context{ext_size = 8, on_data = new_on_data, on_close = new_on_close}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, Error.None) {
			return
		}
		for _ in 0 ..< 5 {
			_ = loop_run_once(&l, 5)
		}
		// Not rebindable: unknown socket, no context.
		testing.expect_value(t, rebind(&l, Socket(999999), &taker), Error.Invalid)
		testing.expect_value(t, rebind(&l, a, nil), Error.Invalid)
		testing.expect(t, !can_rebind(&l, a, nil))
		testing.expect(t, context_of(&l, a) == &left)
		// A byte in the extension of the old owner, and a deadline.
		ext := cast(^[16]u8)socket_ext(&l, a)
		ext^ = 0xff
		testing.expect_value(t, timeout(&l, a, 4), Error.None)
		testing.expect(t, can_rebind(&l, a, &taker))
		testing.expect_value(t, rebind(&l, a, &taker), Error.None)
		testing.expect(t, context_of(&l, a) == &taker)
		for v in (cast(^[8]u8)socket_ext(&l, a))^ {
			testing.expect_value(t, v, u8(0))
		}
		testing.expect_value(t, slot(&l, u32(u64(a) & 0xffff_ffff)).short, u8(0))
		// Data written by the peer now reaches the new context only.
		hello := transmute([]u8)string("hello")
		n, werr := write(&l, b, hello)
		testing.expect_value(t, werr, Error.None)
		testing.expect_value(t, n, 5)
		for _ in 0 ..< 10 {
			_ = loop_run_once(&l, 5)
		}
		testing.expect_value(t, log.new_data, 1)
		testing.expect_value(t, log.old_data, 0)
		close(&l, a)
		testing.expect_value(t, log.new_closed, 1)
		testing.expect_value(t, rebind(&l, a, &taker), Error.Invalid)
		close(&l, b)
	} else {
		testing.expect_value(t, err, Error.Unsupported)
	}
}
