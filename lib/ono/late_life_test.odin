package ono

import "core:mem"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private = "file")
Late_Life_State :: struct {
	mu:        sync.Mutex,
	late:      Late(Late_Life_State),
	has:       bool,
	ready:     sync.Sema,
	go:        sync.Sema,
	done:      sync.Sema,
	ans_count: int,
	fin_count: int,
	fin_status: u16,
	run_ok:    bool,
}

@(private = "file")
late_life_ans :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	st := cast(^Late_Life_State)data
	st.ans_count += 1
}

@(private = "file")
late_life_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Late_Life_State)data
	st.fin_count += 1
	st.fin_status = status
	sync.sema_post(&st.done)
}

@(private = "file")
late_life_handler :: proc(c: ^Ctx(Late_Life_State)) -> Res {
	secs := 1 if c.path == "/timeout" else 30
	late, ok := defer_reply(c, secs)
	if !ok {
		return err(503, "busy")
	}
	_ = on_answer(c, late_life_ans, c.app)
	_ = on_finish(c, late_life_fin, c.app)
	if c.path == "/timeout" {
		return later()
	}
	sync.mutex_lock(&c.app.mu)
	c.app.late = late
	c.app.has = true
	sync.mutex_unlock(&c.app.mu)
	sync.sema_post(&c.app.ready)
	sync.sema_post(&c.app.go)
	return later()
}

@(test)
test_late_timeout_504_runs_answer_and_finish_once :: proc(t: ^testing.T) {
	app := app_init(Late_Life_State, Late_Life_State{})
	defer app_destroy(&app)
	get(&app, "/timeout", late_life_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 2500})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/timeout")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 504)
	testing.expect_value(t, string(a.body), "Gateway Timeout")
	testing.expect_value(t, app.state.ans_count, 1)
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 504)
}

@(test)
test_late_client_leave_ends_with_finish_499 :: proc(t: ^testing.T) {
	app := app_init(Late_Life_State, Late_Life_State{})
	defer app_destroy(&app)
	get(&app, "/abort", late_life_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, client_send_str(&c, "GET /abort HTTP/1.1\r\nHost: x\r\n\r\n"))
	// Wait until the handler has reserved the late answer, then leave.
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		client_close(&c)
		return
	}
	// A zero linger makes close send a reset, so the loop sees the client leave.
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(&c)
	time.sleep(20 * time.Millisecond)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.done, 2 * time.Second)) {
		return
	}
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 499)
	testing.expect_value(t, app.state.ans_count, 0)
	sync.mutex_lock(&app.state.mu)
	late := app.state.late
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, late_gone(late), "late value must be gone after client left")
	testing.expect(t, !late_run(late, proc(c: ^Ctx(Late_Life_State), d: rawptr) -> Res {
		_ = c
		_ = d
		return text(200, "late")
	}), "late_run must refuse a gone answer")
}

@(test)
test_late_stop_ends_with_finish_503 :: proc(t: ^testing.T) {
	app := app_init(Late_Life_State, Late_Life_State{})
	defer app_destroy(&app)
	get(&app, "/wait", late_life_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		stop(&rs)
		return
	}
	testing.expect(t, client_send_str(&c, "GET /wait HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		client_close(&c)
		stop(&rs)
		return
	}
	stop(&rs)
	client_close(&c)
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 503)
	testing.expect_value(t, app.state.ans_count, 0)
	sync.mutex_lock(&app.state.mu)
	late := app.state.late
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, late_gone(late))
}

@(private = "file")
late_shutdown_answer_thread :: proc(data: rawptr) {
	st := cast(^Late_Life_State)data
	if !sync.sema_wait_with_timeout(&st.go, 2 * time.Second) {
		return
	}
	time.sleep(30 * time.Millisecond)
	sync.mutex_lock(&st.mu)
	late := st.late
	sync.mutex_unlock(&st.mu)
	st.run_ok = late_run(late, proc(c: ^Ctx(Late_Life_State), d: rawptr) -> Res {
		_ = d
		return text(200, "shutdown-ok")
	})
	sync.sema_post(&st.done)
}

@(private = "file")
Late_Client_Result :: struct {
	port: int,
	res:  Test_Response,
}

@(private = "file")
late_shutdown_client_thread :: proc(data: rawptr) {
	out := cast(^Late_Client_Result)data
	out.res = raw_request(out.port, "GET /wait HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
}

@(test)
test_late_shutdown_waits_for_late_answer :: proc(t: ^testing.T) {
	app := app_init(Late_Life_State, Late_Life_State{})
	defer app_destroy(&app)
	get(&app, "/wait", late_life_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	out := Late_Client_Result{port = rs.port}
	cth := thread.create_and_start_with_data(rawptr(&out), late_shutdown_client_thread)
	ath := thread.create_and_start_with_data(rawptr(&app.state), late_shutdown_answer_thread)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		stop(&rs)
		thread.join(cth)
		thread.destroy(cth)
		thread.join(ath)
		thread.destroy(ath)
		return
	}
	clean := shutdown(&rs, 2)
	thread.join(cth)
	thread.destroy(cth)
	thread.join(ath)
	thread.destroy(ath)
	testing.expect(t, app.state.run_ok, "late_run was refused")
	testing.expect(t, clean, "shutdown ended before the late answer")
	testing.expect_value(t, out.res.status, 200)
	testing.expect_value(t, string(out.res.body[:out.res.body_len]), "shutdown-ok")
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 200)
}

@(test)
test_late_shutdown_timeout_ends_with_finish_503 :: proc(t: ^testing.T) {
	app := app_init(Late_Life_State, Late_Life_State{})
	defer app_destroy(&app)
	get(&app, "/wait", late_life_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	out := Late_Client_Result{port = rs.port}
	cth := thread.create_and_start_with_data(rawptr(&out), late_shutdown_client_thread)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		stop(&rs)
		thread.join(cth)
		thread.destroy(cth)
		return
	}
	clean := shutdown(&rs, 1)
	thread.join(cth)
	thread.destroy(cth)
	testing.expect(t, !clean, "shutdown must report the time limit")
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 503)
	testing.expect_value(t, app.state.ans_count, 0)
}

@(test)
test_end_with_waiting_answer_leaks_nothing :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	app := app_init(Late_Life_State, Late_Life_State{}, allocator = alloc)
	get(&app, "/wait", late_life_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 15}, allocator = alloc)
	if !testing.expect_value(t, err, .None) {
		app_destroy(&app)
		return
	}
	a := test_send(client, "GET", "/wait")
	testing.expect_value(t, a.error, Test_Error.Timeout)
	test_end(client)
	app_destroy(&app)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}
