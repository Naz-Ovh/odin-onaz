package ono

import "core:sync"
import "core:testing"
import "core:time"
import vmem "core:mem/virtual"
import "onaz:net/loop"

// Hold_State drives the hold hooks of these tests: the hook stores the hold here, and a loop
// timer on the loop thread releases or replaces it after delay_ms (mode 2 replaces with a 503).
Hold_State :: struct {
	mu:          sync.Mutex,
	timer:       loop.Timer,
	hold:        Answer_Hold,
	has_hold:    bool,
	mode:        int,
	delay_ms:    i64,
	timer_ok:    bool,
	held_ok:     bool,
	release_ok:  bool,
	hold_calls:  int,
	ans_calls:   int,
	second_calls: int,
	fin_calls:   int,
	fin_status:  int,
	ready:       sync.Sema,
	fin_done:    sync.Sema,
	order:       [32]u8,
	order_len:   int,
	up_bytes:    int, // Atomic: upload pieces seen by the held-upload tests.
	up_cuts:     int, // Atomic: upload cuts seen by the held-upload tests.
	up_error:    bool, // The piece callback of the held-upload tests refuses at once.
}

@(private)
hold_log :: proc(st: ^Hold_State, ch: u8) {
	if st.order_len < len(st.order) {
		st.order[st.order_len] = ch
		st.order_len += 1
	}
}

// Hold_Snap is a locked copy of the counters a test reads after the answer.
Hold_Snap :: struct {
	held_ok:      bool,
	release_ok:   bool,
	timer_ok:     bool,
	hold_calls:   int,
	ans_calls:    int,
	second_calls: int,
	fin_calls:    int,
	fin_status:   int,
	order:        string,
}

@(private)
hold_snap :: proc(st: ^Hold_State, buf: []u8) -> Hold_Snap {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	n := copy(buf, st.order[:st.order_len])
	return Hold_Snap{
		held_ok = st.held_ok, release_ok = st.release_ok, timer_ok = st.timer_ok,
		hold_calls = st.hold_calls, ans_calls = st.ans_calls, second_calls = st.second_calls,
		fin_calls = st.fin_calls, fin_status = st.fin_status, order = string(buf[:n]),
	}
}

// hold_wait_snap polls until the timer callback recorded its release, or about two seconds pass.
@(private)
hold_wait_snap :: proc(st: ^Hold_State, buf: []u8) -> Hold_Snap {
	snap := hold_snap(st, buf)
	for waited := 0; waited < 400 && !snap.release_ok; waited += 1 {
		time.sleep(5 * time.Millisecond)
		snap = hold_snap(st, buf)
	}
	return snap
}

// hold_wait_fin polls until calls finish hooks ran, or about two seconds pass: the client can read
// an answer before the loop runs on_finish.
@(private)
hold_wait_fin :: proc(st: ^Hold_State, buf: []u8, calls: int) -> Hold_Snap {
	snap := hold_snap(st, buf)
	for waited := 0; waited < 400 && snap.fin_calls < calls; waited += 1 {
		time.sleep(5 * time.Millisecond)
		snap = hold_snap(st, buf)
	}
	return snap
}

// hold_timer_run releases or replaces the stored hold on the loop thread when the timer is due.
@(private)
hold_timer_run :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	_ = l
	st := cast(^Hold_State)tm.data
	sync.mutex_lock(&st.mu)
	hold := st.hold
	has := st.has_hold
	mode := st.mode
	sync.mutex_unlock(&st.mu)
	if !has {
		return
	}
	released := false
	if mode == 2 {
		released = answer_replace(hold, text(503, "replaced"))
	} else {
		released = answer_release(hold)
	}
	sync.mutex_lock(&st.mu)
	st.release_ok = released
	sync.mutex_unlock(&st.mu)
}

// hold_arm_timer starts the release timer of the current hook on its loop.
@(private)
hold_arm_timer :: proc(st: ^Hold_State, r: ^Request) {
	terr := loop.timer_start(&r.raw_server.lp, &st.timer, st.delay_ms)
	sync.mutex_lock(&st.mu)
	st.timer_ok = terr == .None
	sync.mutex_unlock(&st.mu)
}

// hold_answer_hook holds every answer it sees and adds a header before it returns.
@(private)
hold_answer_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	st := cast(^Hold_State)data
	_ = header(r, "X-Held", "yes")
	hold, ok := answer_hold(r)
	sync.mutex_lock(&st.mu)
	hold_log(st, 'H')
	st.hold_calls += 1
	st.held_ok = ok
	if ok {
		st.hold = hold
		st.has_hold = true
	}
	delay_ok := ok
	sync.mutex_unlock(&st.mu)
	if delay_ok {
		st.timer.data = rawptr(st)
		st.timer.run = hold_timer_run
		hold_arm_timer(st, r)
		sync.sema_post(&st.ready)
	}
}

// hold_second_hook runs after the release: it must not run before the held answer goes out.
@(private)
hold_second_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	st := cast(^Hold_State)data
	_ = header(r, "X-Second", "yes")
	sync.mutex_lock(&st.mu)
	hold_log(st, 'S')
	st.second_calls += 1
	sync.mutex_unlock(&st.mu)
	sync.sema_post(&st.ready)
}

// hold_finish_hook counts the finish hooks and their status.
@(private)
hold_finish_hook :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	_ = r
	_ = body_bytes
	st := cast(^Hold_State)data
	sync.mutex_lock(&st.mu)
	st.fin_calls += 1
	st.fin_status = int(status)
	sync.mutex_unlock(&st.mu)
	sync.sema_post(&st.fin_done)
}

// hold_register puts the second hook, the holding hook and the finish hook on this request.
@(private)
hold_register :: proc(c: ^Ctx(Hold_State)) {
	_ = on_answer(c, hold_second_hook, c.app)
	_ = on_answer(c, hold_answer_hook, c.app)
	_ = on_finish(c, hold_finish_hook, c.app)
}

// hold_mw is the middleware of the hold tests: register the hooks, then run the chain.
@(private)
hold_mw :: proc(c: ^Ctx(Hold_State)) -> Res {
	hold_register(c)
	return next(c)
}

// hold_refuse_mw registers the hooks and refuses the request before the handler.
@(private)
hold_refuse_mw :: proc(c: ^Ctx(Hold_State)) -> Res {
	hold_register(c)
	return err(401, "no")
}

// hold_ok_handler answers a plain hello.
@(private)
hold_ok_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	_ = c
	return text(200, "hello")
}

// hold_echo_handler answers with the request body.
@(private)
hold_echo_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	return text(200, string(body(c)))
}

// hold_fail_handler returns a plain Http_Error that nobody handles.
@(private)
hold_fail_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	_ = c
	return err(418, "teapot")
}

// hold_error_handler answers error-handler text for an Http_Error.
@(private)
hold_error_handler :: proc(c: ^Ctx(Hold_State), e: Http_Error) -> Res {
	_ = c
	return text(e.status, "handled")
}

// hold_late_handler answers late from a timer.
@(private)
hold_late_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	_ = late_run_after(late, 15, proc(c: ^Ctx(Hold_State), d: rawptr) -> Res {
		_ = d
		return text(200, "late-ok")
	})
	return later()
}

// hold_never_handler defers and never answers: the late time limit answers for it.
@(private)
hold_never_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	late, ok := defer_reply(c)
	if !ok {
		return err(503, "busy")
	}
	_ = late
	return later()
}

// hold_blocking_handler runs on a blocking thread in the blocking test.
@(private)
hold_blocking_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	_ = c
	return text(200, "blocking-ok")
}

// hold_outside_handler calls answer_hold outside any hook: it must refuse.
@(private)
hold_outside_handler :: proc(c: ^Ctx(Hold_State)) -> Res {
	_, ok := answer_hold(c)
	sync.mutex_lock(&c.app.mu)
	c.app.held_ok = ok
	c.app.hold_calls += 1
	sync.mutex_unlock(&c.app.mu)
	return text(200, "outside-ok")
}

// hold_stream_hook starts a stream and then asks to hold: it must refuse.
@(private)
hold_stream_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	st := cast(^Hold_State)data
	began := stream_begin(r, 200, "text/plain; charset=utf-8")
	_, ok := answer_hold(r)
	sync.mutex_lock(&st.mu)
	st.held_ok = began && !ok
	st.hold_calls += 1
	sync.mutex_unlock(&st.mu)
	_ = end(r)
	res^ = Streamed{}
}

@(test)
test_answer_hold_outside_hook_refused :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{})
	defer app_destroy(&app)
	get(&app, "/x", hold_outside_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/x")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect(t, !snap.held_ok, "answer_hold outside a hook must refuse")
	testing.expect_value(t, snap.hold_calls, 1)
}

// hold_stream_mw registers the stream hook of the refused-hold test.
@(private)
hold_stream_mw :: proc(c: ^Ctx(Hold_State)) -> Res {
	_ = on_answer(c, hold_stream_hook, c.app)
	return next(c)
}

@(test)
test_answer_hold_after_stream_started_refused :: proc(t: ^testing.T) {
	app := app_init(Hold_State, Hold_State{})
	defer app_destroy(&app)
	use(&app, hold_stream_mw)
	get(&app, "/x", hold_ok_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/x")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	buf: [32]u8
	snap := hold_snap(&app.state, buf[:])
	testing.expect(t, snap.held_ok, "answer_hold after stream_begin must refuse")
}

@(private)
hold_no_loop_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	out := cast(^bool)data
	_, ok := answer_hold(r)
	out^ = ok
}

// A request built without a server loop has no loop to hold on: answer_hold refuses.
@(test)
test_answer_hold_without_server_loop_refused :: proc(t: ^testing.T) {
	arena: vmem.Arena
	defer vmem.arena_destroy(&arena)
	ctx: Ctx(Hold_State)
	ctx.arena = vmem.arena_allocator(&arena)
	held_ok := true
	_ = on_answer(&ctx, hold_no_loop_hook, rawptr(&held_ok))
	res := text(200, "x")
	run: Answer_Run
	testing.expect(t, !hooks_answer(&ctx.request, &res, ctx._hooks, &run))
	testing.expect(t, !held_ok, "answer_hold without a server loop must refuse")
}
