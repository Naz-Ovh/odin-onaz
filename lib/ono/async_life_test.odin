package ono

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono/middleware"
import task "onaz:task/async"

@(private = "file")
Asy_Timeout_State :: struct {
	started:          sync.Sema,
	handler_done:     sync.Sema,
	handler_saw_gone: bool,
	handler_late:     bool,
	cancel_count:     int,
	cancel_loop_id:   int,
	cancel_had_tag:   bool,
	ans_count:        int,
	fin_count:        int,
	fin_status:       u16,
	err_count:        int,
}

@(private = "file")
asy_to_hooks :: proc(c: ^Ctx(Asy_Timeout_State)) -> Res {
	_ = on_answer(c, asy_to_answer, c.app)
	_ = on_finish(c, asy_to_finish, c.app)
	return next(c)
}

@(private = "file")
asy_to_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	(cast(^Asy_Timeout_State)data).ans_count += 1
}

@(private = "file")
asy_to_finish :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Asy_Timeout_State)data
	st.fin_count += 1
	st.fin_status = status
}

@(private = "file")
asy_to_error :: proc(c: ^Ctx(Asy_Timeout_State), e: Http_Error) -> Res {
	c.app.err_count += 1
	return text(e.status, strings.concatenate({"handled:", e.message}, c.arena))
}

@(private = "file")
asy_to_cancel :: proc(r: ^Request, data: rawptr) {
	st := cast(^Asy_Timeout_State)data
	st.cancel_count += 1
	st.cancel_loop_id = sync.current_thread_id()
	st.cancel_had_tag = req_header(r, "X-Test") == "abc"
}

// asy_timeout_handler waits in light sleeps until cancelled; the sleep uses no thread.
@(private = "file")
asy_timeout_handler :: proc(c: ^Ctx(Asy_Timeout_State)) -> Res {
	st := c.app
	if !on_cancel(c, asy_to_cancel, st) {
		return err(500, "cancel hook refused")
	}
	sync.sema_post(&st.started)
	for _ in 0 ..< 4000 {
		if cancelled(c) {
			st.handler_saw_gone = true
			break
		}
		task.sleep(time.Millisecond)
	}
	task.sleep(20 * time.Millisecond)
	st.handler_late = true
	sync.sema_post(&st.handler_done)
	return text(200, "late-result")
}

@(test)
test_async_time_limit_cancels_and_answers_once :: proc(t: ^testing.T) {
	app := app_init(Asy_Timeout_State, Asy_Timeout_State{})
	defer app_destroy(&app)
	on_error(&app, asy_to_error)
	use(&app, asy_to_hooks)
	get_async(&app, "/slow/:id", asy_timeout_handler, middleware.Timeout{
		seconds = 1,
		status  = 503,
		message = "slow job",
	})
	client, err := test_client(&app, Test_Options{timeout_ms = 2500})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	loop_id := sync.current_thread_id()
	a := test_send(client, "GET", "/slow/7", nil, []Header_Pair{{name = "X-Test", value = "abc"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 503)
	testing.expect_value(t, string(a.body), "handled:slow job")
	testing.expect_value(t, app.state.err_count, 1)
	testing.expect_value(t, app.state.ans_count, 1)
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 503)
	testing.expect_value(t, app.state.cancel_count, 1)
	testing.expect_value(t, app.state.cancel_loop_id, loop_id)
	testing.expect(t, app.state.cancel_had_tag, "cancel callback saw the request")
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.handler_done, 2 * time.Second), "handler did not see cancel")
	testing.expect(t, app.state.handler_saw_gone, "cancelled stayed false")
	testing.expect(t, app.state.handler_late, "handler did not finish")
	time.sleep(20 * time.Millisecond)
	testing.expect_value(t, app.state.ans_count, 1)
	testing.expect_value(t, app.state.fin_count, 1)
}

// Client leave while the handler sleeps: on_finish gets 499 and the handler sees cancelled.
@(test)
test_async_client_leave_cancels_handler :: proc(t: ^testing.T) {
	app := app_init(Asy_Timeout_State, Asy_Timeout_State{})
	defer app_destroy(&app)
	use(&app, asy_to_hooks)
	get_async(&app, "/gone", asy_timeout_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, client_send_str(&c, "GET /gone HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.started, 2 * time.Second)) {
		client_close(&c)
		return
	}
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(&c)
	deadline := time.tick_now()
	for app.state.fin_count == 0 && time.tick_since(deadline) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 499)
	testing.expect_value(t, app.state.ans_count, 0)
	testing.expect_value(t, app.state.cancel_count, 1)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.handler_done, 2 * time.Second), "handler did not stop")
	testing.expect(t, app.state.handler_saw_gone, "cancelled stayed false")
}

@(private = "file")
Asy_Gate_State :: struct {
	gate:  sync.Sema,
	started_count: int, // Atomic: handlers that entered the gate.
	ran:           int, // Atomic: handlers that finished the gate.
}

// asy_gate_handler holds one inflight slot until the test opens the gate.
@(private = "file")
asy_gate_handler :: proc(c: ^Ctx(Asy_Gate_State)) -> Res {
	_ = sync.atomic_add(&c.app.started_count, 1)
	if !sync.sema_wait_with_timeout(&c.app.gate, 5 * time.Second) {
		return err(500, "gate timeout")
	}
	_ = sync.atomic_add(&c.app.ran, 1)
	return text(200, "held")
}

@(private = "file")
Asy_Gate_Answer :: struct {
	port: int,
	res:  Test_Response,
	done: sync.Sema,
}

@(private = "file")
asy_gate_thread :: proc(data: rawptr) {
	out := cast(^Asy_Gate_Answer)data
	out.res = raw_request(out.port, "GET /hold HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	sync.sema_post(&out.done)
}

@(test)
test_async_limit_gives_503_retry_after :: proc(t: ^testing.T) {
	app := app_init(Asy_Gate_State, Asy_Gate_State{}, App_Options{max_async = 2})
	defer app_destroy(&app)
	get_async(&app, "/hold", asy_gate_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer {
		sync.sema_post(&app.state.gate)
		sync.sema_post(&app.state.gate)
		stop(&rs)
	}
	first := new(Asy_Gate_Answer)
	defer free(first)
	first.port = rs.port
	th := thread.create_and_start_with_data(first, asy_gate_thread)
	if !testing.expect(t, th != nil) {
		return
	}
	second := new(Asy_Gate_Answer)
	defer free(second)
	second.port = rs.port
	th2 := thread.create_and_start_with_data(second, asy_gate_thread)
	if !testing.expect(t, th2 != nil) {
		thread.join(th)
		thread.destroy(th)
		return
	}
	deadline := time.tick_now()
	for sync.atomic_load(&app.state.started_count) < 2 && time.tick_since(deadline) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.started_count), 2)
	third := raw_request(rs.port, "GET /hold HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, third.status, 503)
	retry, has_retry := resp_header(&third, "Retry-After")
	testing.expect(t, has_retry && retry == "1", "Retry-After missing")
	sync.sema_post(&app.state.gate)
	sync.sema_post(&app.state.gate)
	thread.join(th)
	thread.destroy(th)
	thread.join(th2)
	thread.destroy(th2)
	testing.expect_value(t, first.res.status, 200)
	testing.expect_value(t, second.res.status, 200)
	testing.expect_value(t, sync.atomic_load(&app.state.ran), 2)
}

@(test)
test_async_waiting_leaves_late_limit_free :: proc(t: ^testing.T) {
	app := app_init(Asy_Gate_State, Asy_Gate_State{}, App_Options{max_late = 1})
	defer app_destroy(&app)
	get_async(&app, "/hold", asy_gate_handler)
	get_blocking(&app, "/work", proc(c: ^Ctx(Asy_Gate_State)) -> Res { return text(200, "ok") })
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	answers: [2]Asy_Gate_Answer
	threads: [2]^thread.Thread
	for &answer, i in answers {
		answer.port = rs.port
		threads[i] = thread.create_and_start_with_data(&answer, asy_gate_thread)
	}
	begin := time.tick_now()
	for sync.atomic_load(&app.state.started_count) < 2 && time.tick_since(begin) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.started_count), 2)
	work := raw_request(rs.port, "GET /work HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, work.status, 200)
	sync.sema_post(&app.state.gate, 2)
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
}

// asy_late_step waits one millisecond on the loop, then goes on with the chain in the same slot.
@(private = "file")
asy_late_step :: proc(c: ^Ctx(Asy_Gate_State)) -> Res {
	late, ok := defer_reply(c, 0)
	if !ok {
		return err(503, "busy")
	}
	if !late_run_after(late, 1, proc(c: ^Ctx(Asy_Gate_State), data: rawptr) -> Res { return next(c) }) {
		return err(500, "no timer")
	}
	return later()
}

@(test)
test_async_after_late_step_leaves_late_limit_free :: proc(t: ^testing.T) {
	app := app_init(Asy_Gate_State, Asy_Gate_State{}, App_Options{max_late = 1})
	defer app_destroy(&app)
	get_async(&app, "/hold", asy_gate_handler, asy_late_step)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	answers: [2]Asy_Gate_Answer
	threads: [2]^thread.Thread
	for &answer, i in answers {
		answer.port = rs.port
		threads[i] = thread.create_and_start_with_data(&answer, asy_gate_thread)
		begin := time.tick_now()
		for sync.atomic_load(&app.state.started_count) <= i && time.tick_since(begin) < 2 * time.Second {
			time.sleep(time.Millisecond)
		}
	}
	testing.expect_value(t, sync.atomic_load(&app.state.started_count), 2)
	sync.sema_post(&app.state.gate, 2)
	for th, i in threads {
		thread.join(th)
		thread.destroy(th)
		testing.expect_value(t, answers[i].res.status, 200)
	}
}

@(private = "file")
Asy_Stop_State :: struct {
	started:      sync.Sema,
	done:         sync.Sema,
	saw_gone:     bool,
	fin_status:   u16,
	fin_count:    int,
	cancel_count: int,
}

@(private = "file")
asy_stop_finish :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Asy_Stop_State)data
	st.fin_count += 1
	st.fin_status = status
}

@(private = "file")
asy_stop_cancel :: proc(r: ^Request, data: rawptr) {
	_ = r
	(cast(^Asy_Stop_State)data).cancel_count += 1
}

@(private = "file")
asy_stop_mw :: proc(c: ^Ctx(Asy_Stop_State)) -> Res {
	_ = on_finish(c, asy_stop_finish, c.app)
	return next(c)
}

// asy_stop_handler waits in light sleeps until stop cancels it, then lingers a little.
@(private = "file")
asy_stop_handler :: proc(c: ^Ctx(Asy_Stop_State)) -> Res {
	st := c.app
	if !on_cancel(c, asy_stop_cancel, st) {
		return err(500, "cancel hook refused")
	}
	sync.sema_post(&st.started)
	for _ in 0 ..< 4000 {
		if cancelled(c) {
			st.saw_gone = true
			break
		}
		task.sleep(time.Millisecond)
	}
	task.sleep(40 * time.Millisecond)
	sync.sema_post(&st.done)
	return text(200, "late")
}

@(test)
test_async_stop_cancels_and_waits :: proc(t: ^testing.T) {
	app := app_init(Asy_Stop_State, Asy_Stop_State{})
	defer app_destroy(&app)
	use(&app, asy_stop_mw)
	get_async(&app, "/wait", asy_stop_handler)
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
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.started, 2 * time.Second)) {
		client_close(&c)
		stop(&rs)
		return
	}
	began := time.tick_now()
	stop(&rs)
	elapsed := time.tick_since(began)
	client_close(&c)
	testing.expect(t, app.state.saw_gone, "stop did not cancel the handler")
	testing.expect_value(t, app.state.cancel_count, 1)
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 503)
	testing.expect(t, elapsed >= 30 * time.Millisecond, "stop did not wait for the handler")
	testing.expect(t, elapsed < 2 * time.Second, "stop waited too long")
}

@(private = "file")
Asy_Shutdown_State :: struct {
	started:  sync.Sema,
	finished: int, // Atomic: 1 once the handler has slept.
}

// asy_shutdown_handler sleeps lightly, then answers; shutdown must let it finish.
@(private = "file")
asy_shutdown_handler :: proc(c: ^Ctx(Asy_Shutdown_State)) -> Res {
	sync.sema_post(&c.app.started)
	task.sleep(120 * time.Millisecond)
	// Release pairs with the Acquire load of the test after shutdown.
	sync.atomic_store_explicit(&c.app.finished, 1, .Release)
	return text(200, "done")
}

@(private = "file")
Asy_Shutdown_Answer :: struct {
	port: int,
	res:  Test_Response,
}

@(private = "file")
asy_shutdown_request :: proc(data: rawptr) {
	out := cast(^Asy_Shutdown_Answer)data
	out.res = raw_request(out.port, "GET /slow HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
}

@(test)
test_async_shutdown_waits_for_handler :: proc(t: ^testing.T) {
	app := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&app)
	get_async(&app, "/slow", asy_shutdown_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	out := Asy_Shutdown_Answer{port = rs.port}
	th := thread.create_and_start_with_data(&out, asy_shutdown_request)
	if !testing.expect(t, th != nil) {
		stop(&rs)
		return
	}
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.started, 2 * time.Second)) {
		thread.join(th)
		thread.destroy(th)
		stop(&rs)
		return
	}
	began := time.tick_now()
	clean := shutdown(&rs, 2)
	elapsed := time.tick_since(began)
	finished := sync.atomic_load_explicit(&app.state.finished, .Acquire)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, clean, "shutdown did not finish cleanly")
	testing.expect_value(t, finished, 1)
	testing.expect(t, elapsed < 2 * time.Second, "shutdown waited too long")
	testing.expect_value(t, out.res.status, 200)
	testing.expect_value(t, string(out.res.body[:out.res.body_len]), "done")
}

@(private = "file")
asy_sleep_handler :: proc(c: ^Ctx(Asy_Shutdown_State)) -> Res {
	task.sleep(200 * time.Millisecond)
	return text(200, "ok")
}

@(test)
test_async_many_sleeping_on_one_loop :: proc(t: ^testing.T) {
	app := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&app)
	get_async(&app, "/sleep", asy_sleep_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	// One connection per request: pipelined requests on one connection are answered in order.
	CONNS :: 2000
	clients := make([]Socket_Client, CONNS)
	defer delete(clients)
	opened := 0
	for i in 0 ..< CONNS {
		c, ok := client_dial(rs.port)
		if !testing.expect(t, ok, "dial failed") {
			break
		}
		clients[i] = c
		opened += 1
	}
	defer for i in 0 ..< opened {
		client_close(&clients[i])
	}
	if opened != CONNS {
		return
	}
	began := time.tick_now()
	for i in 0 ..< CONNS {
		if !client_send_str(&clients[i], "GET /sleep HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n") {
			testing.expect(t, false, "send failed")
			return
		}
	}
	answered := 0
	body_buf: [64]u8
	for i in 0 ..< CONNS {
		status, body, rok := wire_read_answer(&clients[i], body_buf[:])
		if !rok || status != 200 || body != "ok" {
			testing.expectf(t, false, "bad answer %d %q ok=%v", status, body, rok)
			return
		}
		answered += 1
	}
	elapsed := time.tick_since(began)
	testing.expect_value(t, answered, CONNS)
	testing.expectf(t, elapsed < 2 * time.Second, "2000 sleeping handlers took %v", elapsed)
}

@(private = "file")
asy_ping_handler :: proc(c: ^Ctx(Asy_Shutdown_State)) -> Res {
	task.sleep(50 * time.Millisecond)
	return text(200, "slow-ok")
}

@(test)
test_async_two_loops :: proc(t: ^testing.T) {
	app := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&app)
	get_async(&app, "/slow", asy_ping_handler)
	get(&app, "/ping", proc(c: ^Ctx(Asy_Shutdown_State)) -> Res {
		return text(200, "pong")
	})
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	answers: [4]Asy_Shutdown_Answer
	threads: [4]^thread.Thread
	for i in 0 ..< 4 {
		answers[i].port = rs.port
		threads[i] = thread.create_and_start_with_data(&answers[i], proc(data: rawptr) {
			out := cast(^Asy_Shutdown_Answer)data
			out.res = raw_request(out.port, "GET /slow HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
		})
		if !testing.expect(t, threads[i] != nil) {
			stop(&rs)
			return
		}
	}
	res := raw_request(rs.port, "GET /ping HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, res.status, 200)
	for i in 0 ..< 4 {
		thread.join(threads[i])
		thread.destroy(threads[i])
		testing.expect_value(t, answers[i].res.status, 200)
		testing.expect_value(t, string(answers[i].res.body[:answers[i].res.body_len]), "slow-ok")
	}
}

@(private = "file")
asy_plain_reject :: proc(c: ^Ctx(Asy_Shutdown_State)) -> Res {
	_ = c
	return err(403, "plain-reject")
}

// The test runner runs tests in parallel, so a process thread count cannot attribute threads
// to this app. The gate is the mechanism: only an app with an async handler starts the runtime.
@(test)
test_async_plain_app_starts_no_thread :: proc(t: ^testing.T) {
	plain := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&plain)
	get(&plain, "/ping", proc(c: ^Ctx(Asy_Shutdown_State)) -> Res {
		return text(200, "pong")
	})
	testing.expect(t, !app_has_async(&plain), "plain app counts as async")

	routed := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&routed)
	get_async(&routed, "/slow", asy_sleep_handler)
	testing.expect(t, app_has_async(&routed), "get_async app not seen")

	wrapped := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&wrapped)
	use(&wrapped, async(asy_sleep_handler))
	testing.expect(t, app_has_async(&wrapped), "async() app not seen")

	somed := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&somed)
	get(&somed, "/x", asy_sleep_handler, some(&somed, asy_plain_reject, async(asy_sleep_handler)))
	testing.expect(t, app_has_async(&somed), "async in some not seen")

	inner := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&inner)
	get_async(&inner, "/slow", asy_sleep_handler)
	outer := app_init(Asy_Shutdown_State, Asy_Shutdown_State{})
	defer app_destroy(&outer)
	if testing.expect(t, mount(&outer, "/m", &inner)) {
		testing.expect(t, app_has_async(&outer), "mounted async app not seen")
	}

	// A plain app still serves without any runtime.
	rs, serr := start(&plain, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	res := raw_request(rs.port, "GET /ping HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, res.status, 200)
	stop(&rs)
}

@(test)
test_async_options_bad_values_are_app_error :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{}, App_Options{max_async = -1})
	defer app_destroy(&app)
	testing.expect(t, len(app_error(&app)) > 0, "negative max_async accepted")
	_, err := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, .Invalid)
}
