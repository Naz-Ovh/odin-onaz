package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:strings"
import "core:testing"
import loop "onaz:net/loop"

@(private)
rid_echo :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.text(200, middleware.request_id(c))
}

@(private)
rid_skip_path :: proc(r: ^ono.Request) -> bool {
	return r.path == "/skip"
}

@(private)
rid_custom_header_gen :: proc(r: ^ono.Request, buf: []u8) -> string {
	_ = r
	tag := "custom-id"
	copy(buf[:len(tag)], tag)
	return string(buf[:len(tag)])
}

@(private)
rid_hex32 :: proc(s: string) -> bool {
	if len(s) != 32 {
		return false
	}
	for ch in transmute([]u8)s {
		switch ch {
		case '0' ..= '9', 'a' ..= 'f':
		case:
			return false
		}
	}
	return true
}

@(test)
test_request_id_default_is_unique_32_hex :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Request_Id{})
	ono.get(&app, "/id", rid_echo)
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	seen := make(map[string]bool)
	defer {
		for key in seen {
			delete(key)
		}
		delete(seen)
	}
	for i in 0 ..< 64 {
		res := core_get(rs.port, "/id")
		testing.expect_value(t, res.status, 200)
		id := string(res.body[:res.body_len])
		testing.expectf(t, rid_hex32(id), "request %d id %q is not 32 lower-case hex", i, id)
		header, has := resp_header(&res, "X-Request-Id")
		testing.expect(t, has && header == id, "response header matches request_id")
		testing.expect(t, !(id in seen), "duplicate request id")
		key, _ := strings.clone(id)
		seen[key] = true
	}
	testing.expect_value(t, middleware.request_id(nil), "")
}

@(test)
test_request_id_incoming_and_custom :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Request_Id{trust_incoming = true})
	ono.get(&app, "/id", rid_echo)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/id", "X-Request-Id: abc.DEF-123_09\r\n")
	expect_ok(t, &res, 200, "abc.DEF-123_09")
	header, has := resp_header(&res, "X-Request-Id")
	testing.expect(t, has && header == "abc.DEF-123_09", "trusted incoming header")
	long := strings.repeat("a", 129)
	defer delete(long)
	bad_header := strings.concatenate({"X-Request-Id: ", long, "\r\n"})
	defer delete(bad_header)
	res = core_get(rs.port, "/id", bad_header)
	testing.expect_value(t, res.status, 200)
	testing.expect(t, rid_hex32(string(res.body[:res.body_len])), "too long incoming is replaced")
	res = core_get(rs.port, "/id", "X-Request-Id: bad/id\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect(t, rid_hex32(string(res.body[:res.body_len])), "bad character incoming is replaced")
	res = core_get(rs.port, "/id", "X-Request-Id: \r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect(t, rid_hex32(string(res.body[:res.body_len])), "empty incoming is replaced")

	custom := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&custom)
	ono.use(&custom, middleware.Request_Id{header = "X-Trace-Id", generate = rid_custom_header_gen, skip = rid_skip_path})
	ono.get(&custom, "/id", rid_echo)
	ono.get(&custom, "/skip", rid_echo)
	rs2, err2 := ono.start(&custom, "127.0.0.1", 0, 1)
	testing.expect_value(t, err2, loop.Error.None)
	if err2 != .None {
		return
	}
	defer ono.stop(&rs2)
	res = core_get(rs2.port, "/id")
	expect_ok(t, &res, 200, "custom-id")
	header, has = resp_header(&res, "X-Trace-Id")
	testing.expect(t, has && header == "custom-id", "custom header name")
	_, has_default := resp_header(&res, "X-Request-Id")
	testing.expect(t, !has_default, "default header is not set with a custom name")
	res = core_get(rs2.port, "/skip")
	expect_ok(t, &res, 200, "")
	_, has_trace := resp_header(&res, "X-Trace-Id")
	testing.expect(t, !has_trace, "skip leaves the request without an id")
}

@(test)
test_request_id_header_check_and_levels :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Request_Id{header = "Bad Header"})
	ono.get(&app, "/id", rid_echo)
	_, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, loop.Error.Invalid)
	testing.expect(t, contains_sub(ono.app_error(&app), "header"), "bad header is noted")

	g := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&g)
	api := ono.group(&g, "/api", middleware.Request_Id{})
	ono.get(&api, "/id", rid_echo, middleware.Request_Id{header = "X-Route-Id"})
	ono.get(&api, "/plain", rid_echo)
	ono.get(&g, "/id", rid_echo)
	rs, gerr := ono.start(&g, "127.0.0.1", 0, 1)
	testing.expect_value(t, gerr, loop.Error.None)
	if gerr != .None {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/api/id")
	testing.expect_value(t, res.status, 200)
	_, has_group := resp_header(&res, "X-Request-Id")
	_, has_route := resp_header(&res, "X-Route-Id")
	testing.expect(t, has_group && has_route, "group and route level request ids")
	res = core_get(rs.port, "/id")
	testing.expect_value(t, res.status, 200)
	_, has_global := resp_header(&res, "X-Request-Id")
	testing.expect(t, !has_global, "no request id outside the group")
}
