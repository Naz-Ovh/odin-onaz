package ono

import "onaz:ono/middleware"
import "core:sync"
import "core:testing"
import "core:time"

@(private = "file")
Upload_Outer_State :: struct {
	padding: [32]u64,
	ready: sync.Sema,
	late: Late(Upload_Outer_State),
}

@(private = "file")
Upload_Inner_State :: struct {
	bytes: int,
	cuts: int,
}

@(test)
test_mounted_upload_uses_inner_state :: proc(t: ^testing.T) {
	inner := app_init(Upload_Inner_State, Upload_Inner_State{})
	defer app_destroy(&inner)
	callbacks := Upload(Upload_Inner_State){
		piece = proc(c: ^Ctx(Upload_Inner_State), data: []u8) -> Res {
			c.app.bytes += len(data)
			return nil
		},
		end = proc(c: ^Ctx(Upload_Inner_State)) -> Res {
			if c.app.bytes == 3 && c.path == "/upload" && c._env == &c._root._env {
				return text(200, "inner")
			}
			return text(500, "wrong context")
		},
	}
	if !testing.expect(t, post_upload(&inner, "/upload", callbacks)) {
		return
	}
	outer := app_init(Upload_Outer_State, Upload_Outer_State{})
	defer app_destroy(&outer)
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

@(test)
test_mounted_upload_override_cuts_inner_state :: proc(t: ^testing.T) {
	inner := app_init(Upload_Inner_State, Upload_Inner_State{})
	defer app_destroy(&inner)
	callbacks := Upload(Upload_Inner_State){
		cut = proc(c: ^Ctx(Upload_Inner_State)) {
			// Sequential consistency publishes the callback to the test thread.
			sync.atomic_add(&c.app.cuts, 1)
		},
	}
	if !testing.expect(t, post_upload(&inner, "/upload", callbacks)) {
		return
	}
	outer := app_init(Upload_Outer_State, Upload_Outer_State{})
	defer app_destroy(&outer)
	use(&outer, proc(c: ^Ctx(Upload_Outer_State)) -> Res {
		_ = next(c)
		return text(403, "override")
	})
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
	testing.expect(t, client_send_str(&client, "POST /api/upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\na"))
	body: [64]u8
	status, _, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 403)
	testing.expect_value(t, sync.atomic_load(&inner.state.cuts), 1)
}

@(test)
test_mounted_upload_after_deferred_outer_middleware :: proc(t: ^testing.T) {
	inner := app_init(Upload_Inner_State, Upload_Inner_State{})
	defer app_destroy(&inner)
	callbacks := Upload(Upload_Inner_State){
		piece = proc(c: ^Ctx(Upload_Inner_State), data: []u8) -> Res {
			c.app.bytes += len(data)
			return nil
		},
		end = proc(c: ^Ctx(Upload_Inner_State)) -> Res {
			if c.app.bytes == 3 && c.path == "/upload" && c._env == &c._root._env {
				return text(200, "inner")
			}
			return text(500, "wrong context")
		},
	}
	if !testing.expect(t, post_upload(&inner, "/upload", callbacks)) {
		return
	}
	outer := app_init(Upload_Outer_State, Upload_Outer_State{})
	defer app_destroy(&outer)
	use(&outer, proc(c: ^Ctx(Upload_Outer_State)) -> Res {
		late, ok := defer_reply(c, 5)
		if !ok {
			return text(503, "busy")
		}
		c.app.late = late
		sync.sema_post(&c.app.ready)
		return later()
	})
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
	if !testing.expect(t, sync.sema_wait_with_timeout(&outer.state.ready, 2 * time.Second)) {
		return
	}
	testing.expect(t, late_run(outer.state.late, proc(c: ^Ctx(Upload_Outer_State), data: rawptr) -> Res {
		_ = data
		return next(c)
	}))
	body: [64]u8
	status, answer, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "inner")
}

@(test)
test_mounted_upload_respects_outer_body_limit :: proc(t: ^testing.T) {
	inner := app_init(Upload_Inner_State, Upload_Inner_State{})
	defer app_destroy(&inner)
	if !testing.expect(t, post_upload(&inner, "/upload", Upload(Upload_Inner_State){})) {
		return
	}
	outer := app_init(Upload_Outer_State, Upload_Outer_State{})
	defer app_destroy(&outer)
	use(&outer, middleware.Body_Limit{max_bytes = 2, message = "outer limit"})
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
	testing.expect(t, client_send_str(&client, "POST /api/upload HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n"))
	body: [64]u8
	status, answer, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 413)
	testing.expect_value(t, answer, "outer limit")
}
