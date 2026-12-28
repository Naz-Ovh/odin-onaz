package main

import "core:strings"
import "core:testing"
import "onaz:ono"
import tw "onaz:../examples/realtime/testws"

// seg_bytes builds one segment wire message.
seg_bytes :: proc(x0, y0, x1, y1: u16, color: u8) -> [10]u8 {
	out: [10]u8
	out[0] = 's'
	put16(out[:], 1, x0)
	put16(out[:], 3, y0)
	put16(out[:], 5, x1)
	put16(out[:], 7, y1)
	out[9] = color
	return out
}

// cursor_bytes builds one cursor wire message.
cursor_bytes :: proc(x, y: u16) -> [5]u8 {
	out: [5]u8
	out[0] = 'c'
	put16(out[:], 1, x)
	put16(out[:], 3, y)
	return out
}

// bytes_eq tells whether two byte slices are equal.
bytes_eq :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for v, i in a {
		if v != b[i] {
			return false
		}
	}
	return true
}

// wait_binary reads frames until one binary payload equals want.
wait_binary :: proc(t: ^testing.T, c: ^tw.Cli, want: []u8, what: string) {
	for _ in 0 ..< 100 {
		opcode, payload, ok := tw.read_frame(c)
		testing.expect(t, ok, "a frame arrives")
		if !ok {
			return
		}
		if opcode == 9 || opcode == 10 {
			continue
		}
		testing.expectf(t, opcode == 2, "expected binary for %s, got opcode %d", what, opcode)
		if opcode == 2 && bytes_eq(payload, want) {
			return
		}
	}
	testing.expectf(t, false, "binary %s never arrived", what)
}

@(test)
test_whiteboard_segments_cursors_replay_and_clear :: proc(t: ^testing.T) {
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	setup(&app)
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)

	status, body := tw.http_get(t, rs.port, "/")
	testing.expect_value(t, status, 200)
	testing.expect(t, strings.contains(body, "<title>Whiteboard</title>"), "whiteboard page served")
	delete(body)

	a, aok := tw.open(t, rs.port, "/board/1")
	defer tw.close(&a)
	b, bok := tw.open(t, rs.port, "/board/1")
	defer tw.close(&b)
	if !aok || !bok {
		return
	}

	// Joining is not finished when the handshake is. The first segment reaches b live or as
	// replay, and after it both are in.
	first := seg_bytes(1, 2, 3, 4, 1)
	tw.send_binary(t, &a, first[:])
	first_op, first_msg, first_ok := tw.read_frame(&b)
	testing.expect(t, first_ok && first_op == 2 && len(first_msg) > 0, "first segment arrives")

	seg := seg_bytes(100, 50, 200, 80, 2)
	tw.send_binary(t, &a, seg[:])
	wait_binary(t, &b, seg[:], "live segment")

	cur := cursor_bytes(300, 120)
	tw.send_binary(t, &a, cur[:])
	opcode, payload, ok := tw.read_frame(&b)
	testing.expect(t, ok && opcode == 2, "cursor frame arrives")
	testing.expect_value(t, len(payload), 7)
	if len(payload) == 7 {
		testing.expect_value(t, payload[0], u8('c'))
		testing.expect_value(t, get16(payload, 3), u16(300))
		testing.expect_value(t, get16(payload, 5), u16(120))
		testing.expect(t, get16(payload, 1) >= 1, "cursor carries a member id")
	}

	c, cok := tw.open(t, rs.port, "/board/1")
	defer tw.close(&c)
	if cok {
		// The newcomer gets the whole drawing as one 'd' message with both records.
		drawing: [21]u8
		drawing[0] = 'd'
		put16(drawing[:], 1, 2)
		copy(drawing[3:], first[1:])
		copy(drawing[12:], seg[1:])
		wait_binary(t, &c, drawing[:], "replayed drawing")
	}

	bad := seg_bytes(900, 10, 950, 10, 1)
	tw.send_binary(t, &a, bad[:])
	tw.set_timeout_ms(&b, 500)
	_, _, bad_got := tw.read_frame(&b)
	testing.expect(t, !bad_got, "out of bounds segment refused")
	tw.set_timeout_ms(&b, 5000)

	clear_msg := [1]u8{'x'}
	tw.send_binary(t, &a, clear_msg[:])
	wait_binary(t, &b, clear_msg[:], "clear")

	d, dok := tw.open(t, rs.port, "/board/1")
	defer tw.close(&d)
	if dok {
		tw.set_timeout_ms(&d, 700)
		_, _, got := tw.read_frame(&d)
		testing.expect(t, !got, "cleared board replays nothing")
	}
}
