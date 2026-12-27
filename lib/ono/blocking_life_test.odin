package ono

import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono/middleware"

@(private = "file")
Blk_Timeout_State :: struct {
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
blk_to_hooks :: proc(c: ^Ctx(Blk_Timeout_State)) -> Res {
	_ = on_answer(c, blk_to_answer, c.app)
	_ = on_finish(c, blk_to_finish, c.app)
	return next(c)
}

@(private = "file")
blk_to_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	(cast(^Blk_Timeout_State)data).ans_count += 1
}

@(private = "file")
blk_to_finish :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Blk_Timeout_State)data
	st.fin_count += 1
	st.fin_status = status
}

@(private = "file")
blk_to_error :: proc(c: ^Ctx(Blk_Timeout_State), e: Http_Error) -> Res {
	c.app.err_count += 1
	return text(e.status, strings.concatenate({"handled:", e.message}, c.arena))
}

@(private = "file")
blk_to_cancel :: proc(r: ^Request, data: rawptr) {
	st := cast(^Blk_Timeout_State)data
	st.cancel_count += 1
	st.cancel_loop_id = sync.current_thread_id()
	st.cancel_had_tag = req_header(r, "X-Test") == "abc"
}

@(private = "file")
blk_timeout_handler :: proc(c: ^Ctx(Blk_Timeout_State)) -> Res {
	st := c.app
	if !on_cancel(c, blk_to_cancel, st) {
		return err(500, "cancel hook refused")
	}
	sync.sema_post(&st.started)
	for _ in 0 ..< 2000 {
		if cancelled(c) {
			st.handler_saw_gone = true
			break
		}
		time.sleep(time.Millisecond)
	}
	time.sleep(20 * time.Millisecond)
	st.handler_late = true
	sync.sema_post(&st.handler_done)
	return text(200, "late-result")
}

@(test)
test_blocking_time_limit_cancels_and_answers_once :: proc(t: ^testing.T) {
	app := app_init(Blk_Timeout_State, Blk_Timeout_State{})
	defer app_destroy(&app)
	on_error(&app, blk_to_error)
	use(&app, blk_to_hooks)
	get_blocking(&app, "/slow/:id", blk_timeout_handler, middleware.Timeout{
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

// Client leave while the handler runs: on_finish gets 499 and the handler sees cancelled.
@(test)
test_blocking_client_leave_cancels_handler :: proc(t: ^testing.T) {
	app := app_init(Blk_Timeout_State, Blk_Timeout_State{})
	defer app_destroy(&app)
	use(&app, blk_to_hooks)
	get_blocking(&app, "/gone", blk_timeout_handler)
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
Blk_Gate_State :: struct {
	started:      sync.Sema,
	gate:         sync.Sema,
	ran:          int,
	queued_ran:   int,
	first_done:   sync.Sema,
	join_done:    sync.Sema,
	fin_count:    int,
	fin_499:      int,
	cancel_count: int,
}

@(private = "file")
blk_gate_handler :: proc(c: ^Ctx(Blk_Gate_State)) -> Res {
	_ = sync.atomic_add(&c.app.ran, 1)
	sync.sema_post(&c.app.started)
	if !sync.sema_wait_with_timeout(&c.app.gate, 3 * time.Second) {
		return err(500, "gate timeout")
	}
	sync.sema_post(&c.app.first_done)
	return text(200, "held")
}

@(private = "file")
blk_queued_handler :: proc(c: ^Ctx(Blk_Gate_State)) -> Res {
	_ = sync.atomic_add(&c.app.queued_ran, 1)
	return text(200, "queued")
}

@(private = "file")
blk_gate_mw :: proc(c: ^Ctx(Blk_Gate_State)) -> Res {
	_ = on_finish(c, blk_gate_finish, c.app)
	return next(c)
}

@(private = "file")
blk_gate_finish :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Blk_Gate_State)data
	st.fin_count += 1
	if status == 499 {
		st.fin_499 += 1
	}
}

@(private = "file")
Dir_Answer :: struct {
	port: int,
	res:  Test_Response,
	done: sync.Sema,
}

@(private = "file")
dir_answer_thread :: proc(data: rawptr) {
	d := cast(^Dir_Answer)data
	d.res = raw_request(d.port, "GET /hold HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	sync.sema_post(&d.done)
}

@(test)
test_blocking_pool_full_gives_503_retry_after :: proc(t: ^testing.T) {
	app := app_init(Blk_Gate_State, Blk_Gate_State{}, App_Options{blocking_threads = 1, blocking_waiting = 1})
	defer app_destroy(&app)
	use(&app, blk_gate_mw)
	get_blocking(&app, "/hold", blk_gate_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer {
		sync.sema_post(&app.state.gate)
		sync.sema_post(&app.state.gate)
		stop(&rs)
	}
	first := new(Dir_Answer)
	defer free(first)
	first.port = rs.port
	th := thread.create_and_start_with_data(first, dir_answer_thread)
	if !testing.expect(t, th != nil) {
		return
	}
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.started, 2 * time.Second)) {
		thread.join(th)
		thread.destroy(th)
		return
	}
	second := new(Dir_Answer)
	defer free(second)
	second.port = rs.port
	th2 := thread.create_and_start_with_data(second, dir_answer_thread)
	if !testing.expect(t, th2 != nil) {
		thread.join(th)
		thread.destroy(th)
		return
	}
	time.sleep(30 * time.Millisecond)
	third := raw_request(rs.port, "GET /hold HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, third.status, 503)
	retry, has_retry := resp_header(&third, "Retry-After")
	testing.expect(t, has_retry && len(retry) > 0, "Retry-After missing")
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
test_blocking_client_leaves_while_queued_handler_never_runs :: proc(t: ^testing.T) {
	app := app_init(Blk_Gate_State, Blk_Gate_State{}, App_Options{blocking_threads = 1, blocking_waiting = 4})
	defer app_destroy(&app)
	use(&app, blk_gate_mw)
	get_blocking(&app, "/hold", blk_gate_handler)
	get_blocking(&app, "/queued", blk_queued_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer {
		sync.sema_post(&app.state.gate)
		stop(&rs)
	}
	first := new(Dir_Answer)
	defer free(first)
	first.port = rs.port
	th := thread.create_and_start_with_data(first, dir_answer_thread)
	if !testing.expect(t, th != nil) {
		return
	}
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.started, 2 * time.Second)) {
		thread.join(th)
		thread.destroy(th)
		return
	}
	queued, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		thread.join(th)
		thread.destroy(th)
		return
	}
	testing.expect(t, client_send_str(&queued, "GET /queued HTTP/1.1\r\nHost: x\r\n\r\n"))
	time.sleep(30 * time.Millisecond)
	_ = net.set_option(queued.sock, .Linger, time.Duration(0))
	client_close(&queued)
	deadline := time.tick_now()
	for app.state.fin_499 == 0 && time.tick_since(deadline) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, app.state.fin_499, 1)
	testing.expect_value(t, app.state.cancel_count, 0)
	sync.sema_post(&app.state.gate)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, first.res.status, 200)
	testing.expect_value(t, sync.atomic_load(&app.state.queued_ran), 0)
}

@(private = "file")
Blk_Stop_State :: struct {
	started:     sync.Sema,
	done:        sync.Sema,
	saw_gone:    bool,
	fin_status:  u16,
	fin_count:   int,
	cancel_count: int,
}

@(private = "file")
blk_stop_finish :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Blk_Stop_State)data
	st.fin_count += 1
	st.fin_status = status
}

@(private = "file")
blk_stop_cancel :: proc(r: ^Request, data: rawptr) {
	_ = r
	(cast(^Blk_Stop_State)data).cancel_count += 1
}

@(private = "file")
blk_stop_mw :: proc(c: ^Ctx(Blk_Stop_State)) -> Res {
	_ = on_finish(c, blk_stop_finish, c.app)
	return next(c)
}

@(private = "file")
blk_stop_handler :: proc(c: ^Ctx(Blk_Stop_State)) -> Res {
	st := c.app
	if !on_cancel(c, blk_stop_cancel, st) {
		return err(500, "cancel hook refused")
	}
	sync.sema_post(&st.started)
	for _ in 0 ..< 2000 {
		if cancelled(c) {
			st.saw_gone = true
			break
		}
		time.sleep(time.Millisecond)
	}
	time.sleep(40 * time.Millisecond)
	sync.sema_post(&st.done)
	return text(200, "late")
}

@(test)
test_blocking_stop_cancels_and_waits :: proc(t: ^testing.T) {
	app := app_init(Blk_Stop_State, Blk_Stop_State{})
	defer app_destroy(&app)
	use(&app, blk_stop_mw)
	get_blocking(&app, "/wait", blk_stop_handler)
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
Blk_Shutdown_State :: struct {
	started:  sync.Sema,
	finished: int, // Atomic: 1 once the handler has slept.
}

@(private = "file")
blk_shutdown_handler :: proc(c: ^Ctx(Blk_Shutdown_State)) -> Res {
	sync.sema_post(&c.app.started)
	time.sleep(120 * time.Millisecond)
	// Release pairs with the Acquire load of the test after shutdown.
	sync.atomic_store_explicit(&c.app.finished, 1, .Release)
	return text(200, "done")
}

@(private = "file")
Shutdown_Answer :: struct {
	port: int,
	res:  Test_Response,
}

@(private = "file")
shutdown_request :: proc(data: rawptr) {
	out := cast(^Shutdown_Answer)data
	out.res = raw_request(out.port, "GET /slow HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
}

@(test)
test_blocking_shutdown_waits_for_handler :: proc(t: ^testing.T) {
	app := app_init(Blk_Shutdown_State, Blk_Shutdown_State{})
	defer app_destroy(&app)
	get_blocking(&app, "/slow", blk_shutdown_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	out := Shutdown_Answer{port = rs.port}
	th := thread.create_and_start_with_data(&out, shutdown_request)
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
Blk_Track_State :: struct {
	unused: int,
}

@(private = "file")
Blk_Track_Out :: struct {
	id: string,
	q:  string,
}

@(private = "file")
blk_track_handler :: proc(c: ^Ctx(Blk_Track_State)) -> Res {
	id := param(c, "id") or_return
	return json(c, 200, Blk_Track_Out{id = id, q = "q"})
}

@(test)
test_blocking_leaks_nothing :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	app := app_init(Blk_Track_State, Blk_Track_State{}, allocator = alloc)
	get_blocking(&app, "/items/:id", blk_track_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000}, allocator = alloc)
	if !testing.expect_value(t, err, .None) {
		app_destroy(&app)
		return
	}
	a := test_send(client, "GET", "/items/42")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	test_end(client)
	app_destroy(&app)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}

@(test)
test_blocking_options_bad_values_are_app_error :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{}, App_Options{blocking_threads = -1})
	defer app_destroy(&app)
	testing.expect(t, len(app_error(&app)) > 0, "negative blocking_threads accepted")
	_, err := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, .Invalid)
	app2 := app_init(Test_State, Test_State{}, App_Options{blocking_waiting = -1})
	defer app_destroy(&app2)
	testing.expect(t, len(app_error(&app2)) > 0, "negative blocking_waiting accepted")
	_, err2 := start(&app2, "127.0.0.1", 0, 1)
	testing.expect_value(t, err2, .Invalid)
}
