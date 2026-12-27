package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"
import "core:encoding/base64"
import "core:strings"

@(private)
basic_test_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.text(200, middleware.basic_user(c))
}

@(test)
test_basic_credentials :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Basic{users = []middleware.Basic_User{{"alice", "pass"}}, realm = "members"})
	ono.get(&app, "/x", basic_test_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "Authorization: Basic YWxpY2U6cGFzcw==\r\n")
	expect_ok(t, &res, 200, "alice")
	cases := [?]string{"", "Authorization: Basic YWxpY2U6d3Jvbmc=\r\n", "Authorization: Basic !!!!\r\n", "Authorization: Basic YWxpY2U=\r\n", "Authorization: Basic YWxpY2U6cGEKc3M=\r\n"}
	for auth in cases {
		res = cors_req(rs.port, "GET", "/x", auth)
		testing.expect_value(t, res.status, 401)
		challenge, _ := resp_header(&res, "WWW-Authenticate")
		testing.expect_value(t, challenge, "Basic realm=\"members\", charset=\"UTF-8\"")
	}
}

@(test)
test_basic_invalid_realm :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Basic{realm = "bad\"realm"})
	ono.get(&app, "/x", core_ok)
	ono.app_compile(&app)
	testing.expect(t, len(ono.app_error(&app)) > 0, "invalid realm must fail preparation")
}

@(test)
test_basic_needs_users_or_check :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Basic{realm = "Members"})
	ono.get(&app, "/x", core_ok)
	ono.app_compile(&app)
	testing.expect(t, len(ono.app_error(&app)) > 0, "Basic without users or check must fail preparation")
}

@(private)
basic_test_check :: proc(r: ^ono.Request, name, password: string) -> bool {
	return r.path == "/check" && name == "alice" && password == "pass"
}

@(test)
test_basic_group_check_and_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	g := ono.group(&app, "", middleware.Basic{check = basic_test_check, skip = cors_never_skip_health})
	ono.get(&g, "/check", basic_test_handler)
	ono.get(&g, "/health", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/check", "Authorization: Basic YWxpY2U6cGFzcw==\r\n")
	expect_ok(t, &res, 200, "alice")
	res = cors_req(rs.port, "GET", "/health", "")
	expect_ok(t, &res, 200, "ok")
}

@(test)
test_basic_short_and_long_credential_lengths :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	long := "123456789012345678901234567890123"
	ono.get(&app, "/short", basic_test_handler, middleware.Basic{users = []middleware.Basic_User{{"a", "x"}, {"alice", "password"}}})
	ono.get(&app, "/long", basic_test_handler, middleware.Basic{users = []middleware.Basic_User{{"alice", long}}})
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/short", "Authorization: Basic YTp4\r\n")
	expect_ok(t, &res, 200, "a")
	res = cors_req(rs.port, "GET", "/short", "Authorization: Basic YTp4eA==\r\n")
	testing.expect_value(t, res.status, 401)
	credentials, err := strings.concatenate({"alice:", long})
	if !testing.expect(t, err == nil, "build credentials") { return }
	defer delete(credentials)
	encoded, enc_err := base64.encode(transmute([]u8)credentials)
	if !testing.expect(t, enc_err == nil, "encode credentials") { return }
	defer delete(encoded)
	line, line_err := strings.concatenate({"Authorization: Basic ", encoded, "\r\n"})
	if !testing.expect(t, line_err == nil, "build header") { return }
	defer delete(line)
	res = cors_req(rs.port, "GET", "/long", line)
	expect_ok(t, &res, 200, "alice")
}

@(test)
test_basic_error_and_stream_answers :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Basic{users = []middleware.Basic_User{{"alice", "pass"}}})
	ono.get(&app, "/error", cors_boom)
	ono.get(&app, "/stream", stream_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	auth := "Authorization: Basic YWxpY2U6cGFzcw==\r\n"
	res := cors_req(rs.port, "GET", "/error", auth)
	expect_ok(t, &res, 500, "boom")
	res = cors_req(rs.port, "GET", "/stream", auth)
	expect_ok(t, &res, 200, "hello stream")
}

@(private)
basic_setup_stack :: #force_no_inline proc(a: ^ono.App(Test_State)) {
	realm_buf: [7]u8
	copy(realm_buf[:], "members")
	ono.use(a, middleware.Basic{
		users = []middleware.Basic_User{{name = "alice", password = "pass"}},
		realm = string(realm_buf[:]),
	})
}

@(test)
test_basic_settings_on_a_setup_stack :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	basic_setup_stack(&app)
	testing.expect(t, core_overwrite_stack() > 0)
	ono.get(&app, "/x", basic_test_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "Authorization: Basic YWxpY2U6cGFzcw==\r\n")
	expect_ok(t, &res, 200, "alice")
	res = cors_req(rs.port, "GET", "/x", "")
	testing.expect_value(t, res.status, 401)
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Basic realm=\"members\", charset=\"UTF-8\"")
}

@(test)
test_basic_in_mounted_app_with_outer_login :: proc(t: ^testing.T) {
	inner := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&inner)
	ono.use(&inner, middleware.Basic{users = []middleware.Basic_User{{"alice", "pass"}}})
	ono.get(&inner, "/x", basic_test_handler)
	outer := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&outer)
	ono.use(&outer, middleware.Basic{users = []middleware.Basic_User{{"alice", "pass"}}})
	if !testing.expect(t, ono.mount(&outer, "/sub", &inner), "mount") {
		return
	}
	rs, ok := core_start(t, &outer)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/sub/x", "Authorization: Basic YWxpY2U6cGFzcw==\r\n")
	expect_ok(t, &res, 200, "alice")
}
