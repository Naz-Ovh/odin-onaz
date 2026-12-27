package ono

import "onaz:ono/middleware"
import "core:strings"
import "core:testing"
import "core:sync"
import "core:time"

@(private = "file")
Upload_Abort_State :: struct {
	begun: int,
	cut:   int,
}

@(test)
test_upload_disconnect_cuts_once :: proc(t: ^testing.T) {
	app := app_init(Upload_Abort_State, Upload_Abort_State{})
	defer app_destroy(&app)
	ok := post_upload(&app, "/upload", Upload(Upload_Abort_State){
		begin = proc(c: ^Ctx(Upload_Abort_State)) -> Res {
			// Sequential consistency makes the callback visible to the test thread.
			sync.atomic_add(&c.app.begun, 1)
			return nil
		},
		cut = proc(c: ^Ctx(Upload_Abort_State)) {
			// Sequential consistency makes cleanup visible to the test thread.
			sync.atomic_add(&c.app.cut, 1)
		},
	})
	if !testing.expect(t, ok) {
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
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\n\r\na"))
	start_time := time.tick_now()
	for sync.atomic_load(&app.state.begun) == 0 && time.tick_since(start_time) < time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.begun), 1)
	client_close(&client)
	start_time = time.tick_now()
	for sync.atomic_load(&app.state.cut) == 0 && time.tick_since(start_time) < time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.cut), 1)
}

@(test)
test_upload_time_and_rate_cut :: proc(t: ^testing.T) {
	for opts in ([2]Upload_Options{{max_seconds = 1}, {min_bytes_per_second = 10}}) {
		app := app_init(Upload_Abort_State, Upload_Abort_State{})
		callbacks := Upload(Upload_Abort_State){
			cut = proc(c: ^Ctx(Upload_Abort_State)) {
				// Sequential consistency makes cleanup visible to the test thread.
				sync.atomic_add(&c.app.cut, 1)
			},
		}
		if !testing.expect(t, post_upload(&app, "/upload", callbacks, opts)) {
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
		testing.expect(t, net_set_timeout(&client, 10 * time.Second))
		testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\n\r\na"))
		body: [64]u8
		status, _, read_ok := wire_read_answer(&client, body[:])
		testing.expect(t, read_ok)
		testing.expect_value(t, status, 504)
		testing.expect_value(t, sync.atomic_load(&app.state.cut), 1)
		client_close(&client)
		stop(&rs)
		app_destroy(&app)
	}
}

@(test)
test_upload_without_framed_body :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Test_State){
		end = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			_ = c
			return text(200, "empty")
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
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
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\n\r\n"))
	body: [64]u8
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "empty")
}

@(private = "file")
Upload_Pause_State :: struct {
	late:  Late(Upload_Pause_State),
	ready: sync.Sema,
	ok:    bool,
	bytes: int,
	cuts:  int,
}

@(test)
test_upload_resume_from_thread :: proc(t: ^testing.T) {
	for pause_at_begin in ([2]bool{true, false}) {
		app := app_init(Upload_Pause_State, Upload_Pause_State{})
		callbacks := Upload(Upload_Pause_State){
			piece = proc(c: ^Ctx(Upload_Pause_State), data: []u8) -> Res {
				c.app.bytes += len(data)
				if c.path == "/piece" {
					c.app.late, c.app.ok = upload_pause(c)
					sync.sema_post(&c.app.ready)
				}
				return nil
			},
			end = proc(c: ^Ctx(Upload_Pause_State)) -> Res {
				if c.app.bytes == 3 {
					return text(200, "ok")
				}
				return text(500, "wrong size")
			},
		}
		path := "/piece"
		if pause_at_begin {
			path = "/begin"
			callbacks.begin = proc(c: ^Ctx(Upload_Pause_State)) -> Res {
				c.app.late, c.app.ok = upload_pause(c)
				sync.sema_post(&c.app.ready)
				return nil
			}
		}
		if !testing.expect(t, post_upload(&app, path, callbacks)) {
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
		if pause_at_begin {
			testing.expect(t, client_send_str(&client, "POST /begin HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nExpect: 100-continue\r\n\r\n3\r\nabc\r\n0\r\n\r\n"))
		} else {
			testing.expect(t, client_send_str(&client, "POST /piece HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
		}
		ready := sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)
		testing.expect(t, ready)
		if ready {
			testing.expect(t, app.state.ok)
			body: [64]u8
			if pause_at_begin {
				status, _, continue_ok := wire_read_answer(&client, body[:])
				testing.expect(t, continue_ok)
				testing.expect_value(t, status, 100)
			}
			testing.expect(t, upload_resume(app.state.late))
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
test_upload_continue_after_begin :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Test_State){
		end = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			_ = c
			return text(200, "ok")
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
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
	body: [64]u8
	status, _, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 100)
	testing.expect(t, client_send_str(&client, "abc"))
	final_status, answer, done := wire_read_answer(&client, body[:])
	testing.expect(t, done)
	testing.expect_value(t, final_status, 200)
	testing.expect_value(t, answer, "ok")
}

@(test)
test_upload_stop_and_shutdown_cut :: proc(t: ^testing.T) {
	for graceful in ([2]bool{false, true}) {
		app := app_init(Upload_Abort_State, Upload_Abort_State{})
		callbacks := Upload(Upload_Abort_State){
			begin = proc(c: ^Ctx(Upload_Abort_State)) -> Res {
				// Sequential consistency makes the callback visible to the test thread.
				sync.atomic_add(&c.app.begun, 1)
				return nil
			},
			cut = proc(c: ^Ctx(Upload_Abort_State)) {
				// Sequential consistency makes cleanup visible to the test thread.
				sync.atomic_add(&c.app.cut, 1)
			},
		}
		if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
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
		testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\n\r\na"))
		started := time.tick_now()
		for sync.atomic_load(&app.state.begun) == 0 && time.tick_since(started) < time.Second {
			time.sleep(time.Millisecond)
		}
		testing.expect_value(t, sync.atomic_load(&app.state.begun), 1)
		if graceful {
			testing.expect(t, !shutdown(&rs, 0))
		} else {
			stop(&rs)
		}
		testing.expect_value(t, sync.atomic_load(&app.state.cut), 1)
		client_close(&client)
		app_destroy(&app)
	}
}

@(test)
test_upload_body_limit_middleware :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Body_Limit{max_bytes = 2, message = "too large"})
	if !testing.expect(t, post_upload(&app, "/upload", Upload(Upload_Test_State){})) {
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
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n"))
	body: [64]u8
	status, answer, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 413)
	testing.expect_value(t, answer, "too large")
}

@(test)
test_upload_refusal_calls_cut :: proc(t: ^testing.T) {
	for refuse_begin in ([2]bool{true, false}) {
		app := app_init(Upload_Abort_State, Upload_Abort_State{})
		callbacks := Upload(Upload_Abort_State){
			piece = proc(c: ^Ctx(Upload_Abort_State), data: []u8) -> Res {
				_, _ = c, data
				return text(422, "piece")
			},
			cut = proc(c: ^Ctx(Upload_Abort_State)) {
				// Sequential consistency makes cleanup visible to the test thread.
				sync.atomic_add(&c.app.cut, 1)
			},
		}
		if refuse_begin {
			callbacks.begin = proc(c: ^Ctx(Upload_Abort_State)) -> Res {
				_ = c
				return text(403, "begin")
			}
		}
		if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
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
		testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\na"))
		body: [32]u8
		status, _, ok := wire_read_answer(&client, body[:])
		testing.expect(t, ok)
		testing.expect_value(t, status, 403 if refuse_begin else 422)
		testing.expect_value(t, sync.atomic_load(&app.state.cut), 1)
		client_close(&client)
		stop(&rs)
		app_destroy(&app)
	}
}

@(test)
test_upload_middleware_refuses_before_begin :: proc(t: ^testing.T) {
	app := app_init(Upload_Abort_State, Upload_Abort_State{})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Abort_State){
		begin = proc(c: ^Ctx(Upload_Abort_State)) -> Res {
			// Sequential consistency makes this visible to the test thread.
			sync.atomic_add(&c.app.begun, 1)
			return nil
		},
	}
	refuse := proc(c: ^Ctx(Upload_Abort_State)) -> Res {
		_ = c
		return text(401, "no")
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks, Upload_Options{}, refuse)) {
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
	body: [32]u8
	status, _, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 401)
	testing.expect_value(t, sync.atomic_load(&app.state.begun), 0)
}

@(private = "file")
Upload_Rate_State :: struct {
	late:   Late(Upload_Rate_State),
	ready:  sync.Sema,
	bytes:  int,
	paused: bool,
	cuts:   int,
}

@(test)
test_upload_rate_ignores_paused_time :: proc(t: ^testing.T) {
	app := app_init(Upload_Rate_State, Upload_Rate_State{})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Rate_State){
		piece = proc(c: ^Ctx(Upload_Rate_State), data: []u8) -> Res {
			c.app.bytes += len(data)
			if !c.app.paused {
				c.app.paused = true
				c.app.late, _ = upload_pause(c)
				sync.sema_post(&c.app.ready)
			}
			return nil
		},
		end = proc(c: ^Ctx(Upload_Rate_State)) -> Res {
			if c.app.bytes == 200 {
				return text(200, "ok")
			}
			return text(500, "wrong size")
		},
		cut = proc(c: ^Ctx(Upload_Rate_State)) {
			// Sequential consistency makes cleanup visible to the test thread.
			sync.atomic_add(&c.app.cuts, 1)
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks, Upload_Options{min_bytes_per_second = 50})) {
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
	testing.expect(t, net_set_timeout(&client, 10 * time.Second))
	first: [100]u8
	second: [100]u8
	for i in 0 ..< 100 {
		first[i] = 'a'
		second[i] = 'b'
	}
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 200\r\n\r\n"))
	testing.expect(t, client_send_str(&client, string(first[:])))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second)) {
		return
	}
	time.sleep(5 * time.Second)
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 0)
	testing.expect(t, upload_resume(app.state.late))
	time.sleep(2 * time.Second)
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 0)
	testing.expect(t, client_send_str(&client, string(second[:])))
	body: [64]u8
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 0)
}

@(test)
test_upload_stall_cut_by_body_timeout :: proc(t: ^testing.T) {
	app := app_init(Upload_Abort_State, Upload_Abort_State{}, App_Options{body_timeout_seconds = 1})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Abort_State){
		cut = proc(c: ^Ctx(Upload_Abort_State)) {
			// Sequential consistency makes cleanup visible to the test thread.
			sync.atomic_add(&c.app.cut, 1)
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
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
	testing.expect(t, net_set_timeout(&client, 10 * time.Second))
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\n\r\na"))
	body: [64]u8
	status, _, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 408)
	start_time := time.tick_now()
	for sync.atomic_load(&app.state.cut) == 0 && time.tick_since(start_time) < 3 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.cut), 1)
}

@(test)
test_upload_paused_ignores_body_timeout :: proc(t: ^testing.T) {
	app := app_init(Upload_Pause_State, Upload_Pause_State{}, App_Options{body_timeout_seconds = 1})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Pause_State){
		piece = proc(c: ^Ctx(Upload_Pause_State), data: []u8) -> Res {
			c.app.bytes += len(data)
			if c.app.bytes < 3 {
				c.app.late, c.app.ok = upload_pause(c)
				sync.sema_post(&c.app.ready)
			}
			return nil
		},
		end = proc(c: ^Ctx(Upload_Pause_State)) -> Res {
			if c.app.bytes == 3 {
				return text(200, "ok")
			}
			return text(500, "wrong size")
		},
		cut = proc(c: ^Ctx(Upload_Pause_State)) {
			// Sequential consistency makes cleanup visible to the test thread.
			sync.atomic_add(&c.app.cuts, 1)
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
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
	testing.expect(t, net_set_timeout(&client, 10 * time.Second))
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\n"))
	time.sleep(300 * time.Millisecond)
	testing.expect(t, client_send_str(&client, "a"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second)) {
		return
	}
	testing.expect(t, app.state.ok)
	time.sleep(6 * time.Second)
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 0)
	testing.expect(t, upload_resume(app.state.late))
	testing.expect(t, client_send_str(&client, "bc"))
	body: [64]u8
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 0)
}

@(private = "file")
Upload_Limit_State :: struct {
	found: int,
}

@(test)
test_upload_default_limit_skips_store :: proc(t: ^testing.T) {
	app := app_init(Upload_Limit_State, Upload_Limit_State{}, App_Options{max_body_bytes = 4})
	defer app_destroy(&app)
	// A Body_Limit on another route turns the app limit machinery on.
	get(&app, "/other", proc(c: ^Ctx(Upload_Limit_State)) -> Res {
		return text(200, "other")
	}, middleware.Body_Limit{max_bytes = 100, message = "other limit"})
	callbacks := Upload(Upload_Limit_State){
		begin = proc(c: ^Ctx(Upload_Limit_State)) -> Res {
			_, found := value(c, Upload_Resolved_Limit)
			if found {
				// Sequential consistency makes this visible to the test thread.
				sync.atomic_store(&c.app.found, 1)
			}
			return nil
		},
		end = proc(c: ^Ctx(Upload_Limit_State)) -> Res {
			_ = c
			return text(200, "ok")
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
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
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	body: [64]u8
	status, answer, read_ok := wire_read_answer(&client, body[:])
	client_close(&client)
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
	testing.expect_value(t, sync.atomic_load(&app.state.found), 0)
	client, connected = client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nabcde"))
	status, _, read_ok = wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 413)
	testing.expect_value(t, sync.atomic_load(&app.state.found), 0)
}

@(private = "file")
Mixed_State :: struct {}

@(private = "file")
mixed_echo :: proc(c: ^Ctx(Mixed_State)) -> Res {
	id := param(c, "id") or_return
	return text(200, strings.concatenate({id, ":", string(body(c))}, c.arena))
}

@(private = "file")
mixed_pong :: proc(c: ^Ctx(Mixed_State)) -> Res {
	_ = c
	return text(200, "pong")
}

@(test)
test_upload_app_mixed_routes :: proc(t: ^testing.T) {
	app := app_init(Mixed_State, Mixed_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_upload(&app, "/upload", Upload(Mixed_State){
		end = proc(c: ^Ctx(Mixed_State)) -> Res {
			_ = c
			return text(200, "up")
		},
	})) {
		return
	}
	post(&app, "/echo/:id", mixed_echo)
	post(&app, "/act", mixed_pong)
	get(&app, "/ping", mixed_pong)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	requests := [4]string{
		"POST /echo/abc HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhello",
		"POST /act HTTP/1.1\r\nHost: x\r\n\r\n",
		"GET /ping HTTP/1.1\r\nHost: x\r\n\r\n",
		"POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc",
	}
	answers := [4]string{"abc:hello", "pong", "pong", "up"}
	for i in 0 ..< 4 {
		client, connected := client_dial(rs.port)
		if !testing.expect(t, connected) {
			return
		}
		testing.expect(t, client_send_str(&client, requests[i]))
		body: [64]u8
		status, answer, read_ok := wire_read_answer(&client, body[:])
		client_close(&client)
		testing.expect(t, read_ok)
		testing.expect_value(t, status, 200)
		testing.expect_value(t, answer, answers[i])
	}
}
