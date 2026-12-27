package loop

import "core:testing"
import "core:time"

@(private = "file")
Pause_Probe :: struct {
	got, ends, opens, closes: int,
	checksum: u64,
}

@(private = "file")
probe_open :: proc(l: ^Loop, s: Socket) {
	(cast(^Pause_Probe)l.user_data).opens += 1
}

@(private = "file")
probe_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	p := cast(^Pause_Probe)l.user_data
	p.got += len(data)
	for b in data {
		p.checksum += u64(b)
	}
}

@(private = "file")
probe_end :: proc(l: ^Loop, s: Socket) {
	(cast(^Pause_Probe)l.user_data).ends += 1
}

@(private = "file")
probe_close :: proc(l: ^Loop, s: Socket) {
	(cast(^Pause_Probe)l.user_data).closes += 1
}

// A paused socket gets no bytes. After resume it gets every byte, once.
@(test)
test_pause_and_resume_read :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 8, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer loop_destroy(&l)
		probe: Pause_Probe
		l.user_data = &probe
		left := Context{max_backpressure = 1 << 16, on_open = probe_open}
		right := Context{on_open = probe_open, on_data = probe_data, on_end = probe_end}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, .None) {
			return
		}
		testing.expect_value(t, loop_run_once(&l, 100), .None)
		testing.expect_value(t, probe.opens, 2)
		testing.expect_value(t, pause_read(&l, b), .None)
		testing.expect_value(t, pause_read(&l, b), .None)
		msg: [100]u8
		msg[0], msg[1], msg[2] = 1, 2, 3
		n, werr := write(&l, a, msg[:])
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, n, len(msg))
		for _ in 0 ..< 5 {
			testing.expect_value(t, loop_run_once(&l, 20), .None)
		}
		testing.expect_value(t, probe.got, 0)
		testing.expect_value(t, resume_read(&l, b), .None)
		testing.expect_value(t, resume_read(&l, b), .None)
		for _ in 0 ..< 5 {
			testing.expect_value(t, loop_run_once(&l, 20), .None)
		}
		testing.expect_value(t, probe.got, len(msg))
		testing.expect_value(t, probe.checksum, 6)
		// Pause again, then end the peer: the end waits until resume.
		testing.expect_value(t, pause_read(&l, b), .None)
		testing.expect_value(t, shutdown(&l, a), .None)
		for _ in 0 ..< 5 {
			testing.expect_value(t, loop_run_once(&l, 20), .None)
		}
		testing.expect_value(t, probe.ends, 0)
		testing.expect_value(t, resume_read(&l, b), .None)
		for _ in 0 ..< 5 {
			testing.expect_value(t, loop_run_once(&l, 20), .None)
		}
		testing.expect_value(t, probe.ends, 1)
		// Stale and unknown handles are refused.
		close(&l, b)
		testing.expect_value(t, pause_read(&l, b), .Closed)
		testing.expect_value(t, resume_read(&l, b), .Closed)
		testing.expect_value(t, pause_read(&l, 0), .Closed)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

// A paused socket may still write, and shutdown does not close it.
@(test)
test_paused_socket_still_writes :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 8, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer loop_destroy(&l)
		probe: Pause_Probe
		l.user_data = &probe
		left := Context{max_backpressure = 1 << 16, on_data = probe_data}
		right := Context{max_backpressure = 1 << 16, on_open = probe_open}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, .None) {
			return
		}
		testing.expect_value(t, loop_run_once(&l, 100), .None)
		testing.expect_value(t, pause_read(&l, a), .None)
		msg: [10]u8
		_, werr := write(&l, a, msg[:])
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, shutdown(&l, a), .None)
		testing.expect_value(t, loop_run_once(&l, 20), .None)
		testing.expect(t, lookup(&l, a) != nil, "a paused socket must survive shutdown")
		_ = b
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

// A paused socket is refused by rebind. After resume_read it is accepted.
@(test)
test_paused_socket_is_not_rebound :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 8, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer loop_destroy(&l)
		probe: Pause_Probe
		l.user_data = &probe
		left := Context{on_open = probe_open}
		right := Context{on_open = probe_open, on_data = probe_data}
		taker := Context{on_data = probe_data}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, .None) {
			return
		}
		_ = a
		testing.expect_value(t, loop_run_once(&l, 100), .None)
		testing.expect_value(t, pause_read(&l, b), .None)
		testing.expect(t, !can_rebind(&l, b, &taker), "a paused socket must be refused")
		testing.expect_value(t, rebind(&l, b, &taker), Error.Invalid)
		testing.expect(t, context_of(&l, b) == &right, "the owner is unchanged")
		testing.expect_value(t, resume_read(&l, b), .None)
		testing.expect(t, can_rebind(&l, b, &taker), "a resumed socket is accepted")
		testing.expect_value(t, rebind(&l, b, &taker), Error.None)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

@(test)
test_ext_capacity :: proc(t: ^testing.T) {
	l: Loop
	testing.expect_value(t, ext_capacity(&l), 0)
	err := loop_init(&l, 4, 40)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer loop_destroy(&l)
		testing.expect(t, ext_capacity(&l) >= 40, "the capacity covers the requested extension")
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

// The peer closes while the reader is paused. Every waiting byte and then the end arrive after resume.
@(test)
test_peer_close_during_pause_keeps_bytes :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 8, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer loop_destroy(&l)
		probe: Pause_Probe
		l.user_data = &probe
		left := Context{max_backpressure = 1 << 16}
		right := Context{on_data = probe_data, on_end = probe_end, on_close = probe_close}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, .None) {
			return
		}
		for _ in 0 ..< 3 {
			testing.expect_value(t, loop_run_once(&l, 10), .None)
		}
		testing.expect_value(t, pause_read(&l, b), .None)
		data: [10000]u8
		n, werr := write(&l, a, data[:])
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, n, len(data))
		close(&l, a)
		for _ in 0 ..< 10 {
			testing.expect_value(t, loop_run_once(&l, 5), .None)
		}
		testing.expect_value(t, probe.closes, 0)
		testing.expect_value(t, probe.got, 0)
		testing.expect_value(t, resume_read(&l, b), .None)
		for _ in 0 ..< 10 {
			testing.expect_value(t, loop_run_once(&l, 5), .None)
		}
		testing.expect_value(t, probe.got, len(data))
		testing.expect_value(t, probe.ends, 1)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

// A hang-up during a pause does not wake the loop: the turns take their whole wait time.
@(test)
test_peer_close_during_pause_does_not_spin :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 8, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer loop_destroy(&l)
		probe: Pause_Probe
		l.user_data = &probe
		left := Context{max_backpressure = 1 << 16}
		right := Context{on_data = probe_data, on_end = probe_end, on_close = probe_close}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, .None) {
			return
		}
		for _ in 0 ..< 3 {
			testing.expect_value(t, loop_run_once(&l, 10), .None)
		}
		testing.expect_value(t, pause_read(&l, b), .None)
		msg: [100]u8
		_, _ = write(&l, a, msg[:])
		close(&l, a)
		start := time.tick_now()
		for _ in 0 ..< 5 {
			testing.expect_value(t, loop_run_once(&l, 20), .None)
		}
		waited := time.tick_since(start)
		testing.expect(t, waited >= 90 * time.Millisecond, "the loop sleeps while the reader is paused")
		testing.expect_value(t, resume_read(&l, b), .None)
		for _ in 0 ..< 5 {
			testing.expect_value(t, loop_run_once(&l, 10), .None)
		}
		testing.expect_value(t, probe.got, len(msg))
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

// A paused socket that must wait to write goes back to the poller, drains, and may leave it again.
@(test)
test_paused_socket_drains_a_large_write :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 8, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer loop_destroy(&l)
		probe: Pause_Probe
		l.user_data = &probe
		sink := Context{on_data = probe_data}
		paused := Context{max_backpressure = 8 << 20, on_data = probe_data}
		a, b, perr := socket_pair(&l, &sink, &paused)
		if !testing.expect_value(t, perr, .None) {
			return
		}
		_ = a
		for _ in 0 ..< 3 {
			testing.expect_value(t, loop_run_once(&l, 10), .None)
		}
		testing.expect_value(t, pause_read(&l, b), .None)
		big := make([]u8, 4 << 20)
		defer delete(big)
		n, werr := write(&l, b, big)
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, n, len(big))
		for _ in 0 ..< 400 {
			testing.expect_value(t, loop_run_once(&l, 5), .None)
			if probe.got == len(big) {
				break
			}
		}
		testing.expect_value(t, probe.got, len(big))
		testing.expect_value(t, queued_bytes(&l, b), 0)
		testing.expect_value(t, resume_read(&l, b), .None)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}
