package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:mem"
import "core:strconv"
import "core:testing"
import "core:time"

// Tests of the idempotency middleware.

@(private)
idem_req :: proc(port: int, method, path, body, extra: string) -> Test_Response {
	buf: [1024]u8
	n := copy(buf[:], method)
	n += copy(buf[n:], " ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	if len(body) > 0 {
		n += copy(buf[n:], "Content-Length: ")
		length_text := strconv.write_int(buf[n:], i64(len(body)), 10)
		n += len(length_text)
		n += copy(buf[n:], "\r\n")
	}
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	n += copy(buf[n:], body)
	return raw_request(port, string(buf[:n]))
}

@(private)
idem_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	c.app.hits += 1
	switch c.path {
	case "/fail500":
		if c.app.hits == 1 {
			return ono.Http_Error{status = 500, message = "boom"}
		}
		return ono.text(200, "recovered")
	case "/cached":
		_ = ono.header(c, "X-Custom", "value")
		return ono.text(200, "answer")
	case "/large":
		data := make([]u8, 2000, c.arena)
		for i in 0 ..< len(data) {
			data[i] = 'L'
		}
		return ono.bytes(200, "text/plain; charset=utf-8", data)
	case "/first":
		return ono.text(200, "first")
	case "/second":
		return ono.text(200, "second")
	}
	return ono.text(200, "ok")
}

@(test)
test_idempotency_replay_headers_and_422 :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{methods = []string{"POST", "PUT"}})
	ono.post(&app, "/cached", idem_handler)
	ono.post(&app, "/first", idem_handler)
	ono.post(&app, "/second", idem_handler)
	ono.put(&app, "/first", idem_handler)
	ono.get(&app, "/cached", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, res.status, 200)
	_, has_replayed := resp_header(&res, "Idempotency-Replayed")
	testing.expect(t, !has_replayed, "first answer is not marked replayed")
	testing.expect_value(t, app.state.hits, 1)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "answer")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	custom, _ := resp_header(&res, "X-Custom")
	testing.expect_value(t, custom, "value")
	testing.expect_value(t, app.state.hits, 1)
	// Same key with another body, path or method is refused with 422.
	res = idem_req(rs.port, "POST", "/cached", "other", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs.port, "POST", "/second", "body", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs.port, "PUT", "/cached", "body", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, res.status, 422)
	testing.expect_value(t, app.state.hits, 1)
	// A GET is not watched by this config.
	res = idem_req(rs.port, "GET", "/cached", "", "Idempotency-Key: k2\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, app.state.hits, 2)
	res = idem_req(rs.port, "GET", "/cached", "", "Idempotency-Key: k2\r\n")
	testing.expect_value(t, app.state.hits, 3)
	// A new key runs again.
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: k3\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, app.state.hits, 4)
}

@(test)
test_idempotency_5xx_not_kept_required_header_and_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{})
	ono.post(&app, "/fail500", idem_handler)
	ono.post(&app, "/cached", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/fail500", "", "Idempotency-Key: f1\r\n")
	testing.expect_value(t, res.status, 500)
	testing.expect_value(t, app.state.hits, 1)
	res = idem_req(rs.port, "POST", "/fail500", "", "Idempotency-Key: f1\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "recovered")
	testing.expect_value(t, app.state.hits, 2)
	res = idem_req(rs.port, "POST", "/fail500", "", "Idempotency-Key: f1\r\n")
	testing.expect_value(t, res.status, 200)
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 2)
	// Missing key passes through when not required.
	res = idem_req(rs.port, "POST", "/cached", "", "")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, app.state.hits, 3)
	// skip passes a keyed request through.
	skip_path :: proc(r: ^ono.Request) -> bool {
		return r.path == "/skip/x"
	}
	app_skip := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_skip)
	ono.use(&app_skip, middleware.Idempotency{skip = skip_path})
	ono.post(&app_skip, "/skip/x", idem_handler)
	ono.post(&app_skip, "/kept", idem_handler)
	rs_skip, ok_skip := core_start(t, &app_skip)
	if !ok_skip {
		return
	}
	defer ono.stop(&rs_skip)
	_ = idem_req(rs_skip.port, "POST", "/skip/x", "", "Idempotency-Key: s1\r\n")
	_ = idem_req(rs_skip.port, "POST", "/skip/x", "", "Idempotency-Key: s1\r\n")
	testing.expect_value(t, app_skip.state.hits, 2)
	_ = idem_req(rs_skip.port, "POST", "/kept", "", "Idempotency-Key: s1\r\n")
	_ = idem_req(rs_skip.port, "POST", "/kept", "", "Idempotency-Key: s1\r\n")
	testing.expect_value(t, app_skip.state.hits, 3)

	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Idempotency{header = "X-Idem", required = true, methods = []string{"PUT"}})
	ono.post(&app2, "/x", idem_handler)
	ono.put(&app2, "/x", idem_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = idem_req(rs2.port, "PUT", "/x", "", "")
	testing.expect_value(t, res.status, 400)
	res = idem_req(rs2.port, "POST", "/x", "", "")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, app2.state.hits, 1)
	res = idem_req(rs2.port, "PUT", "/x", "", "X-Idem: a\r\n")
	testing.expect_value(t, res.status, 200)
	res = idem_req(rs2.port, "PUT", "/x", "", "X-Idem: a\r\n")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app2.state.hits, 2)
}

@(test)
test_idempotency_scope_lifetime_and_loops :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	scope_user :: proc(r: ^ono.Request) -> string {
		return ono.req_header(r, "X-User")
	}
	ono.use(&app, middleware.Idempotency{scope = scope_user, lifetime_seconds = 1})
	ono.post(&app, "/cached", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: k\r\nX-User: a\r\n")
	testing.expect_value(t, app.state.hits, 1)
	res = idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: k\r\nX-User: b\r\n")
	testing.expect_value(t, app.state.hits, 2)
	res = idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: k\r\nX-User: a\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 2)
	time.sleep(1100 * time.Millisecond)
	res = idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: k\r\nX-User: a\r\n")
	_, has := resp_header(&res, "Idempotency-Replayed")
	testing.expect(t, !has, "expired key runs again")
	testing.expect_value(t, app.state.hits, 3)

	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Idempotency{})
	ono.post(&app2, "/cached", idem_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = idem_req(rs2.port, "POST", "/cached", "", "Idempotency-Key: loops\r\n")
	testing.expect_value(t, app2.state.hits, 1)
	for _ in 0 ..< 8 {
		res = idem_req(rs2.port, "POST", "/cached", "", "Idempotency-Key: loops\r\n")
		replayed, _ = resp_header(&res, "Idempotency-Replayed")
		testing.expect_value(t, replayed, "true")
	}
	testing.expect_value(t, app2.state.hits, 1)
}

@(test)
test_idempotency_memory_limit_and_group_route_level :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{max_bytes = 5500})
	ono.post(&app, "/large", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/large", "", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, app.state.hits, 1)
	res = idem_req(rs.port, "POST", "/large", "", "Idempotency-Key: k2\r\n")
	testing.expect_value(t, app.state.hits, 2)
	res = idem_req(rs.port, "POST", "/large", "", "Idempotency-Key: k3\r\n")
	testing.expect_value(t, app.state.hits, 3)
	// The oldest entry was evicted to stay within max_bytes.
	res = idem_req(rs.port, "POST", "/large", "", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, app.state.hits, 4)
	res = idem_req(rs.port, "POST", "/large", "", "Idempotency-Key: k3\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 4)

	// A answer that cannot fit in max_bytes is not kept.
	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Idempotency{max_bytes = 1024})
	ono.post(&app2, "/large", idem_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = idem_req(rs2.port, "POST", "/large", "", "Idempotency-Key: k1\r\n")
	testing.expect_value(t, res.status, 200)
	res = idem_req(rs2.port, "POST", "/large", "", "Idempotency-Key: k1\r\n")
	_, has := resp_header(&res, "Idempotency-Replayed")
	testing.expect(t, !has, "answer that does not fit runs again")
	testing.expect_value(t, app2.state.hits, 2)

	// Group and route level.
	app3 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app3)
	g := ono.group(&app3, "/g", middleware.Idempotency{})
	ono.post(&g, "/x", idem_handler)
	ono.post(&app3, "/r", idem_handler, middleware.Idempotency{})
	ono.post(&app3, "/n", idem_handler)
	rs3, ok3 := core_start(t, &app3)
	if !ok3 {
		return
	}
	defer ono.stop(&rs3)
	_ = idem_req(rs3.port, "POST", "/g/x", "", "Idempotency-Key: g\r\n")
	_ = idem_req(rs3.port, "POST", "/g/x", "", "Idempotency-Key: g\r\n")
	testing.expect_value(t, app3.state.hits, 1)
	_ = idem_req(rs3.port, "POST", "/r", "", "Idempotency-Key: r\r\n")
	_ = idem_req(rs3.port, "POST", "/r", "", "Idempotency-Key: r\r\n")
	testing.expect_value(t, app3.state.hits, 2)
	_ = idem_req(rs3.port, "POST", "/n", "", "Idempotency-Key: n\r\n")
	_ = idem_req(rs3.port, "POST", "/n", "", "Idempotency-Key: n\r\n")
	testing.expect_value(t, app3.state.hits, 4)
}

@(test)
test_idempotency_wrong_settings_and_leaks :: proc(t: ^testing.T) {
	bad := [?]ono.Middleware(Test_State){
		middleware.Idempotency{header = "Bad Name"},
		middleware.Idempotency{header = "Bad\r\nHeader"},
		middleware.Idempotency{lifetime_seconds = -1},
		middleware.Idempotency{max_bytes = -1},
		middleware.Idempotency{methods = []string{""}},
		middleware.Idempotency{methods = []string{"BAD METHOD"}},
	}
	for mw, i in bad {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .Invalid && has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
	good := [?]ono.Middleware(Test_State){
		middleware.Idempotency{},
		middleware.Idempotency{header = "X-Idem", required = true},
		middleware.Idempotency{lifetime_seconds = 5, max_bytes = 1024},
		middleware.Idempotency{methods = []string{"POST", "PUT", "DELETE"}},
	}
	for mw, i in good {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .None && !has_text, "case %d: error %v, has text %v", i, err, has_text)
	}

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	app := ono.app_init(Test_State, Test_State{}, allocator = alloc)
	ono.use(&app, middleware.Idempotency{})
	ono.post(&app, "/cached", idem_handler)
	ono.post(&app, "/fail500", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		ono.app_destroy(&app)
		return
	}
	_ = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: a\r\n")
	_ = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: a\r\n")
	_ = idem_req(rs.port, "POST", "/fail500", "", "Idempotency-Key: b\r\n")
	ono.stop(&rs)
	ono.app_destroy(&app)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}
