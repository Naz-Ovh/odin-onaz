package ono

import "onaz:ono/middleware"
import "core:sync"
import "core:testing"
import "core:time"
import loop "onaz:net/loop"

// Tests of the middleware core: configs next to procedures, skip, except, some, every, nesting,
// group and route level, many headers, static headers, hooks and the route pattern.

@(private)
core_ok :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, "ok")
}

@(private)
core_mark_a :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'A')
	return next(c)
}

@(private)
core_mark_b :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'B')
	return next(c)
}

@(private)
core_mark_c :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'C')
	return next(c)
}

@(private)
core_skip_path :: proc(r: ^Request) -> bool {
	return r.path == "/skip"
}

@(private)
core_skip_admin :: proc(r: ^Request) -> bool {
	return len(r.path) >= 6 && r.path[:6] == "/admin"
}

// core_need_a passes when the request has X-A, and fails with 401 when it has not.
@(private)
core_need_a :: proc(c: ^Ctx(Test_State)) -> Res {
	if len(req_header(c, "X-A")) == 0 {
		_ = header(c, "X-Failed", "a")
		return Http_Error{status = 401, message = "need a"}
	}
	_ = header(c, "X-Passed", "a")
	return next(c)
}

@(private)
core_need_b :: proc(c: ^Ctx(Test_State)) -> Res {
	if len(req_header(c, "X-B")) == 0 {
		return Http_Error{status = 403, message = "need b"}
	}
	_ = header(c, "X-Passed", "b")
	return next(c)
}

@(private)
core_start :: proc(t: ^testing.T, app: ^App(Test_State)) -> (Running_Server(Test_State), bool) {
	rs, err := start(app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, loop.Error.None)
	return rs, err == .None
}

@(private)
core_get :: proc(port: int, path: string, extra := "") -> Test_Response {
	buf: [512]u8
	n := copy(buf[:], "GET ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	return raw_request(port, string(buf[:n]))
}

@(test)
test_use_takes_procedures_and_configs :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_mark_a, middleware.Timing{}, middleware.Cors{}, core_mark_b)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	_, has_time := resp_header(&res, "X-Response-Time-Us")
	_, has_server := resp_header(&res, "Server-Timing")
	origin, has_origin := resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect(t, has_time && has_server, "timing headers")
	testing.expect(t, has_origin && origin == "*", "cors header")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "AB")
}

@(test)
test_except_skips_the_parts :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, except(&app, core_skip_path, core_mark_a, core_mark_b), core_mark_c)
	get(&app, "/skip", core_ok)
	get(&app, "/go", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/skip")
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "C")
	app.state.log_len = 0
	res = core_get(rs.port, "/go")
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "ABC")
}

@(test)
test_every_runs_all_in_order :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, every(&app, core_mark_a, core_mark_b), core_mark_c)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "ABC")
}

@(test)
test_some_first_pass_wins_and_last_failure_answers :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, some(&app, core_need_a, core_need_b))
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x", "X-A: 1\r\nX-B: 1\r\n")
	expect_ok(t, &res, 200, "ok")
	passed, _ := resp_header(&res, "X-Passed")
	testing.expect_value(t, passed, "a")
	res = core_get(rs.port, "/x", "X-B: 1\r\n")
	expect_ok(t, &res, 200, "ok")
	passed, _ = resp_header(&res, "X-Passed")
	testing.expect_value(t, passed, "b")
	_, has_failed := resp_header(&res, "X-Failed")
	testing.expect(t, !has_failed, "the header of a failed part must be dropped")
	res = core_get(rs.port, "/x")
	expect_ok(t, &res, 403, "need b")
}

@(test)
test_nesting_of_combinations :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	inner := some(&app, core_need_a, every(&app, core_need_b, core_mark_b))
	use(&app, except(&app, core_skip_admin, inner, core_mark_c), core_mark_a)
	get(&app, "/admin/x", core_ok)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/admin/x")
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "A")
	app.state.log_len = 0
	res = core_get(rs.port, "/x", "X-A: 1\r\n")
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "CA")
	app.state.log_len = 0
	res = core_get(rs.port, "/x", "X-B: 1\r\n")
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "BCA")
	res = core_get(rs.port, "/x")
	expect_ok(t, &res, 403, "need b")
}

@(test)
test_group_and_route_level :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	api := group(&app, "/api", middleware.Cors{allow_origins = []string{"https://app.example"}})
	sub := group(&api, "/v1", except(&app, core_skip_path, core_mark_a))
	get(&sub, "/x", core_ok, middleware.Timing{no_server_timing = true})
	get(&api, "/y", core_ok)
	get(&app, "/z", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/api/v1/x", "Origin: https://app.example\r\n")
	expect_ok(t, &res, 200, "ok")
	origin, _ := resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect_value(t, origin, "https://app.example")
	_, has_time := resp_header(&res, "X-Response-Time-Us")
	_, has_server := resp_header(&res, "Server-Timing")
	testing.expect(t, has_time && !has_server, "route level timing with Server-Timing off")
	res = core_get(rs.port, "/api/y", "Origin: https://app.example\r\n")
	_, has_time = resp_header(&res, "X-Response-Time-Us")
	_, has_origin := resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect(t, !has_time && has_origin, "the group has cors, and the route of the group has no timing")
	res = core_get(rs.port, "/z", "Origin: https://app.example\r\n")
	_, has_origin = resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect(t, !has_origin, "a route outside the group has no cors")
}

@(private)
core_many_headers :: proc(c: ^Ctx(Test_State)) -> Res {
	names := [?]string{
		"X-H00", "X-H01", "X-H02", "X-H03", "X-H04", "X-H05", "X-H06", "X-H07", "X-H08", "X-H09",
		"X-H10", "X-H11", "X-H12", "X-H13", "X-H14", "X-H15", "X-H16", "X-H17", "X-H18", "X-H19",
	}
	for name in names {
		if !header(c, name, "v") {
			return Http_Error{status = 500, message = "a header was dropped"}
		}
	}
	_ = header(c, "x-h03", "changed")
	return next(c)
}

@(test)
test_more_than_sixteen_headers_are_all_sent :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_many_headers)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	for name in ([?]string{"X-H00", "X-H07", "X-H08", "X-H15", "X-H16", "X-H19"}) {
		value, has := resp_header(&res, name)
		testing.expectf(t, has && value == "v", "header %s: %q", name, value)
	}
	value, _ := resp_header(&res, "X-H03")
	testing.expect_value(t, value, "changed")
	testing.expect_value(t, resp_header_count(&res, "X-H03"), 1)
}

@(private)
Static_Test_Data :: struct {
	frame: Static_Header,
	other: Static_Header,
}

@(private)
static_test_data: Static_Test_Data

@(private)
core_static_headers :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = header_static(c, static_test_data.frame)
	_ = header_static(c, static_test_data.other)
	_ = header(c, "x-other", "dynamic")
	_ = header(c, "Cookie-Like", "plain")
	_ = header_static(c, static_test_data.frame)
	return next(c)
}

@(test)
test_static_header_is_sent_and_can_be_replaced :: proc(t: ^testing.T) {
	ok: bool
	static_test_data.frame, ok = static_header("X-Frame-Options", "DENY", context.allocator)
	testing.expect(t, ok, "static_header")
	static_test_data.other, ok = static_header("X-Other", "fixed", context.allocator)
	testing.expect(t, ok, "static_header other")
	defer {
		delete(static_test_data.frame.line)
		delete(static_test_data.other.line)
	}
	_, bad_value := static_header("X-Bad", "a\r\nb", context.allocator)
	testing.expect(t, !bad_value, "a line break in a value must be refused")
	_, bad_name := static_header("Bad Name", "a", context.allocator)
	testing.expect(t, !bad_name, "a space in a name must be refused")
	_, framing := static_header("Content-Length", "5", context.allocator)
	testing.expect(t, !framing, "a framing header must be refused")

	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_static_headers)
	get(&app, "/x", core_ok)
	rs, started := core_start(t, &app)
	if !started {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	frame, _ := resp_header(&res, "X-Frame-Options")
	testing.expect_value(t, frame, "DENY")
	testing.expect_value(t, resp_header_count(&res, "X-Frame-Options"), 1)
	value, _ := resp_header(&res, "X-Other")
	testing.expect_value(t, value, "dynamic")
	testing.expect_value(t, resp_header_count(&res, "X-Other"), 1)
}

@(private)
core_header_injection :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = header(c, "X-Evil", "a\r\nInjected: yes")
	return next(c)
}

@(test)
test_header_with_line_break_is_not_sent :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_header_injection)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	_, has_evil := resp_header(&res, "X-Evil")
	_, has_injected := resp_header(&res, "Injected")
	testing.expect(t, !has_evil && !has_injected, "a value with a line break must never reach the wire")
}

@(private)
core_hook_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	st := (^Test_State)(data)
	body, is_body := res.(Body)
	log_add(st, 'a' if is_body else '?')
	if is_body {
		log_add(st, u8('0' + body.status / 100 % 10))
	}
	_ = header(r, "X-Hooked", "yes")
}

@(private)
core_hook_answer_two :: proc(r: ^Request, res: ^Res, data: rawptr) {
	log_add((^Test_State)(data), 'b')
}

@(private)
core_hook_finish :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	st := (^Test_State)(data)
	sync.atomic_store_explicit(&st.counter, int(status) * 1000 + body_bytes, .Relaxed)
	st.hits += 1
}

@(private)
core_hooks :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = on_answer(c, core_hook_answer, c.app)
	_ = on_answer(c, core_hook_answer_two, c.app)
	_ = on_finish(c, core_hook_finish, c.app)
	log_add(c.app, 'm')
	return next(c)
}

@(private)
core_fail :: proc(c: ^Ctx(Test_State)) -> Res {
	return Http_Error{status = 418, message = "teapot"}
}

@(private)
core_wait_hits :: proc(st: ^Test_State, want: int) {
	for _ in 0 ..< 200 {
		if st.hits >= want {
			return
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(test)
test_hooks_run_in_reverse_order_with_the_final_answer :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_hooks)
	get(&app, "/x", core_ok)
	get(&app, "/fail", core_fail)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	hooked, _ := resp_header(&res, "X-Hooked")
	testing.expect_value(t, hooked, "yes")
	core_wait_hits(&app.state, 1)
	// The newest hook runs first: b, then a with its answer.
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "mba2")
	testing.expect_value(t, sync.atomic_load_explicit(&app.state.counter, .Relaxed), 200 * 1000 + 2)
	// An Http_Error that nobody handles reaches the hook as its plain Body.
	app.state.log_len = 0
	res = core_get(rs.port, "/fail")
	expect_ok(t, &res, 418, "teapot")
	core_wait_hits(&app.state, 2)
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "mba4")
	testing.expect_value(t, sync.atomic_load_explicit(&app.state.counter, .Relaxed), 418 * 1000 + 6)
}

@(private)
core_error_handler :: proc(c: ^Ctx(Test_State), e: Http_Error) -> Res {
	return text(e.status, "handled")
}

@(test)
test_hooks_see_the_answer_of_the_error_handler :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_hooks)
	on_error(&app, core_error_handler)
	get(&app, "/fail", core_fail)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/fail")
	expect_ok(t, &res, 418, "handled")
	hooked, _ := resp_header(&res, "X-Hooked")
	testing.expect_value(t, hooked, "yes")
	core_wait_hits(&app.state, 1)
	testing.expect_value(t, sync.atomic_load_explicit(&app.state.counter, .Relaxed), 418 * 1000 + 7)
}

@(private)
core_stream :: proc(c: ^Ctx(Test_State)) -> Res {
	if !stream_begin(c, 200, "text/plain") {
		return Http_Error{status = 500, message = "stream"}
	}
	_, _ = write_str(c, "hello")
	_ = end(c)
	return streamed()
}

@(test)
test_answer_hook_does_not_run_for_a_started_stream :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_hooks)
	get(&app, "/s", core_stream)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/s")
	testing.expect(t, res.ok && res.status == 200, "stream answer")
	_, has_hooked := resp_header(&res, "X-Hooked")
	testing.expect(t, !has_hooked, "no answer hook for a stream")
	core_wait_hits(&app.state, 1)
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "m")
	testing.expect_value(t, sync.atomic_load_explicit(&app.state.counter, .Relaxed), 200 * 1000 + 5)
}

@(private)
core_pattern :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, route_pattern(c))
}

@(private)
core_pattern_mw :: proc(c: ^Ctx(Test_State)) -> Res {
	// A request value is reachable with a ^Request too.
	_ = set_value(c, route_pattern(c))
	res := next(c)
	if v, found := value(c, string); found && len(v) > 0 {
		_ = header(c, "X-Pattern", v)
	}
	return res
}

@(test)
test_route_pattern_and_values_with_a_request :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, core_pattern_mw)
	api := group(&app, "/api", core_mark_a)
	get(&api, "/users/:id", core_pattern)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/api/users/7")
	expect_ok(t, &res, 200, "/api/users/:id")
	pattern, _ := resp_header(&res, "X-Pattern")
	testing.expect_value(t, pattern, "/api/users/:id")
	res = core_get(rs.port, "/nothing")
	expect_ok(t, &res, 404, "Not Found\n")
	_, has_pattern := resp_header(&res, "X-Pattern")
	testing.expect(t, !has_pattern, "no pattern for a 404")
}

@(test)
test_old_names_keep_working :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{}, App_Options{cors = middleware.Cors{allow_origins = []string{"https://a.example"}}})
	defer app_destroy(&app)
	wrapper :: proc(c: ^Ctx(Test_State)) -> Res {
		return cors_with(c, middleware.cors)
	}
	timed :: proc(c: ^Ctx(Test_State)) -> Res {
		return timing_with(c, middleware.timing)
	}
	use(&app, wrapper, timed, middleware.zstd, middleware.timing)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x", "Origin: https://a.example\r\n")
	expect_ok(t, &res, 200, "ok")
	origin, _ := resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect_value(t, origin, "https://a.example")
	_, has_time := resp_header(&res, "X-Response-Time-Us")
	testing.expect(t, has_time, "timing_with")
}

@(private)
core_bad_app :: proc(mw: Middleware(Test_State)) -> (loop.Error, bool) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, mw)
	get(&app, "/x", core_ok)
	rs, err := start(&app, "127.0.0.1", 0, 1)
	if err == .None {
		stop(&rs)
	}
	return err, len(app_error(&app)) > 0
}

@(test)
test_wrong_settings_are_an_app_error :: proc(t: ^testing.T) {
	never :: proc(r: ^Request, origin: string) -> bool {
		return false
	}
	keep := app_init(Test_State, Test_State{}) // It owns the parts of the combinations below.
	defer app_destroy(&keep)
	bad := [?]Middleware(Test_State){
		middleware.Cors{allow_origins = []string{"https://a.example"}, allow_origin_fn = never},
		middleware.Cors{allow_origins = []string{"https://a.example/"}},
		middleware.Cors{allow_origins = []string{"a.example"}},
		middleware.Cors{allow_origins = []string{"https://a.*.example"}},
		middleware.Cors{allow_origins = []string{"https://*"}},
		middleware.Cors{allow_methods = "GET\r\nX: y"},
		middleware.Cors{expose_headers = "a\nb"},
		middleware.Timing{metric = "has space"},
		middleware.Timing{metric = "a-very-very-very-long-metric-name-that-is-too-long"},
		except(&keep, nil, core_mark_a),
		some(&keep),
		middleware.Cors{skip = nil, allow_origins = []string{""}},
	}
	for mw, i in bad {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .Invalid && has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}

@(test)
test_a_combination_can_be_used_twice :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	inner := every(&app, core_mark_a)
	use(&app, except(&app, core_skip_path, inner))
	use(&app, inner)
	testing.expect_value(t, app_error(&app), "")
}

@(test)
test_valid_settings_start :: proc(t: ^testing.T) {
	keep := app_init(Test_State, Test_State{}) // It owns the parts of the combinations below.
	defer app_destroy(&keep)
	good := [?]Middleware(Test_State){
		middleware.Cors{},
		middleware.Cors{allow_origins = []string{"https://a.example", "https://*.b.example:8443", "null"}},
		middleware.Cors{allow_credentials = true, max_age = -1},
		middleware.Timing{no_response_time = true, no_server_timing = true},
		middleware.Timing{metric = "app"},
		middleware.Zstd{min_bytes = 10, level = 3},
		except(&keep, core_skip_path),
		every(&keep),
	}
	for mw, i in good {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .None && !has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}

// core_setup_cors registers settings that live on its own stack.
@(private)
core_setup_cors :: #force_no_inline proc(a: ^App(Test_State)) {
	use(a, middleware.Cors{allow_origins = []string{"https://a.example", "https://b.example"}})
}

@(private)
core_overwrite_stack :: #force_no_inline proc() -> int {
	junk: [4096]u8
	for &b, i in junk {
		b = u8(i * 7 + 1)
	}
	sum := 0
	for b in junk {
		sum += int(b)
	}
	return sum
}

@(test)
test_settings_may_live_on_the_stack_of_a_setup_procedure :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	core_setup_cors(&app)
	testing.expect(t, core_overwrite_stack() > 0)
	get(&app, "/x", core_ok)
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start: %v (%s)", err, app_error(&app))
	if err != .None {
		return
	}
	defer stop(&rs)
	res := raw_request(rs.port, "GET /x HTTP/1.1\r\nHost: x\r\nOrigin: https://b.example\r\nConnection: close\r\n\r\n")
	origin, _ := resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect_value(t, origin, "https://b.example")
}
