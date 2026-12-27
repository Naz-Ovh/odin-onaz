package realtime

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"
import "onaz:valo"

// Rt_Counter indexes the counters of Rt_State.
Rt_Counter :: enum {
	Opens,
	Closes,
	Moves,
	Saves,
	Slow,
}

// Rt_Move is one typed event payload of the tests.
Rt_Move :: struct {
	dx: i32,
	dy: i32,
}

// Rt_Save_In is one typed question payload of the tests.
Rt_Save_In :: struct {
	name: string,
	qty:  i32,
}

// Rt_Saved is the answer payload of the tests.
Rt_Saved :: struct {
	name: string,
	qty:  i32,
}

// Rt_Ack is the acknowledgement payload of the tests.
Rt_Ack :: struct {
	count: i32,
}

// Rt_Note is the published payload of the tests.
Rt_Note :: struct {
	text: string,
}

// Rt_Conn is the per-connection data of the tests.
Rt_Conn :: struct {
	count: i32,
}

// Rt_Job carries one deferred answer to a worker thread of the tests.
Rt_Job :: struct {
	answer: Answer,
	st:     ^Rt_State,
}

// Rt_State is the app state of the tests, guarded by its own mutex across loops.
Rt_State :: struct {
	mu:             sync.Mutex,
	done:           sync.Sema,
	counts:         [5]int,
	deferred:       [8]Answer,
	deferred_count: int,
	thread_ok:      bool,
	thread:         ^thread.Thread,
	last_close:     u16,
	app:            ^ono.App(Rt_State),
}

// st_bump increments one counter of a test state.
st_bump :: proc(st: ^Rt_State, c: Rt_Counter) {
	sync.mutex_lock(&st.mu)
	st.counts[int(c)] += 1
	sync.mutex_unlock(&st.mu)
}

// st_count reads one counter of a test state.
st_count :: proc(st: ^Rt_State, c: Rt_Counter) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.counts[int(c)]
}

// st_wait waits until one counter reaches want.
st_wait :: proc(t: ^testing.T, st: ^Rt_State, c: Rt_Counter, want: int) {
	for _ in 0 ..< 400 {
		if st_count(st, c) >= want {
			return
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expectf(t, st_count(st, c) >= want, "counter did not reach %d", want)
}

// st_store_deferred keeps one deferred answer of a test.
st_store_deferred :: proc(st: ^Rt_State, a: Answer) {
	sync.mutex_lock(&st.mu)
	if st.deferred_count < len(st.deferred) {
		st.deferred[st.deferred_count] = a
		st.deferred_count += 1
	}
	sync.mutex_unlock(&st.mu)
}

// st_deferred reads one stored deferred answer of a test.
st_deferred :: proc(st: ^Rt_State, idx: int) -> Answer {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.deferred[idx]
}

// rt_open_default counts opens and joins the live topic of the tests.
rt_open_default :: proc(ws: ^ono.Ws(Rt_State)) {
	st_bump(ws.app, .Opens)
	_ = ono.ws_join(ws, "live")
}

// rt_close_default counts closes and keeps the last close code.
rt_close_default :: proc(ws: ^ono.Ws(Rt_State), code: u16, reason: string) {
	_ = reason
	sync.mutex_lock(&ws.app.mu)
	ws.app.last_close = code
	sync.mutex_unlock(&ws.app.mu)
	st_bump(ws.app, .Closes)
}

// rt_on_move counts a move and acknowledges it with the per-connection counter.
rt_on_move :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Move) {
	_ = m
	st_bump(ws.app, .Moves)
	conn := data(ws, Rt_Conn)
	if conn != nil {
		conn.count += 1
		_ = emit(ws, "ack", Rt_Ack{count = conn.count})
	}
}

// rt_ask_save doubles the saved quantity.
rt_ask_save :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Save_In) -> (Rt_Saved, Error) {
	_ = ws
	st_bump(ws.app, .Saves)
	return Rt_Saved{name = m.name, qty = m.qty * 2}, {}
}

// rt_ask_fail always refuses with a handler error.
rt_ask_fail :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Save_In) -> (Rt_Saved, Error) {
	_ = ws
	_ = m
	return {}, Error{code = "nope", message = "not saved"}
}

// rt_check_save validates a save payload with the valo fields that ono uses for JSON bodies.
rt_check_save :: proc(v: ^Rt_Save_In) -> Error {
	fields := [2]valo.Field {
		valo.field("name", &v.name, .Required, valo.min(1)),
		valo.field("qty", &v.qty, .Required, valo.min(1)),
	}
	report := valo.validate(fields[:])
	defer valo.report_destroy(&report)
	if report.ok {
		return {}
	}
	issue := report.issues[0]
	msg := issue.message
	if len(msg) == 0 {
		msg = valo.default_message(issue.code)
	}
	return Error{code = "invalid", message = msg}
}

// rt_ask_slow takes a deferred answer and stores it for the test.
rt_ask_slow :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Save_In) -> (Rt_Saved, Error) {
	a, ok := answer_later(ws)
	if ok {
		st_store_deferred(ws.app, a)
	}
	st_bump(ws.app, .Slow)
	return Rt_Saved{name = m.name, qty = -1}, {}
}

// rt_thread_answer answers one deferred question from a worker thread of the tests.
rt_thread_answer :: proc(data: rawptr) {
	job := cast(^Rt_Job)data
	ok := answer(job.answer, Rt_Saved{name = "thread", qty = 9})
	sync.mutex_lock(&job.st.mu)
	job.st.thread_ok = ok
	sync.mutex_unlock(&job.st.mu)
	sync.sema_post(&job.st.done)
	free(job)
}

// rt_ask_slow_thread takes a deferred answer and hands it to a worker thread.
rt_ask_slow_thread :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Save_In) -> (Rt_Saved, Error) {
	_ = m
	a, ok := answer_later(ws)
	if !ok {
		return Rt_Saved{name = "none", qty = -2}, {}
	}
	job := new(Rt_Job)
	if job == nil {
		_ = answer_error(a, "internal", "out of memory")
		return Rt_Saved{name = "none", qty = -2}, {}
	}
	job^ = Rt_Job{answer = a, st = ws.app}
	th := thread.create_and_start_with_data(rawptr(job), rt_thread_answer)
	sync.mutex_lock(&ws.app.mu)
	ws.app.thread = th
	sync.mutex_unlock(&ws.app.mu)
	st_bump(ws.app, .Slow)
	return Rt_Saved{name = "ignored", qty = -1}, {}
}

// rt_on_bye acknowledges one message and then closes the connection from inside the handler.
rt_on_bye :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Move) {
	_ = m
	_ = emit(ws, "ack", Rt_Ack{count = 77})
	ono.ws_close(ws, 4000, "bye now")
}

// rt_on_shout publishes one note to the live topic of the tests.
rt_on_shout :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Save_In) {
	_ = ws
	if ws.app.app != nil {
		_ = publish(ws.app.app, "live", "note", Rt_Note{text = m.name})
	}
}

// rt_begin registers cfg on app, starts it on an ephemeral port and returns the running server.
rt_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Rt_State),
	cfg: Events(Rt_State),
	opts: ono.Ws_Options,
	loops: int,
) -> (rs: ono.Running_Server(Rt_State), ok: bool) {
	app.state.app = app
	events(app, "/live/:id", cfg, opts)
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expectf(t, err == .None, "start failed: %v", err)
	rs = started
	return rs, err == .None
}

@(test)
test_realtime_event_and_ask_happy :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_begin(t, &app, Events(Rt_State) {
		on = {on("move", rt_on_move), ask("save", rt_ask_save)},
		open = rt_open_default,
		close = rt_close_default,
	}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	// Key order does not matter; data is decoded from the raw span either way.
	rt_send_text(t, &c, `{"data":{"dy":2,"dx":1},"event":"move"}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":1}}`)
	rt_send_text(t, &c, `{"event":"move","data":{"dx":1,"dy":2}}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":2}}`)
	rt_send_text(t, &c, `{"id":7,"event":"save","data":{"name":"ada","qty":3}}`)
	rt_expect_text(t, &c, `{"id":7,"data":{"name":"ada","qty":6}}`)
	rt_send_text(t, &c, `{"data":{"name":"bo","qty":4},"event":"save","id":"req-1"}`)
	rt_expect_text(t, &c, `{"id":"req-1","data":{"name":"bo","qty":8}}`)
	st_wait(t, &app.state, .Moves, 2)
	st_wait(t, &app.state, .Saves, 2)
}

@(test)
test_realtime_handler_error_and_validation :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {
			ask("fail", rt_ask_fail),
			ask_checked("save", rt_ask_save, rt_check_save),
		},
		open = rt_open_default,
		close = rt_close_default,
	}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"id":1,"event":"fail","data":{"name":"a","qty":1}}`)
	rt_expect_text(t, &c, `{"id":1,"error":{"code":"nope","message":"not saved"}}`)
	rt_send_text(t, &c, `{"id":2,"event":"save","data":{"name":"a","qty":0}}`)
	rt_expect_contains(t, &c, `"id":2,"error":{"code":"invalid"`)
	testing.expect_value(t, st_count(&app.state, .Saves), 0)
	rt_send_text(t, &c, `{"id":3,"event":"save","data":{"name":"a","qty":2}}`)
	rt_expect_text(t, &c, `{"id":3,"data":{"name":"a","qty":4}}`)
	st_wait(t, &app.state, .Saves, 1)
}

@(test)
test_realtime_unknown_bad_and_wrong_types :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_begin(t, &app, Events(Rt_State) {
		on = {on("move", rt_on_move), ask("save", rt_ask_save)},
		open = rt_open_default,
		close = rt_close_default,
	}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"event":"unlisted-event-name","data":{}}`)
	got := rt_next_text(t, &c)
	testing.expect_value(t, got, `{"event":"error","error":{"code":"unknown_event","message":"unknown event"}}`)
	rt_send_text(t, &c, `{"id":9,"event":"nope","data":{}}`)
	rt_expect_text(t, &c, `{"id":9,"error":{"code":"unknown_event","message":"unknown event"}}`)
	rt_send_text(t, &c, `not json`)
	rt_expect_text(t, &c, `{"event":"error","error":{"code":"bad_json","message":"invalid JSON"}}`)
	rt_send_text(t, &c, `[1,2]`)
	rt_expect_text(t, &c, `{"event":"error","error":{"code":"bad_envelope","message":"message must be one object with id, event and data"}}`)
	rt_send_text(t, &c, `{"event":"move","data":{"dx":"wide","dy":1}}`)
	rt_expect_text(t, &c, `{"event":"error","error":{"code":"bad_data","message":"data has the wrong type or shape"}}`)
	rt_send_text(t, &c, `{"id":4,"event":"save"}`)
	rt_expect_text(t, &c, `{"id":4,"error":{"code":"bad_data","message":"data is required"}}`)
	rt_send_text(t, &c, `{"id":5,"event":"move","data":{"dx":1,"dy":1}}`)
	rt_expect_text(t, &c, `{"id":5,"error":{"code":"not_a_question","message":"this event does not answer questions"}}`)
	rt_send_text(t, &c, `{"event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_text(t, &c, `{"event":"error","error":{"code":"missing_id","message":"this event is a question and needs an id"}}`)
	rt_send_frame(t, &c, 2, []u8{1, 2, 3})
	rt_expect_text(t, &c, `{"event":"error","error":{"code":"bad_json","message":"text messages must be JSON"}}`)
	// None of the errors closed the connection or reached a handler.
	testing.expect_value(t, st_count(&app.state, .Moves), 0)
	testing.expect_value(t, st_count(&app.state, .Saves), 0)
	rt_send_text(t, &c, `{"event":"move","data":{"dx":1,"dy":1}}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":1}}`)
}

@(test)
test_realtime_id_rules :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_begin(t, &app, Events(Rt_State) {
		on = {on("move", rt_on_move), ask("save", rt_ask_save)},
		open = rt_open_default,
		close = rt_close_default,
	}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"id":9007199254740992,"event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_text(t, &c, `{"id":9007199254740992,"data":{"name":"a","qty":2}}`)
	rt_send_text(t, &c, `{"id":-3,"event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_text(t, &c, `{"id":-3,"data":{"name":"a","qty":2}}`)
	rt_send_text(t, &c, `{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_text(t, &c, `{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","data":{"name":"a","qty":2}}`)
	rt_send_text(t, &c, `{"id":9007199254740993,"event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_contains(t, &c, `"code":"invalid_id"`)
	rt_send_text(t, &c, `{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_contains(t, &c, `"code":"invalid_id"`)
	rt_send_text(t, &c, `{"id":true,"event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_contains(t, &c, `"code":"invalid_id"`)
	rt_send_text(t, &c, `{"id":7.5,"event":"save","data":{"name":"a","qty":1}}`)
	rt_expect_contains(t, &c, `"code":"invalid_id"`)
	st_wait(t, &app.state, .Saves, 3)
}

@(test)
test_realtime_startup_errors :: proc(t: ^testing.T) {
	// Two handlers with one name.
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		cfg := Events(Rt_State) {
			on = {on("move", rt_on_move), ask("save", rt_ask_save)},
			open = rt_open_default,
			close = rt_close_default,
		}
		cfg.on = {on("move", rt_on_move), on("move", rt_on_move)}
		events(&app, "/live", cfg, ono.Ws_Options{})
		testing.expect(t, len(ono.app_error(&app)) > 0, "duplicate name noted")
	}
	// An empty name.
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		cfg := Events(Rt_State) {
			on = {on("move", rt_on_move), ask("save", rt_ask_save)},
			open = rt_open_default,
			close = rt_close_default,
		}
		cfg.on = {on("", rt_on_move)}
		events(&app, "/live", cfg, ono.Ws_Options{})
		testing.expect(t, len(ono.app_error(&app)) > 0, "empty name noted")
	}
	// A nil handler.
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		nil_move: proc(ws: ^ono.Ws(Rt_State), m: Rt_Move)
		cfg := Events(Rt_State) {
			on = {on("move", rt_on_move), ask("save", rt_ask_save)},
			open = rt_open_default,
			close = rt_close_default,
		}
		cfg.on = {on("move", nil_move)}
		events(&app, "/live", cfg, ono.Ws_Options{})
		testing.expect(t, len(ono.app_error(&app)) > 0, "nil handler noted")
	}
	// No handlers at all.
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		cfg := Events(Rt_State){}
		events(&app, "/live", cfg, ono.Ws_Options{})
		testing.expect(t, len(ono.app_error(&app)) > 0, "no handler noted")
	}
	// A negative limit and a wrong question cap.
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		cfg := Events(Rt_State) {
			on = {on("move", rt_on_move), ask("save", rt_ask_save)},
			open = rt_open_default,
			close = rt_close_default,
		}
		cfg.limit = Limit{messages_per_second = -1}
		events(&app, "/live", cfg, ono.Ws_Options{})
		testing.expect(t, len(ono.app_error(&app)) > 0, "negative limit noted")
	}
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		cfg := Events(Rt_State) {
			on = {on("move", rt_on_move), ask("save", rt_ask_save)},
			open = rt_open_default,
			close = rt_close_default,
		}
		cfg.max_open_questions = MAX_OPEN_QUESTIONS_LIMIT + 1
		events(&app, "/live", cfg, ono.Ws_Options{})
		testing.expect(t, len(ono.app_error(&app)) > 0, "question cap noted")
	}
	// A clean configuration has no problem.
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		events(&app, "/live", Events(Rt_State) {
			on = {on("move", rt_on_move), ask("save", rt_ask_save)},
			open = rt_open_default,
			close = rt_close_default,
		}, ono.Ws_Options{})
		testing.expect_value(t, ono.app_error(&app), "")
	}
}
