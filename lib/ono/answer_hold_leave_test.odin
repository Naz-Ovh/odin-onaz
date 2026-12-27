package ono

import "core:net"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono/middleware"

// hold_leave_check holds the answer of path, lets the client leave and expects one 499 finish.
@(private)
hold_leave_check :: proc(t: ^testing.T, app: ^App(Hold_State), path: string) {
	use(app, hold_mw)
	rs, ok := hold_start(t, app)
	if !ok {
		return
	}
	defer stop(&rs)
	c, cok := client_dial(rs.port)
	if !testing.expect(t, cok) {
		return
	}
	testing.expect(t, client_send_str(&c, "GET "))
	testing.expect(t, client_send_str(&c, path))
	testing.expect(t, client_send_str(&c, " HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 4 * time.Second), "no hook held the answer") {
		client_close(&c)
		return
	}
	// A zero linger makes close send a reset, so the loop sees the client leave.
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(&c)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second), "the held answer did not hear that the client left") {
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
test_answer_hold_late_client_leaves_499 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	defer app_destroy(&app)
	get(&app, "/late", hold_late_handler)
	hold_leave_check(t, &app, "/late")
}

@(test)
test_answer_hold_blocking_client_leaves_499 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	defer app_destroy(&app)
	get_blocking(&app, "/blocked", hold_blocking_handler)
	hold_leave_check(t, &app, "/blocked")
}

@(test)
test_answer_hold_timeout_client_leaves_499 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	app.options.late_timeout_seconds = 1
	defer app_destroy(&app)
	get(&app, "/never", hold_never_handler)
	hold_leave_check(t, &app, "/never")
}

// hold_slow_blocking_handler outlives its time limit and then still uses its request memory.
@(private)
hold_slow_blocking_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	buf, err := make([]u8, 4096, c.arena)
	if err != nil {
		return text(500, "no memory")
	}
	for i in 0 ..< 30 {
		for &b in buf {
			b = u8(i)
		}
		time.sleep(50 * time.Millisecond)
	}
	return text(200, string(buf[:5]))
}

@(test)
test_answer_hold_timeout_release_while_blocking_handler_runs :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 20})
	app.options.late_timeout_seconds = 1
	defer app_destroy(&app)
	use(&app, hold_mw)
	get_blocking(&app, "/slow", hold_slow_blocking_handler)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/slow")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 504)
	// The handler still runs. Requests that need slots and arenas must not get its memory.
	for _ in 0 ..< 12 {
		next_res := hold_get(rs.port, "/ok")
		testing.expect_value(t, next_res.status, 200)
		testing.expect_value(t, string(next_res.body[:next_res.body_len]), "hello")
		time.sleep(50 * time.Millisecond)
	}
	buf: [32]u8
	snap := hold_wait_fin(&app.state, buf[:], 13)
	testing.expect_value(t, snap.fin_calls, 13)
}

// hold_requeue_handler queues a second late_run from its callback, but answers at once.
@(private)
hold_requeue_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	_ = late_run(late, proc(c: ^Ctx(Hold_State), d: rawptr) -> Res {
		_ = d
		again, again_ok := defer_reply(c, 5)
		if !again_ok {
			return err(500, "no second defer")
		}
		_ = late_run(again, proc(c: ^Ctx(Hold_State), d: rawptr) -> Res {
			_, _ = c, d
			return text(500, "the queued run must not answer")
		})
		return text(200, "first")
	})
	return later()
}

@(test)
test_answer_hold_with_a_queued_late_run :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 0})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/twice", hold_requeue_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	for i in 0 ..< 40 {
		sync.mutex_lock(&app.state.mu)
		app.state.delay_ms = i64(i % 3)
		sync.mutex_unlock(&app.state.mu)
		res := hold_get(rs.port, "/twice")
		testing.expect(t, res.ok, "request failed")
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "first")
	}
	buf: [32]u8
	testing.expect_value(t, hold_wait_fin(&app.state, buf[:], 40).fin_calls, 40)
}

@(test)
test_answer_hold_proxy_error_answer :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 30})
	defer app_destroy(&app)
	use(&app, hold_mw)
	// Nothing listens on port 1, so the proxy answers 502 by itself, outside a late_run.
	get(&app, "/api/*rest", middleware.Proxy{targets = []string{"http://127.0.0.1:1"}})
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	for _ in 0 ..< 3 {
		res := hold_get(rs.port, "/api/x")
		testing.expect(t, res.ok, "request failed")
		testing.expect_value(t, res.status, 502)
		_, held := resp_header(&res, "X-Held")
		testing.expect(t, held, "the proxy answer was not held")
	}
	buf: [32]u8
	snap := hold_wait_fin(&app.state, buf[:], 3)
	testing.expect_value(t, snap.fin_calls, 3)
	testing.expect_value(t, snap.fin_status, 502)
}
