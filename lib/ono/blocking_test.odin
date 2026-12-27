package ono

import "core:strings"
import "core:sync"
import "core:testing"

@(private = "file")
Blk_State :: struct {
	thread_id: int,
	ans_count: int,
	fin_count: int,
	fin_status: u16,
	err_seen:  bool,
}

@(private = "file")
Blk_Echo_Out :: struct {
	id: string,
	q:  string,
	h:  string,
	ck: string,
	b:  string,
}

@(private = "file")
blk_echo :: proc(c: ^Ctx(Blk_State)) -> Res {
	sync.atomic_store(&c.app.thread_id, sync.current_thread_id())
	id := param(c, "id") or_return
	q := query(c, "q")
	h := req_header(c, "X-Test")
	ck := cookie(c, "sid")
	b := string(body(c))
	_ = header(c, "X-Block", "yes")
	_ = set_cookie(c, Cookie{name = "b", value = "1", path = "/"})
	return json(c, 200, Blk_Echo_Out{id, q, h, ck, b})
}

@(private = "file")
blk_json :: proc(c: ^Ctx(Blk_State)) -> Res {
	v := bind_json(c, struct {
		name: string,
	}) or_return
	return text(201, v.name)
}

@(test)
test_blocking_routes_methods_and_values :: proc(t: ^testing.T) {
	app := app_init(Blk_State, Blk_State{})
	defer app_destroy(&app)
	before := sync.current_thread_id()
	get_blocking(&app, "/items/:id", blk_echo)
	post_blocking(&app, "/json", blk_json)
	put_blocking(&app, "/put/:id", blk_echo)
	patch_blocking(&app, "/patch/:id", blk_echo)
	delete_blocking(&app, "/del/:id", blk_echo)
	on_blocking(&app, []string{"PURGE"}, []string{"/any/:id"}, blk_echo)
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
	got: Blk_Echo_Out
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
	v, has := test_header(&a, "X-Block")
	testing.expect(t, has && v == "yes", "blocking header")
	_, has_cookie := test_header(&a, "Set-Cookie")
	testing.expect(t, has_cookie, "blocking cookie")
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
}

@(private = "file")
blk_fail :: proc(c: ^Ctx(Blk_State)) -> Res {
	_ = header(c, "X-From-Handler", "1")
	return err(422, "bad input")
}

@(private = "file")
blk_ans_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	(cast(^Blk_State)data).ans_count += 1
}

@(private = "file")
blk_fin_hook :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Blk_State)data
	st.fin_count += 1
	st.fin_status = status
}

@(private = "file")
blk_error_handler :: proc(c: ^Ctx(Blk_State), e: Http_Error) -> Res {
	c.app.err_seen = true
	return text(e.status, strings.concatenate({"err:", e.message}, c.arena))
}

@(test)
test_blocking_error_and_hooks_run_once :: proc(t: ^testing.T) {
	app := app_init(Blk_State, Blk_State{})
	defer app_destroy(&app)
	on_error(&app, blk_error_handler)
	use(&app, proc(c: ^Ctx(Blk_State)) -> Res {
		_ = on_answer(c, blk_ans_hook, c.app)
		_ = on_finish(c, blk_fin_hook, c.app)
		return next(c)
	})
	get_blocking(&app, "/fail", blk_fail)
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/fail")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 422)
	testing.expect_value(t, string(a.body), "err:bad input")
	v, has := test_header(&a, "X-From-Handler")
	testing.expect(t, has && v == "1", "handler header on error")
	testing.expect(t, app.state.err_seen, "error handler did not run")
	testing.expect_value(t, app.state.ans_count, 1)
	testing.expect_value(t, app.state.fin_count, 1)
	testing.expect_value(t, app.state.fin_status, 422)
}

@(private = "file")
Blk_Inner :: struct {
	name: string,
}

@(private = "file")
blk_inner_handler :: proc(c: ^Ctx(Blk_Inner)) -> Res {
	id := param(c, "id") or_return
	return text(200, strings.concatenate({c.app.name, "|", id, "|", full_path(c)}, c.arena))
}

@(private = "file")
blk_some_next :: proc(c: ^Ctx(Blk_State)) -> Res {
	v := req_header(c, "X-Pass")
	if len(v) == 0 {
		return err(401, "no pass")
	}
	return next(c)
}

@(private = "file")
blk_some_reject :: proc(c: ^Ctx(Blk_State)) -> Res {
	_ = c
	return err(403, "reject")
}

@(private = "file")
blk_after_next :: proc(c: ^Ctx(Blk_State)) -> Res {
	return text(200, strings.concatenate({"after:", req_header(c, "X-Pass")}, c.arena))
}

@(private = "file")
blk_blocking_ok :: proc(c: ^Ctx(Blk_State)) -> Res {
	_ = c
	return text(200, "blocking-alt")
}

@(private = "file")
blk_plain_reject :: proc(c: ^Ctx(Blk_State)) -> Res {
	_ = c
	return err(403, "plain-reject")
}

@(private = "file")
blk_skip_path :: proc(r: ^Request) -> bool {
	return r.path == "/ex"
}

@(test)
test_blocking_mounted_and_in_some_except :: proc(t: ^testing.T) {
	outer := app_init(Blk_State, Blk_State{})
	defer app_destroy(&outer)
	inner := app_init(Blk_Inner, Blk_Inner{name = "in"})
	defer app_destroy(&inner)
	get_blocking(&inner, "/leaf/:id", blk_inner_handler)
	if !testing.expect(t, mount(&outer, "/m", &inner)) {
		return
	}
	get(&outer, "/wrap", blk_after_next, blocking(blk_some_next))
	get(&outer, "/some", blk_blocking_ok, some(&outer, blk_plain_reject, blocking(blk_blocking_ok)))
	get(&outer, "/ex", blk_after_next, except(&outer, blk_skip_path, blocking(blk_some_reject)))
	get(&outer, "/ex2", blk_after_next, except(&outer, blk_skip_path, blocking(blk_some_reject)))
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
	testing.expect_value(t, string(a.body), "blocking-alt")
	a = test_send(client, "GET", "/ex", nil, []Header_Pair{{name = "X-Pass", value = "ok"}})
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "after:ok")
	a = test_send(client, "GET", "/ex2", nil, []Header_Pair{{name = "X-Pass", value = "ok"}})
	testing.expect_value(t, a.status, 403)
}

@(private = "file")
Blk_Own_State :: struct {
	ans_count: int,
	fin_count: int,
}

@(private = "file")
blk_own_ans :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	(cast(^Blk_Own_State)data).ans_count += 1
}

@(private = "file")
blk_own_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = bytes
	(cast(^Blk_Own_State)data).fin_count += 1
}

@(private = "file")
blk_own_hooks :: proc(c: ^Ctx(Blk_Own_State)) -> Res {
	if !on_answer(c, blk_own_ans, c.app) || !on_finish(c, blk_own_fin, c.app) {
		return err(500, "hook")
	}
	return text(200, "own")
}

@(test)
test_blocking_handler_own_hooks_run_once :: proc(t: ^testing.T) {
	app := app_init(Blk_Own_State, Blk_Own_State{})
	defer app_destroy(&app)
	get_blocking(&app, "/own", blk_own_hooks)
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
blk_stream_handler :: proc(c: ^Ctx(Blk_State)) -> Res {
	ok := stream_begin(c, 200, "text/plain")
	if ok {
		return text(200, "streamed")
	}
	return text(200, "no-stream")
}

@(test)
test_blocking_stream_begin_returns_false :: proc(t: ^testing.T) {
	app := app_init(Blk_State, Blk_State{})
	defer app_destroy(&app)
	get_blocking(&app, "/s", blk_stream_handler)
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

@(private = "file")
blk_wire_handler :: proc(c: ^Ctx(Blk_State)) -> Res {
	id := param(c, "id") or_return
	return text(200, strings.concatenate({"b:", id}, c.arena))
}

@(private = "file")
head_wire_instant :: proc(c: ^Ctx(Blk_State)) -> Res {
	_ = c
	return text(200, "instant")
}

@(test)
test_blocking_head_http10_and_pipelined :: proc(t: ^testing.T) {
	app := app_init(Blk_State, Blk_State{})
	defer app_destroy(&app)
	get_blocking(&app, "/b/:id", blk_wire_handler)
	get(&app, "/instant", head_wire_instant)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	for raw in ([3]string{
		"HEAD /b/1 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
		"GET /b/2 HTTP/1.0\r\nHost: x\r\n\r\n",
		"GET /b/3 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
	}) {
		res := raw_request(rs.port, raw)
		testing.expect_value(t, res.status, 200)
		if strings.has_prefix(raw, "HEAD") {
			testing.expect_value(t, res.body_len, 0)
		}
	}
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	defer client_close(&c)
	two := "GET /b/1 HTTP/1.1\r\nHost: x\r\n\r\nGET /instant HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
	testing.expect(t, client_send_str(&c, two))
	body1: [64]u8
	s1, b1, ok1 := wire_read_answer(&c, body1[:])
	testing.expect(t, ok1)
	testing.expect_value(t, s1, 200)
	testing.expect_value(t, b1, "b:1")
	body2: [64]u8
	s2, b2, ok2 := wire_read_answer(&c, body2[:])
	testing.expect(t, ok2)
	testing.expect_value(t, s2, 200)
	testing.expect_value(t, b2, "instant")
}
