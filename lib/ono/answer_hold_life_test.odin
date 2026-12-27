package ono

import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private)
hold_stale :: proc(st: ^Hold_State) -> bool {
	sync.mutex_lock(&st.mu)
	hold := st.hold
	sync.mutex_unlock(&st.mu)
	return answer_release(hold)
}

@(test)
test_answer_hold_client_leaves_499 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	c, cok := client_dial(rs.port)
	if !testing.expect(t, cok) {
		return
	}
	testing.expect(t, client_send_str(&c, "GET /ok HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		client_close(&c)
		return
	}
	// A zero linger makes close send a reset, so the loop sees the client leave.
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(&c)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second)) {
		return
	}
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 499)
	testing.expect_value(t, snap.order, "H")
	testing.expect(t, !hold_stale(&app.state), "a stale release must return false")
}

@(test)
test_answer_hold_stop_503 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	c, cok := client_dial(rs.port)
	if !testing.expect(t, cok) {
		stop(&rs)
		return
	}
	testing.expect(t, client_send_str(&c, "GET /ok HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		client_close(&c)
		stop(&rs)
		return
	}
	stop(&rs)
	client_close(&c)
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 503)
	testing.expect(t, !hold_stale(&app.state), "a stale release must return false")
}

@(private)
Hold_Client_Result :: struct {
	port: int,
	res:  Test_Response,
}

// hold_client_thread runs one held request to completion on its own thread.
@(private)
hold_client_thread :: proc(data: rawptr) {
	out := cast(^Hold_Client_Result)data
	out.res = raw_request(out.port, "GET /ok HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
}

@(test)
test_answer_hold_shutdown_waits_for_release :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 200})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	out := Hold_Client_Result{port = rs.port}
	cth := thread.create_and_start_with_data(rawptr(&out), hold_client_thread)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		stop(&rs)
		thread.join(cth)
		thread.destroy(cth)
		return
	}
	clean := shutdown(&rs, 5)
	thread.join(cth)
	thread.destroy(cth)
	testing.expect(t, clean, "shutdown ended before the held answer went out")
	testing.expect_value(t, out.res.status, 200)
	testing.expect_value(t, string(out.res.body[:out.res.body_len]), "hello")
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 200)
}

@(test)
test_answer_hold_shutdown_timeout_503 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	out := Hold_Client_Result{port = rs.port}
	cth := thread.create_and_start_with_data(rawptr(&out), hold_client_thread)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		stop(&rs)
		thread.join(cth)
		thread.destroy(cth)
		return
	}
	clean := shutdown(&rs, 1)
	thread.join(cth)
	thread.destroy(cth)
	testing.expect(t, !clean, "shutdown must report the held answer wait")
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 503)
}

// A held answer on the test client ends with on_finish when the test ends: ending the test
// drops the client pair first, so the client leaving answers 499, as for a late answer.
@(test)
test_answer_hold_test_end_499 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 10})
	if !testing.expect_value(t, err, .None) {
		return
	}
	a := test_send(client, "GET", "/ok")
	testing.expect_value(t, a.error, Test_Error.Timeout)
	test_end(client)
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 499)
}
