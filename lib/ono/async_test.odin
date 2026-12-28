package ono

import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono/middleware"
import task "onaz:task/async"

@(private = "file")
Asy_State :: struct {
	thread_id: int,
	ans_count: int,
	fin_count: int,
	err_seen:  bool,
}

@(private = "file")
Asy_Echo_Out :: struct {
	id: string,
	q:  string,
	h:  string,
	ck: string,
	b:  string,
}

// asy_echo waits first, then reads everything from the request: the copies must stay valid.
@(private = "file")
asy_echo :: proc(c: ^Ctx(Asy_State)) -> Res {
	// Relaxed: the test thread reads it after the answer, which synchronizes through the loop post.
	sync.atomic_store_explicit(&c.app.thread_id, sync.current_thread_id(), .Relaxed)
	task.sleep(20 * time.Millisecond)
	id := param(c, "id") or_return
	q := query(c, "q")
	h := req_header(c, "X-Test")
	ck := cookie(c, "sid")
	b := string(body(c))
	_ = header(c, "X-Async", "yes")
	_ = set_cookie(c, Cookie{name = "b", value = "1", path = "/"})
	return json(c, 200, Asy_Echo_Out{id, q, h, ck, b})
}

@(private = "file")
asy_json :: proc(c: ^Ctx(Asy_State)) -> Res {
	task.sleep(10 * time.Millisecond)
	v := bind_json(c, struct {
		name: string,
	}) or_return
	return text(201, v.name)
}

@(test)
test_async_routes_methods_and_values :: proc(t: ^testing.T) {
	app := app_init(Asy_State, Asy_State{})
	defer app_destroy(&app)
	before := sync.current_thread_id()
	get_async(&app, "/items/:id", asy_echo)
	post_async(&app, "/json", asy_json)
	put_async(&app, "/put/:id", asy_echo)
	patch_async(&app, "/patch/:id", asy_echo)
	delete_async(&app, "/del/:id", asy_echo)
	on_async(&app, []string{"PURGE"}, []string{"/any/:id"}, asy_echo)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/items/42?q=x", nil, []Header_Pair{
		{name = "X-Test", value = "abc"},
		{name = "Cookie", value = "sid=7"},
	})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	got: Asy_Echo_Out
	defer {
		delete(got.id)
		delete(got.q)
		delete(got.h)
		delete(got.ck)
		delete(got.b)
	}
	testing.expect(t, test_json(&a, &got), "json answer")
	testing.expect_value(t, got.id, "42")
	testing.expect_value(t, got.q, "x")
	testing.expect_value(t, got.h, "abc")
	testing.expect_value(t, got.ck, "7")
	v, has := test_header(&a, "X-Async")
	testing.expect(t, has && v == "yes", "async header")
	_, has_cookie := test_header(&a, "Set-Cookie")
	testing.expect(t, has_cookie, "async cookie")
	testing.expect(t, sync.atomic_load(&app.state.thread_id) != before, "handler ran on the loop thread")

	body := transmute([]u8)string(`{"name":"book"}`)
	a = test_send(client, "POST", "/json", body, []Header_Pair{
		{name = "Content-Type", value = "application/json"},
	})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 201)
	testing.expect_value(t, string(a.body), "book")
	for method in ([5]string{"PUT", "PATCH", "DELETE", "PURGE", "GET"}) {
		path := "/put/1"
		switch method {
		case "PATCH":
			path = "/patch/1"
		case "DELETE":
			path = "/del/1"
		case "PURGE":
			path = "/any/1"
		case "GET":
			path = "/items/1"
		case "PUT":
		}
		a = test_send(client, method, path)
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
	}
	// The route list sees the async routes like any other route.
	list := routes(&app)
	defer delete(list)
	testing.expect_value(t, len(list), 6)
}

@(private = "file")
asy_build_report :: proc(x: int) -> int {
	time.sleep(10 * time.Millisecond)
	return x * 2
}

// asy_thread_handler waits, then awaits heavy work on a blocking-pool thread.
@(private = "file")
asy_thread_handler :: proc(c: ^Ctx(Asy_State)) -> Res {
	task.sleep(10 * time.Millisecond)
	data := task.await(task.thread(asy_build_report, 42))
	task.sleep(10 * time.Millisecond)
	num_buf: [24]u8
	num := strconv.write_int(num_buf[:], i64(data), 10)
	return text(200, strings.concatenate({"report:", num}, c.arena))
}

@(private = "file")
asy_fail :: proc(c: ^Ctx(Asy_State)) -> Res {
	task.sleep(10 * time.Millisecond)
	_ = header(c, "X-From-Handler", "1")
	return err(422, "bad input")
}

@(private = "file")
asy_ans_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	(cast(^Asy_State)data).ans_count += 1
}

@(private = "file")
asy_fin_hook :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Asy_State)data
	st.fin_count += 1
}

@(private = "file")
asy_error_handler :: proc(c: ^Ctx(Asy_State), e: Http_Error) -> Res {
	c.app.err_seen = true
	return text(e.status, strings.concatenate({"err:", e.message}, c.arena))
}

@(test)
test_async_await_thread_error_and_hooks :: proc(t: ^testing.T) {
	app := app_init(Asy_State, Asy_State{})
	defer app_destroy(&app)
	on_error(&app, asy_error_handler)
	use(&app, proc(c: ^Ctx(Asy_State)) -> Res {
		_ = on_answer(c, asy_ans_hook, c.app)
		_ = on_finish(c, asy_fin_hook, c.app)
		return next(c)
	})
	get_async(&app, "/report", asy_thread_handler)
	get_async(&app, "/fail", asy_fail)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/report")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "report:84")
	a = test_send(client, "GET", "/fail")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 422)
	testing.expect_value(t, string(a.body), "err:bad input")
	v, has := test_header(&a, "X-From-Handler")
	testing.expect(t, has && v == "1", "handler header on error")
	testing.expect(t, app.state.err_seen, "error handler did not run")
	testing.expect_value(t, app.state.ans_count, 2)
	testing.expect_value(t, app.state.fin_count, 2)
}

@(private = "file")
Asy_Inner :: struct {
	name: string,
}

@(private = "file")
asy_inner_handler :: proc(c: ^Ctx(Asy_Inner)) -> Res {
	task.sleep(10 * time.Millisecond)
	id := param(c, "id") or_return
	return text(200, strings.concatenate({c.app.name, "|", id, "|", full_path(c)}, c.arena))
}

@(private = "file")
asy_some_next :: proc(c: ^Ctx(Asy_State)) -> Res {
	task.sleep(5 * time.Millisecond)
	v := req_header(c, "X-Pass")
	if len(v) == 0 {
		return err(401, "no pass")
	}
	return next(c)
}

@(private = "file")
asy_some_reject :: proc(c: ^Ctx(Asy_State)) -> Res {
	_ = c
	return err(403, "reject")
}

@(private = "file")
asy_after_next :: proc(c: ^Ctx(Asy_State)) -> Res {
	return text(200, strings.concatenate({"after:", req_header(c, "X-Pass")}, c.arena))
}

@(private = "file")
asy_async_ok :: proc(c: ^Ctx(Asy_State)) -> Res {
	task.sleep(5 * time.Millisecond)
	_ = header(c, "X-Async-Ok", "1")
	return text(200, "async-alt")
}

@(private = "file")
asy_plain_reject :: proc(c: ^Ctx(Asy_State)) -> Res {
	_ = c
	return err(403, "plain-reject")
}

@(private = "file")
asy_skip_path :: proc(r: ^Request) -> bool {
	return r.path == "/ex"
}

@(test)
test_async_mounted_and_in_some_except :: proc(t: ^testing.T) {
	outer := app_init(Asy_State, Asy_State{})
	defer app_destroy(&outer)
	inner := app_init(Asy_Inner, Asy_Inner{name = "in"})
	defer app_destroy(&inner)
	get_async(&inner, "/leaf/:id", asy_inner_handler)
	if !testing.expect(t, mount(&outer, "/m", &inner)) {
		return
	}
	get(&outer, "/wrap", asy_after_next, async(asy_some_next))
	get(&outer, "/some", asy_async_ok, some(&outer, asy_plain_reject, async(asy_async_ok)))
	get(&outer, "/ex", asy_after_next, except(&outer, asy_skip_path, async(asy_some_reject)))
	get(&outer, "/ex2", asy_after_next, except(&outer, asy_skip_path, async(asy_some_reject)))
	client, err := test_client(&outer, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/m/leaf/9")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "in|9|/m/leaf/9")
	a = test_send(client, "GET", "/wrap", nil, []Header_Pair{{name = "X-Pass", value = "ok"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "after:ok")
	a = test_send(client, "GET", "/wrap")
	testing.expect_value(t, a.status, 401)
	a = test_send(client, "GET", "/some")
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "async-alt")
	a = test_send(client, "GET", "/ex", nil, []Header_Pair{{name = "X-Pass", value = "ok"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "after:ok")
	a = test_send(client, "GET", "/ex2", nil, []Header_Pair{{name = "X-Pass", value = "ok"}})
	testing.expect_value(t, a.status, 403)
}

@(private = "file")
Asy_Own_State :: struct {
	ans_count: int,
	fin_count: int,
}

@(private = "file")
asy_own_ans :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	(cast(^Asy_Own_State)data).ans_count += 1
}

@(private = "file")
asy_own_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = bytes
	(cast(^Asy_Own_State)data).fin_count += 1
}

@(private = "file")
asy_own_hooks :: proc(c: ^Ctx(Asy_Own_State)) -> Res {
	task.sleep(5 * time.Millisecond)
	if !on_answer(c, asy_own_ans, c.app) || !on_finish(c, asy_own_fin, c.app) {
		return err(500, "hook")
	}
	return text(200, "own")
}

@(test)
test_async_handler_own_hooks_run_once :: proc(t: ^testing.T) {
	app := app_init(Asy_Own_State, Asy_Own_State{})
	defer app_destroy(&app)
	get_async(&app, "/own", asy_own_hooks)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/own")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "own")
	testing.expect_value(t, app.state.ans_count, 1)
	testing.expect_value(t, app.state.fin_count, 1)
}

@(private = "file")
asy_stream_handler :: proc(c: ^Ctx(Asy_State)) -> Res {
	task.sleep(5 * time.Millisecond)
	ok := stream_begin(c, 200, "text/plain")
	if ok {
		return text(200, "streamed")
	}
	return text(200, "no-stream")
}

@(test)
test_async_stream_begin_returns_false :: proc(t: ^testing.T) {
	app := app_init(Asy_State, Asy_State{})
	defer app_destroy(&app)
	get_async(&app, "/s", asy_stream_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/s")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "no-stream")
}

@(test)
test_async_timeout_after_async_is_app_error :: proc(t: ^testing.T) {
	app := app_init(Asy_State, Asy_State{})
	defer app_destroy(&app)
	get(&app, "/bad", asy_async_ok, async(asy_async_ok), middleware.Timeout{seconds = 1})
	testing.expect(t, len(app_error(&app)) > 0, "timeout after async accepted")
	_, err := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, .Invalid)
}

@(private = "file")
Asy_Track_Out :: struct {
	id: string,
	q:  string,
}

@(private = "file")
asy_track_handler :: proc(c: ^Ctx(Asy_State)) -> Res {
	task.sleep(5 * time.Millisecond)
	id := param(c, "id") or_return
	return json(c, 200, Asy_Track_Out{id = id, q = "q"})
}

@(test)
test_async_leaks_nothing :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	app := app_init(Asy_State, Asy_State{}, allocator = alloc)
	get_async(&app, "/items/:id", asy_track_handler)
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
