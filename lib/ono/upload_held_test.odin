package ono

import "core:fmt"
import "core:net"
import "core:sync"
import "core:testing"
import "core:time"

// held_up_piece counts the bytes and, in the error tests, refuses the first piece.
@(private = "file")
held_up_piece :: proc(c: ^Ctx(Hold_State), data: []u8) -> Res {
	sync.atomic_add(&c.app.up_bytes, len(data))
	if c.app.up_error {
		return text(400, "no")
	}
	return nil
}

// held_up_end answers ok only when all three bytes arrived.
@(private = "file")
held_up_end :: proc(c: ^Ctx(Hold_State)) -> Res {
	if sync.atomic_load(&c.app.up_bytes) == 3 {
		return text(200, "ok")
	}
	return text(500, "wrong size")
}

// held_up_cut counts the cleanup calls of the held-upload tests.
@(private = "file")
held_up_cut :: proc(c: ^Ctx(Hold_State)) {
	sync.atomic_add(&c.app.up_cuts, 1)
}

// held_upload_app makes the held-answer upload app of one test.
@(private = "file")
held_upload_app :: proc(state: Hold_State) -> App(Hold_State) {
	app := app_init(Hold_State, state)
	use(&app, hold_mw)
	_ = post_upload(&app, "/upload", Upload(Hold_State){
		piece = held_up_piece,
		end = held_up_end,
		cut = held_up_cut,
	})
	return app
}

@(test)
test_upload_held_answer_released_later :: proc(t: ^testing.T) {
	app := held_upload_app(Hold_State{delay_ms = 600, mode = 1})
	defer app_destroy(&app)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second), "no hook held the answer") {
		return
	}
	testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 100 * time.Millisecond) == nil)
	body: [64]u8
	_, _, early := wire_read_answer(&client, body[:])
	testing.expect(t, !early, "the answer went out while it was held")
	testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 3 * time.Second) == nil)
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
	buf: [32]u8
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.release_ok, "the held answer was not released")
	testing.expect_value(t, hold_wait_fin(&app.state, buf[:], 1).fin_calls, 1)
	testing.expect_value(t, sync.atomic_load(&app.state.up_cuts), 0)
}

@(test)
test_upload_held_error_answer_discards_after_release :: proc(t: ^testing.T) {
	app := held_upload_app(Hold_State{delay_ms = 400, mode = 1, up_error = true})
	defer app_destroy(&app)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\nabc"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second), "no hook held the answer") {
		return
	}
	testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 100 * time.Millisecond) == nil)
	body: [64]u8
	_, _, early := wire_read_answer(&client, body[:])
	testing.expect(t, !early, "the error answer went out while it was held")
	testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 3 * time.Second) == nil)
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 400)
	testing.expect_value(t, answer, "no")
	testing.expect_value(t, sync.atomic_load(&app.state.up_cuts), 1)
	// The rest of the body is discarded after the answer, then the connection closes.
	rest := make([]u8, 97)
	defer delete(rest)
	for &b in rest {
		b = 'x'
	}
	testing.expect(t, client_send_str(&client, string(rest)))
	_, still_open := client_read_byte(&client)
	testing.expect(t, !still_open, "the connection stayed open after the discarded body")
	fin := hold_wait_fin(&app.state, body[:], 1)
	testing.expect_value(t, fin.fin_status, 400)
}

@(test)
test_upload_held_client_leaves :: proc(t: ^testing.T) {
	app := held_upload_app(Hold_State{delay_ms = 60_000, mode = 1, up_error = true})
	defer app_destroy(&app)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\nabc"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second), "no hook held the answer") {
		client_close(&client)
		return
	}
	// A zero linger makes close send a reset, so the loop sees the client leave.
	_ = net.set_option(client.sock, .Linger, time.Duration(0))
	client_close(&client)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second), "the held upload did not hear that the client left") {
		return
	}
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 499)
	testing.expect_value(t, snap.order, "H")
	testing.expect_value(t, sync.atomic_load(&app.state.up_cuts), 1)
	testing.expect(t, !hold_stale(&app.state), "a stale release must return false")
}

@(test)
test_upload_held_answer_timeout :: proc(t: ^testing.T) {
	app := held_upload_app(Hold_State{delay_ms = 60_000, mode = 1})
	app.options.late_timeout_seconds = 1
	defer app_destroy(&app)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	body: [64]u8
	status, _, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 503)
	fin := hold_wait_fin(&app.state, body[:], 1)
	testing.expect_value(t, fin.fin_calls, 1)
	testing.expect_value(t, fin.fin_status, 503)
	testing.expect_value(t, sync.atomic_load(&app.state.up_cuts), 0)
}

@(private = "file")
Upload_LateAfter_Outer :: struct {
	ready: sync.Sema,
}

@(private = "file")
Upload_LateAfter_Inner :: struct {
	bytes: int, // Atomic.
	bad:   int, // Atomic: pieces that saw the wrong context.
}

// upload_late_after_mw answers later from a timer, then runs the chain.
@(private = "file")
upload_late_after_mw :: proc(c: ^Ctx(Upload_LateAfter_Outer)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return text(503, "busy")
	}
	_ = late_run_after(late, 30, proc(c2: ^Ctx(Upload_LateAfter_Outer), data: rawptr) -> Res {
		_ = data
		return next(c2)
	})
	sync.sema_post(&c.app.ready)
	return later()
}

@(test)
test_mounted_upload_after_late_after_outer_middleware :: proc(t: ^testing.T) {
	inner := app_init(Upload_LateAfter_Inner, Upload_LateAfter_Inner{})
	defer app_destroy(&inner)
	callbacks := Upload(Upload_LateAfter_Inner){
		piece = proc(c: ^Ctx(Upload_LateAfter_Inner), data: []u8) -> Res {
			sync.atomic_add(&c.app.bytes, len(data))
			if !(c._env == &c._root._env && c._env != nil && c._env.late.reserve != nil && c.path == "/upload") {
				sync.atomic_add(&c.app.bad, 1)
			}
			return nil
		},
		end = proc(c: ^Ctx(Upload_LateAfter_Inner)) -> Res {
			if sync.atomic_load(&c.app.bytes) == 3 && sync.atomic_load(&c.app.bad) == 0 {
				return text(200, "inner")
			}
			return text(500, "wrong context")
		},
	}
	if !testing.expect(t, post_upload(&inner, "/upload", callbacks)) {
		return
	}
	outer := app_init(Upload_LateAfter_Outer, Upload_LateAfter_Outer{})
	defer app_destroy(&outer)
	use(&outer, upload_late_after_mw)
	if !testing.expect(t, mount(&outer, "/api", &inner)) {
		return
	}
	rs, serr := start(&outer, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /api/upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	body: [64]u8
	status, answer, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "inner")
}

// Upload_Big_State counts one big upload byte by byte on the loop thread.
@(private = "file")
Upload_Big_State :: struct {
	pos:        int,
	want:       int,
	mismatches: int, // Atomic.
}

// upload_session_like_mw defers like a Redis session load, then runs the chain.
@(private = "file")
upload_session_like_mw :: proc(c: ^Ctx(Upload_Big_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return text(503, "busy")
	}
	_ = late_run_after(late, 75, proc(c2: ^Ctx(Upload_Big_State), data: rawptr) -> Res {
		_ = data
		return next(c2)
	})
	return later()
}

// upload_big_pattern is the expected byte at one position of the big upload.
@(private = "file")
upload_big_pattern :: proc(pos: int) -> u8 {
	return u8((pos * 31 + 7) % 251)
}

@(test)
test_upload_big_after_session_like_middleware :: proc(t: ^testing.T) {
	const_n :: 700003
	app := app_init(Upload_Big_State, Upload_Big_State{want = const_n}, App_Options{max_body_bytes = 4 * 1024 * 1024})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Big_State){
		piece = proc(c: ^Ctx(Upload_Big_State), data: []u8) -> Res {
			for b in data {
				if b != upload_big_pattern(c.app.pos) {
					sync.atomic_add(&c.app.mismatches, 1)
				}
				c.app.pos += 1
			}
			return nil
		},
		end = proc(c: ^Ctx(Upload_Big_State)) -> Res {
			if c.app.pos == c.app.want && sync.atomic_load(&c.app.mismatches) == 0 {
				return text(200, "big ok")
			}
			return text(500, "wrong content")
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks, Upload_Options{}, upload_session_like_mw)) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	body := make([]u8, const_n)
	defer delete(body)
	for i in 0 ..< const_n {
		body[i] = upload_big_pattern(i)
	}
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	head := fmt.aprintf("POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n", const_n)
	defer delete(head)
	testing.expect(t, client_send_str(&client, head))
	testing.expect(t, client_send_str(&client, string(body)))
	answer: [64]u8
	status, text_answer, ok := wire_read_answer(&client, answer[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, text_answer, "big ok")
	testing.expect_value(t, sync.atomic_load(&app.state.mismatches), 0)
}
