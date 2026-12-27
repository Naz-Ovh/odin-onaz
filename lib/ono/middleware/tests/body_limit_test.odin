package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"

@(private)
body_limit_echo :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	return ono.text(200, id)
}

@(test)
test_body_limit_scopes_and_early_rejection :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{}, ono.App_Options{max_body_bytes = 2})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Body_Limit{max_bytes = 3, message = "app limit"})
	ono.post(&app, "/app/:id", body_limit_echo)
	g := ono.group(&app, "/group", middleware.Body_Limit{max_bytes = 4, message = "group limit"})
	ono.post(&g, "/:id", body_limit_echo)
	ono.post(&g, "/large/:id", body_limit_echo, middleware.Body_Limit{max_bytes = 6, message = "route limit"})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := raw_request(rs.port, "POST /app/abc HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nConnection: close\r\n\r\nxyz")
	expect_ok(t, &res, 200, "abc")
	res = raw_request(rs.port, "POST /app/abc HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nExpect: 100-continue\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 413, "app limit")
	res = raw_request(rs.port, "POST /group/abc HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nConnection: close\r\n\r\n1234")
	expect_ok(t, &res, 200, "abc")
	res = raw_request(rs.port, "POST /group/large/abc HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nConnection: close\r\n\r\n123456")
	expect_ok(t, &res, 200, "abc")
	res = raw_request(rs.port, "POST /group/large/abc HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\n1234\r\n3\r\n567\r\n0\r\n\r\n")
	expect_ok(t, &res, 413, "route limit")
}

@(private)
body_limit_skip :: proc(r: ^ono.Request) -> bool {
	return r.path == "/skip"
}

@(test)
test_body_limit_skip_and_zero :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Body_Limit{max_bytes = 1})
	ono.post(&app, "/skip", core_ok, middleware.Body_Limit{max_bytes = 0, skip = body_limit_skip})
	ono.post(&app, "/zero", core_ok, middleware.Body_Limit{max_bytes = 0})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := raw_request(rs.port, "POST /skip HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nConnection: close\r\n\r\na")
	expect_ok(t, &res, 200, "ok")
	res = raw_request(rs.port, "POST /zero HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nConnection: close\r\n\r\na")
	expect_ok(t, &res, 413, "Payload Too Large")
	res = raw_request(rs.port, "POST /zero HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "ok")
}

@(test)
test_body_limit_copies_message_and_rejects_some :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	message := [3]u8{'o', 'l', 'd'}
	ono.post(&app, "/x", core_ok, middleware.Body_Limit{max_bytes = 1, message = string(message[:])})
	message[0] = 'n'
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := raw_request(rs.port, "POST /x HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\nConnection: close\r\n\r\nab")
	expect_ok(t, &res, 413, "old")
	other := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&other)
	_ = ono.some(&other, middleware.Body_Limit{max_bytes = 1})
	testing.expect(t, len(ono.app_error(&other)) > 0, "some cannot determine a body limit before its alternatives run")
}

@(private)
Body_Mount_State :: struct {}

@(private)
body_mount_ok :: proc(c: ^ono.Ctx(Body_Mount_State)) -> ono.Res {
	_ = c
	return ono.text(200, "inner")
}

@(test)
test_body_limit_mounted_outer_inner_and_both :: proc(t: ^testing.T) {
	// Outer limit applies to a mounted route.
	outer := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&outer)
	inner := ono.app_init(Body_Mount_State, Body_Mount_State{})
	defer ono.app_destroy(&inner)
	ono.use(&outer, middleware.Body_Limit{max_bytes = 3, message = "outer limit"})
	ono.post(&inner, "/x", body_mount_ok)
	testing.expect(t, ono.mount(&outer, "/blog", &inner), "outer mount")
	rs, ok := core_start(t, &outer)
	if !ok {
		return
	}
	res := raw_request(rs.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nConnection: close\r\n\r\n1234")
	expect_ok(t, &res, 413, "outer limit")
	res = raw_request(rs.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nConnection: close\r\n\r\n123")
	expect_ok(t, &res, 200, "inner")
	ono.stop(&rs)

	// Inner limit works and may be larger than App_Options.max_body_bytes.
	outer2 := ono.app_init(Test_State, Test_State{}, ono.App_Options{max_body_bytes = 2})
	defer ono.app_destroy(&outer2)
	inner2 := ono.app_init(Body_Mount_State, Body_Mount_State{})
	defer ono.app_destroy(&inner2)
	ono.use(&inner2, middleware.Body_Limit{max_bytes = 5, message = "inner limit"})
	ono.post(&inner2, "/x", body_mount_ok)
	ono.post(&inner2, "/skip", body_mount_ok, middleware.Body_Limit{max_bytes = 0, skip = body_limit_skip})
	testing.expect(t, ono.mount(&outer2, "/blog", &inner2), "inner mount")
	rs2, ok2 := core_start(t, &outer2)
	if !ok2 {
		return
	}
	res = raw_request(rs2.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nConnection: close\r\n\r\n1234")
	expect_ok(t, &res, 200, "inner")
	res = raw_request(rs2.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nConnection: close\r\n\r\n123456")
	expect_ok(t, &res, 413, "inner limit")
	res = raw_request(rs2.port, "POST /blog/skip HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nConnection: close\r\n\r\n1234")
	expect_ok(t, &res, 200, "inner")
	res = raw_request(rs2.port, "POST /blog/missing HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nConnection: close\r\n\r\n123456")
	expect_ok(t, &res, 413, "inner limit")
	ono.stop(&rs2)

	// With a limit on both sides the inner one wins.
	outer3 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&outer3)
	inner3 := ono.app_init(Body_Mount_State, Body_Mount_State{})
	defer ono.app_destroy(&inner3)
	ono.use(&outer3, middleware.Body_Limit{max_bytes = 3, message = "outer limit"})
	ono.use(&inner3, middleware.Body_Limit{max_bytes = 5, message = "inner limit"})
	ono.post(&inner3, "/x", body_mount_ok)
	testing.expect(t, ono.mount(&outer3, "/blog", &inner3), "both mount")
	rs3, ok3 := core_start(t, &outer3)
	if !ok3 {
		return
	}
	res = raw_request(rs3.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nConnection: close\r\n\r\n1234")
	expect_ok(t, &res, 200, "inner")
	res = raw_request(rs3.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nConnection: close\r\n\r\n123456")
	expect_ok(t, &res, 413, "inner limit")
	ono.stop(&rs3)
}
