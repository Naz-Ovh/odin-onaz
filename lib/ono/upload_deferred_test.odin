package ono

import "core:sync"
import "core:net"
import "core:testing"
import "core:time"

@(private = "file")
Deferred_Upload_State :: struct {
	ready: sync.Sema,
	pause_ready: sync.Sema,
	late: Late(Deferred_Upload_State),
	upload_late: Late(Deferred_Upload_State),
	pause_ok: bool,
	bytes: int,
	cuts: int,
	expected: int,
}

@(private = "file")
deferred_upload_middleware :: proc(c: ^Ctx(Deferred_Upload_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return text(503, "busy")
	}
	c.app.late = late
	sync.sema_post(&c.app.ready)
	return later()
}

@(test)
test_upload_deferred_middleware :: proc(t: ^testing.T) {
	requests := [4]string{
		"POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nExpect: 100-continue\r\n\r\n",
		"POST /upload HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n",
		"POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n",
		"POST /upload HTTP/1.1\r\nHost: x\r\n\r\n",
	}
	for request, i in requests {
		app := app_init(Deferred_Upload_State, Deferred_Upload_State{expected = 3 if i < 2 else 0})
		callbacks := Upload(Deferred_Upload_State){
			piece = proc(c: ^Ctx(Deferred_Upload_State), data: []u8) -> Res {
				c.app.bytes += len(data)
				return nil
			},
			end = proc(c: ^Ctx(Deferred_Upload_State)) -> Res {
				if c.app.bytes != c.app.expected {
					return text(500, "wrong size")
				}
				return text(200, "ok")
			},
		}
		if !testing.expect(t, post_upload(&app, "/upload", callbacks, Upload_Options{}, deferred_upload_middleware)) {
			app_destroy(&app)
			return
		}
		rs, serr := start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, serr, .None) {
			app_destroy(&app)
			return
		}
		client, connected := client_dial(rs.port)
		if !testing.expect(t, connected) {
			stop(&rs)
			app_destroy(&app)
			return
		}
		testing.expect(t, client_send_str(&client, request))
		if testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
			testing.expect(t, late_run(app.state.late, proc(c: ^Ctx(Deferred_Upload_State), data: rawptr) -> Res {
				_ = data
				return next(c)
			}))
			body: [64]u8
			if i == 0 {
				status, _, read_ok := wire_read_answer(&client, body[:])
				testing.expect(t, read_ok)
				testing.expect_value(t, status, 100)
				testing.expect(t, client_send_str(&client, "abc"))
			}
			status, answer, read_ok := wire_read_answer(&client, body[:])
			testing.expect(t, read_ok)
			testing.expect_value(t, status, 200)
			testing.expect_value(t, answer, "ok")
		}
		client_close(&client)
		stop(&rs)
		app_destroy(&app)
	}
}

@(test)
test_upload_deferred_refusal_precedes_continue :: proc(t: ^testing.T) {
	app := app_init(Deferred_Upload_State, Deferred_Upload_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_upload(&app, "/upload", Upload(Deferred_Upload_State){}, Upload_Options{}, deferred_upload_middleware)) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nExpect: 100-continue\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		return
	}
	testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 100 * time.Millisecond) == nil)
	body: [64]u8
	_, _, early := wire_read_answer(&client, body[:])
	testing.expect(t, !early, "the server answered before the middleware decision")
	testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 3 * time.Second) == nil)
	testing.expect(t, late_run(app.state.late, proc(c: ^Ctx(Deferred_Upload_State), data: rawptr) -> Res {
		_, _ = c, data
		return text(401, "no")
	}))
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 401)
	testing.expect_value(t, answer, "no")
}

@(test)
test_upload_deferred_middleware_overrides_begin :: proc(t: ^testing.T) {
	app := app_init(Deferred_Upload_State, Deferred_Upload_State{})
	defer app_destroy(&app)
	callbacks := Upload(Deferred_Upload_State){
		cut = proc(c: ^Ctx(Deferred_Upload_State)) {
			// Sequential consistency publishes cleanup to the test thread.
			sync.atomic_add(&c.app.cuts, 1)
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks, Upload_Options{}, deferred_upload_middleware)) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\na"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		return
	}
	testing.expect(t, late_run(app.state.late, proc(c: ^Ctx(Deferred_Upload_State), data: rawptr) -> Res {
		_ = data
		_ = next(c)
		return text(403, "override")
	}))
	body: [64]u8
	status, answer, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 403)
	testing.expect_value(t, answer, "override")
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 1)
}

@(test)
test_upload_deferred_begin_can_pause :: proc(t: ^testing.T) {
	app := app_init(Deferred_Upload_State, Deferred_Upload_State{})
	defer app_destroy(&app)
	callbacks := Upload(Deferred_Upload_State){
		begin = proc(c: ^Ctx(Deferred_Upload_State)) -> Res {
			c.app.upload_late, c.app.pause_ok = upload_pause(c)
			sync.sema_post(&c.app.pause_ready)
			return nil
		},
		piece = proc(c: ^Ctx(Deferred_Upload_State), data: []u8) -> Res {
			c.app.bytes += len(data)
			return nil
		},
		end = proc(c: ^Ctx(Deferred_Upload_State)) -> Res {
			if c.app.bytes == 3 {
				return text(200, "ok")
			}
			return text(500, "wrong size")
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks, Upload_Options{}, deferred_upload_middleware)) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nExpect: 100-continue\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		return
	}
	testing.expect(t, late_run(app.state.late, proc(c: ^Ctx(Deferred_Upload_State), data: rawptr) -> Res {
		_ = data
		return next(c)
	}))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.pause_ready, 2 * time.Second)) {
		return
	}
	testing.expect(t, app.state.pause_ok)
	body: [64]u8
	status, _, continue_ok := wire_read_answer(&client, body[:])
	testing.expect(t, continue_ok)
	testing.expect_value(t, status, 100)
	testing.expect(t, client_send_str(&client, "abc"))
	testing.expect(t, upload_resume(app.state.upload_late))
	final_status, answer, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, final_status, 200)
	testing.expect_value(t, answer, "ok")
}
