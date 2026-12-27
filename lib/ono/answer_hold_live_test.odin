package ono

import "core:fmt"
import "core:net"
import "core:sync"
import "core:testing"
import "core:time"

@(private)
hold_get :: proc(port: int, path: string) -> Test_Response {
	buf: [512]u8
	raw := fmt.bprintf(buf[:], "GET %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", path)
	return raw_request(port, raw)
}

@(private)
hold_start :: proc(t: ^testing.T, app: ^App(Hold_State), loops := 1) -> (Running_Server(Hold_State), bool) {
	rs, err := start(app, "127.0.0.1", 0, loops)
	if !testing.expect_value(t, err, .None) {
		return rs, false
	}
	return rs, true
}

@(test)
test_answer_hold_normal_released_by_timer :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	post(&app, "/echo", hold_echo_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	began := time.tick_now()
	res := hold_get(rs.port, "/ok")
	elapsed := time.tick_since(began)
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "hello")
	v, has_v := resp_header(&res, "X-Held")
	testing.expect(t, has_v && v == "yes", "the header of the holding hook was lost")
	_, has_second := resp_header(&res, "X-Second")
	testing.expect(t, has_second, "the remaining hook did not run after release")
	testing.expect(t, elapsed >= 30 * time.Millisecond, "the answer went out before the timer")
	buf: [32]u8
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.held_ok && snap.timer_ok && snap.release_ok, "hold or timer release failed")
	testing.expect_value(t, snap.hold_calls, 1)
	testing.expect_value(t, snap.order, "HS")
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 200)
	// A held answer with a request body keeps the body for the answer.
	res = raw_request(rs.port, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nConnection: close\r\n\r\nworld")
	testing.expect(t, res.ok, "echo request failed")
	testing.expect_value(t, string(res.body[:res.body_len]), "world")
}

@(test)
test_answer_hold_error_and_error_handler :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 40})
	defer app_destroy(&app)
	use(&app, hold_mw)
	on_error(&app, hold_error_handler)
	get(&app, "/handled", hold_fail_handler)
	get(&app, "/plain", hold_fail_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/handled")
	testing.expect(t, res.ok, "handled request failed")
	testing.expect_value(t, res.status, 418)
	testing.expect_value(t, string(res.body[:res.body_len]), "handled")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the error handler answer was not held")
}

@(test)
test_answer_hold_plain_error_without_handler :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 40})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/plain", hold_fail_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/plain")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 418)
	testing.expect_value(t, string(res.body[:res.body_len]), "teapot")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the plain error answer was not held")
}

@(test)
test_answer_hold_late_answer_released_by_timer :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/late", hold_late_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/late")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "late-ok")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the late answer was not held")
	buf: [32]u8
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.release_ok && snap.fin_status == 200, "late hold release failed")
}

@(test)
test_answer_hold_blocking_answer_released_by_timer :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get_blocking(&app, "/blocked", hold_blocking_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/blocked")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "blocking-ok")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the blocking answer was not held")
	buf: [32]u8
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.held_ok && snap.release_ok, "blocking hold release failed")
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 200)
}

@(test)
test_answer_hold_timeout_answer_released_by_timer :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 80})
	app.options.late_timeout_seconds = 1
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/never", hold_never_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/never")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 504)
	testing.expect_value(t, string(res.body[:res.body_len]), "Gateway Timeout")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the timeout answer was not held")
	buf: [32]u8
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.release_ok, "the held timeout answer was not released")
	testing.expect_value(t, snap.fin_status, 504)
}

@(test)
test_answer_hold_time_limit_answers_503 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 60_000, mode = 1})
	app.options.late_timeout_seconds = 1
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/ok")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 503)
	testing.expect_value(t, string(res.body[:res.body_len]), "Service Unavailable")
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second)) {
		return
	}
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect_value(t, snap.order, "HS")
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 503)
}

// hold_first_hook holds only the first pipelined request.
@(private)
hold_first_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	if r.path != "/first" {
		return
	}
	st := cast(^Hold_State)data
	hold, hok := answer_hold(r)
	sync.mutex_lock(&st.mu)
	st.held_ok = hok
	st.hold_calls += 1
	if hok {
		st.hold = hold
		st.has_hold = true
	}
	sync.mutex_unlock(&st.mu)
	if hok {
		st.timer.data = rawptr(st)
		st.timer.run = hold_timer_run
		hold_arm_timer(st, r)
	}
}

// hold_first_mw is the pipelined test middleware: hold /first only, count finishes.
@(private)
hold_first_mw :: proc(c: ^Ctx(Hold_State)) -> Res {
	_ = on_answer(c, hold_first_hook, c.app)
	_ = on_finish(c, hold_finish_hook, c.app)
	return next(c)
}

@(private)
hold_find :: proc(buf: []u8, needle: string) -> int {
	if len(needle) == 0 || len(buf) < len(needle) {
		return -1
	}
	for i in 0 ..= len(buf) - len(needle) {
		match := true
		for j in 0 ..< len(needle) {
			if buf[i + j] != needle[j] {
				match = false
				break
			}
		}
		if match {
			return i
		}
	}
	return -1
}

@(test)
test_answer_hold_pipelined_answers_stay_in_order :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 120})
	defer app_destroy(&app)
	use(&app, hold_first_mw)
	get(&app, "/first", proc(c: ^Ctx(Hold_State)) -> Res {
		_ = c
		return text(200, "first-body")
	})
	get(&app, "/second", proc(c: ^Ctx(Hold_State)) -> Res {
		_ = c
		return text(200, "second-body")
	})
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	c, cok := client_dial(rs.port)
	if !testing.expect(t, cok) {
		return
	}
	defer client_close(&c)
	sent := client_send_str(&c, "GET /first HTTP/1.1\r\nHost: x\r\n\r\nGET /second HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	if !testing.expect(t, sent) {
		return
	}
	buf: [4096]u8
	n := 0
	for hold_find(buf[:n], "second-body") < 0 && n < len(buf) {
		m, rerr := net.recv_tcp(c.sock, buf[n:])
		if rerr != nil || m <= 0 {
			break
		}
		n += m
	}
	raw := buf[:n]
	first_at := hold_find(raw, "first-body")
	second_at := hold_find(raw, "second-body")
	testing.expect(t, first_at >= 0 && second_at > first_at, "pipelined answers out of order or missing")
	// The finish hooks run after the bytes went out, so poll for them briefly.
	buf2: [32]u8
	snap := hold_snap(&app.state, buf2[:])
	for waited := 0; waited < 200 && (snap.fin_calls < 2 || !snap.release_ok); waited += 1 {
		time.sleep(5 * time.Millisecond)
		snap = hold_snap(&app.state, buf2[:])
	}
	testing.expect(t, snap.held_ok && snap.release_ok, "the pipelined hold release failed")
	testing.expect_value(t, snap.hold_calls, 1)
	testing.expect_value(t, snap.fin_calls, 2)
}

@(private)
hold_letter_hook_a :: proc(r: ^Request, res: ^Res, data: rawptr) {
	hold_letter_hook(r, res, data, 'A')
}

@(private)
hold_letter_hook_b :: proc(r: ^Request, res: ^Res, data: rawptr) {
	hold_letter_hook(r, res, data, 'B')
}

// hold_letter_hook logs its letter, adds its header and holds: the two-hold test hook body.
@(private)
hold_letter_hook :: proc(r: ^Request, res: ^Res, data: rawptr, ch: u8) {
	_ = res
	st := cast(^Hold_State)data
	name := "X-A" if ch == 'A' else "X-B"
	_ = header(r, name, "yes")
	hold, ok := answer_hold(r)
	sync.mutex_lock(&st.mu)
	hold_log(st, ch)
	st.hold_calls += 1
	st.held_ok = ok
	if ok {
		st.hold = hold
		st.has_hold = true
	}
	sync.mutex_unlock(&st.mu)
	if ok {
		st.timer.data = rawptr(st)
		st.timer.run = hold_timer_run
		hold_arm_timer(st, r)
	}
}

// hold_two_mw registers A then B, so B runs first and both hold in turn.
@(private)
hold_two_mw :: proc(c: ^Ctx(Hold_State)) -> Res {
	_ = on_answer(c, hold_letter_hook_a, c.app)
	_ = on_answer(c, hold_letter_hook_b, c.app)
	_ = on_finish(c, hold_finish_hook, c.app)
	return next(c)
}

@(test)
test_answer_hold_two_hooks_both_hold :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 40})
	defer app_destroy(&app)
	use(&app, hold_two_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/ok")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, string(res.body[:res.body_len]), "hello")
	_, has_a := resp_header(&res, "X-A")
	_, has_b := resp_header(&res, "X-B")
	testing.expect(t, has_a && has_b, "a holding hook header was lost")
	buf: [32]u8
	_ = hold_wait_fin(&app.state, buf[:], 1)
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect_value(t, snap.order, "BA")
	testing.expect_value(t, snap.hold_calls, 2)
	testing.expect(t, snap.release_ok, "the second release failed")
	testing.expect_value(t, snap.fin_calls, 1)
}

@(test)
test_answer_hold_replace_answers_503 :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 50, mode = 2})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/ok")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 503)
	testing.expect_value(t, string(res.body[:res.body_len]), "replaced")
	buf: [32]u8
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.release_ok, "the replace failed")
	testing.expect_value(t, snap.order, "HS")
	testing.expect_value(t, snap.fin_status, 503)
}

@(test)
test_answer_hold_refused_middleware :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 50})
	defer app_destroy(&app)
	use(&app, hold_refuse_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/ok")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 401)
	testing.expect_value(t, string(res.body[:res.body_len]), "no")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the refused answer was not held")
}

@(private)
hold_inner_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, fmt.aprintf("inner:%s", c.app.name, allocator = c.arena))
}

@(test)
test_answer_hold_mounted_app :: proc(t: ^testing.T) {
	inner := app_init(Test_State, Test_State{name = "in"})
	defer app_destroy(&inner)
	get(&inner, "/deep", hold_inner_handler)
	app := app_init(Hold_State, Hold_State{delay_ms = 50})
	defer app_destroy(&app)
	use(&app, hold_mw)
	testing.expect(t, mount(&app, "/blog", &inner), "mount refused")
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/blog/deep")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "inner:in")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the mounted answer was not held")
	buf: [32]u8
	snap := hold_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.release_ok && snap.fin_status == 200, "mounted hold release failed")
}

// hold_param_handler answers with a path parameter: text in the loop buffer.
@(private)
hold_param_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	word, werr := param(c, "word")
	if werr != nil {
		return err(400, "no word")
	}
	return text(200, word)
}

// The answer text points into the loop buffer, which the next pipelined request reuses while
// the first answer waits: the held copy in the arena must keep the first text intact.
@(test)
test_answer_hold_loop_buffer_text_survives :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 300})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/echo/:word", hold_param_handler)
	rs, ok := hold_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	c, cok := client_dial(rs.port)
	if !testing.expect(t, cok) {
		return
	}
	defer client_close(&c)
	if !testing.expect(t, client_send_str(&c, "GET /echo/alpha HTTP/1.1\r\nHost: x\r\n\r\n")) {
		return
	}
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		return
	}
	testing.expect(t, client_send_str(&c, "GET /echo/beta HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"))
	buf: [4096]u8
	n := 0
	for hold_find(buf[:n], "beta") < 0 && n < len(buf) {
		m, rerr := net.recv_tcp(c.sock, buf[n:])
		if rerr != nil || m <= 0 {
			break
		}
		n += m
	}
	raw := buf[:n]
	alpha_at := hold_find(raw, "\r\nalpha")
	beta_at := hold_find(raw, "\r\nbeta")
	testing.expect(t, alpha_at >= 0, "the held loop buffer text was overwritten")
	testing.expect(t, beta_at > alpha_at, "the second answer did not follow in order")
	buf2: [32]u8
	snap := hold_snap(&app.state, buf2[:])
	for waited := 0; waited < 200 && snap.fin_calls < 2; waited += 1 {
		time.sleep(5 * time.Millisecond)
		snap = hold_snap(&app.state, buf2[:])
	}
	testing.expect_value(t, snap.fin_calls, 2)
}

@(test)
test_answer_hold_several_loops :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{delay_ms = 30})
	defer app_destroy(&app)
	use(&app, hold_mw)
	get(&app, "/ok", hold_ok_handler)
	rs, ok := hold_start(t, &app, 2)
	if !ok {
		return
	}
	defer stop(&rs)
	for _ in 0 ..< 10 {
		res := hold_get(rs.port, "/ok")
		if !testing.expect(t, res.ok && res.status == 200, "a loop answer failed") {
			return
		}
		_, has_held := resp_header(&res, "X-Held")
		if !testing.expect(t, has_held, "a loop answer was not held") {
			return
		}
	}
}
