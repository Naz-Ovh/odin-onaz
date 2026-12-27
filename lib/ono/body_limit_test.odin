package ono

import "onaz:ono/middleware"
import "core:testing"

@(private)
body_limit_echo :: proc(c: ^Ctx(Test_State)) -> Res {
	id := param(c, "id") or_return
	return text(200, id)
}

@(test)
test_body_limit_scopes_and_early_rejection :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{}, App_Options{max_body_bytes = 2})
	defer app_destroy(&app)
	use(&app, middleware.Body_Limit{max_bytes = 3, message = "app limit"})
	post(&app, "/app/:id", body_limit_echo)
	g := group(&app, "/group", middleware.Body_Limit{max_bytes = 4, message = "group limit"})
	post(&g, "/:id", body_limit_echo)
	post(&g, "/large/:id", body_limit_echo, middleware.Body_Limit{max_bytes = 6, message = "route limit"})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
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
body_limit_skip :: proc(r: ^Request) -> bool {
	return r.path == "/skip"
}

@(test)
test_body_limit_skip_and_zero :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Body_Limit{max_bytes = 1})
	post(&app, "/skip", core_ok, middleware.Body_Limit{max_bytes = 0, skip = body_limit_skip})
	post(&app, "/zero", core_ok, middleware.Body_Limit{max_bytes = 0})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := raw_request(rs.port, "POST /skip HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nConnection: close\r\n\r\na")
	expect_ok(t, &res, 200, "ok")
	res = raw_request(rs.port, "POST /zero HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nConnection: close\r\n\r\na")
	expect_ok(t, &res, 413, "Payload Too Large")
	res = raw_request(rs.port, "POST /zero HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "ok")
}

@(test)
test_body_limit_copies_message_and_rejects_some :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	message := [3]u8{'o', 'l', 'd'}
	post(&app, "/x", core_ok, middleware.Body_Limit{max_bytes = 1, message = string(message[:])})
	message[0] = 'n'
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := raw_request(rs.port, "POST /x HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\nConnection: close\r\n\r\nab")
	expect_ok(t, &res, 413, "old")
	other := app_init(Test_State, Test_State{})
	defer app_destroy(&other)
	_ = some(&other, middleware.Body_Limit{max_bytes = 1})
	testing.expect(t, len(app_error(&other)) > 0, "some cannot determine a body limit before its alternatives run")
}

@(private)
Body_Mount_State :: struct {}

@(private)
body_mount_ok :: proc(c: ^Ctx(Body_Mount_State)) -> Res {
	_ = c
	return text(200, "inner")
}

@(test)
test_body_limit_mounted_outer_inner_and_both :: proc(t: ^testing.T) {
	// Outer limit applies to a mounted route.
	outer := app_init(Test_State, Test_State{})
	defer app_destroy(&outer)
	inner := app_init(Body_Mount_State, Body_Mount_State{})
	defer app_destroy(&inner)
	use(&outer, middleware.Body_Limit{max_bytes = 3, message = "outer limit"})
	post(&inner, "/x", body_mount_ok)
	testing.expect(t, mount(&outer, "/blog", &inner), "outer mount")
	rs, ok := core_start(t, &outer)
	if !ok {
		return
	}
	res := raw_request(rs.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nConnection: close\r\n\r\n1234")
	expect_ok(t, &res, 413, "outer limit")
	res = raw_request(rs.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nConnection: close\r\n\r\n123")
	expect_ok(t, &res, 200, "inner")
	stop(&rs)

	// Inner limit works and may be larger than App_Options.max_body_bytes.
	outer2 := app_init(Test_State, Test_State{}, App_Options{max_body_bytes = 2})
	defer app_destroy(&outer2)
	inner2 := app_init(Body_Mount_State, Body_Mount_State{})
	defer app_destroy(&inner2)
	use(&inner2, middleware.Body_Limit{max_bytes = 5, message = "inner limit"})
	post(&inner2, "/x", body_mount_ok)
	post(&inner2, "/skip", body_mount_ok, middleware.Body_Limit{max_bytes = 0, skip = body_limit_skip})
	testing.expect(t, mount(&outer2, "/blog", &inner2), "inner mount")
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
	stop(&rs2)

	// With a limit on both sides the inner one wins.
	outer3 := app_init(Test_State, Test_State{})
	defer app_destroy(&outer3)
	inner3 := app_init(Body_Mount_State, Body_Mount_State{})
	defer app_destroy(&inner3)
	use(&outer3, middleware.Body_Limit{max_bytes = 3, message = "outer limit"})
	use(&inner3, middleware.Body_Limit{max_bytes = 5, message = "inner limit"})
	post(&inner3, "/x", body_mount_ok)
	testing.expect(t, mount(&outer3, "/blog", &inner3), "both mount")
	rs3, ok3 := core_start(t, &outer3)
	if !ok3 {
		return
	}
	res = raw_request(rs3.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nConnection: close\r\n\r\n1234")
	expect_ok(t, &res, 200, "inner")
	res = raw_request(rs3.port, "POST /blog/x HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nConnection: close\r\n\r\n123456")
	expect_ok(t, &res, 413, "inner limit")
	stop(&rs3)
}
