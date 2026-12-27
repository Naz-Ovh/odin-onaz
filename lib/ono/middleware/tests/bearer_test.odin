package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"

@(test)
test_bearer_credentials :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Bearer{tokens = []string{"secret"}})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "Authorization: Bearer secret\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "")
	testing.expect_value(t, res.status, 401)
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer")
	res = cors_req(rs.port, "GET", "/x", "Authorization: Bearer wrong\r\n")
	testing.expect_value(t, res.status, 401)
	challenge, _ = resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer error=\"invalid_token\"")
	res = cors_req(rs.port, "GET", "/x", "Authorization: Bearer\r\n")
	testing.expect_value(t, res.status, 400)
	res = cors_req(rs.port, "GET", "/x", "Authorization: Bearer secret\r\nAuthorization: Bearer secret\r\n")
	testing.expect_value(t, res.status, 400)
}

@(test)
test_bearer_api_key_and_bad_config :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, middleware.Bearer{tokens = []string{"key"}, from = {header = "X-Api-Key"}})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "X-Api-Key: key\r\n")
	expect_ok(t, &res, 200, "ok")
	bad := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&bad)
	ono.use(&bad, middleware.Bearer{from = {header = "X-Key", query = "token"}})
	ono.get(&bad, "/x", core_ok)
	ono.app_compile(&bad)
	testing.expect(t, len(ono.app_error(&bad)) > 0, "multiple sources must fail preparation")
}

@(test)
test_bearer_needs_tokens_or_check :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Bearer{realm = "members"})
	ono.get(&app, "/x", core_ok)
	ono.app_compile(&app)
	testing.expect(t, len(ono.app_error(&app)) > 0, "Bearer without tokens or check must fail preparation")
}

@(private)
bearer_test_check :: proc(r: ^ono.Request, token: string) -> bool {
	return r.path == "/x" && token == "valid"
}

@(test)
test_bearer_other_sources_and_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	g := ono.group(&app, "/query", middleware.Bearer{tokens = []string{"valid"}, from = {query = "token"}, skip = cors_never_skip_health})
	ono.get(&g, "/x", core_ok)
	ono.get(&app, "/x", core_ok, middleware.Bearer{from = {cookie = "auth"}, check = bearer_test_check})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/query/x?token=valid", "")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "Cookie: auth=valid\r\n")
	expect_ok(t, &res, 200, "ok")
}

@(test)
test_bearer_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Bearer{tokens = []string{"valid"}, skip = cors_never_skip_health})
	ono.get(&app, "/health", core_ok)
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/health", "")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "")
	testing.expect_value(t, res.status, 401)
}

@(test)
test_bearer_short_and_long_token_lengths :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	long := "123456789012345678901234567890123"
	ono.get(&app, "/short", core_ok, middleware.Bearer{tokens = []string{"x", "longer"}})
	ono.get(&app, "/long", core_ok, middleware.Bearer{tokens = []string{long}})
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/short", "Authorization: Bearer x\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/short", "Authorization: Bearer xx\r\n")
	testing.expect_value(t, res.status, 401)
	res = cors_req(rs.port, "GET", "/long", "Authorization: Bearer 123456789012345678901234567890123\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/long", "Authorization: Bearer 12345678901234567890123456789012\r\n")
	testing.expect_value(t, res.status, 401)
}

@(test)
test_bearer_query_decodes_and_rejects_bad_escapes :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, middleware.Bearer{tokens = []string{"a+b"}, from = {query = "token"}})
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x?token=a%2Bb", "")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x?token=a%ZZ", "")
	testing.expect_value(t, res.status, 400)
	res = cors_req(rs.port, "GET", "/x?token=a+b", "")
	testing.expect_value(t, res.status, 400)
}

@(test)
test_bearer_error_and_stream_answers :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Bearer{tokens = []string{"valid"}, realm = "members"})
	ono.get(&app, "/error", cors_boom)
	ono.get(&app, "/stream", stream_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/error", "Authorization: Bearer valid\r\n")
	expect_ok(t, &res, 500, "boom")
	res = cors_req(rs.port, "GET", "/stream", "Authorization: Bearer valid\r\n")
	expect_ok(t, &res, 200, "hello stream")
	res = cors_req(rs.port, "GET", "/error", "Authorization: Bearer wrong\r\n")
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer realm=\"members\", error=\"invalid_token\"")
}

@(test)
test_bearer_custom_scheme_and_invalid_realm :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	cfg := middleware.Bearer{tokens = []string{"valid"}, from = {header = "X-Auth", scheme = "Token"}}
	ono.get(&app, "/x", core_ok, cfg)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "X-Auth: Token valid\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "X-Auth: Bearer valid\r\n")
	testing.expect_value(t, res.status, 400)
	bad := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&bad)
	ono.use(&bad, middleware.Bearer{realm = "bad\rrealm"})
	ono.get(&bad, "/x", core_ok)
	ono.app_compile(&bad)
	testing.expect(t, ono.app_error(&bad) != "", "invalid challenge realm is rejected")
}

@(private)
bearer_setup_stack :: #force_no_inline proc(a: ^ono.App(Test_State)) {
	header_buf: [9]u8
	copy(header_buf[:], "X-Api-Key")
	realm_buf: [7]u8
	copy(realm_buf[:], "members")
	tokens := [1]string{"secret"}
	ono.use(a, middleware.Bearer{
		tokens = tokens[:],
		realm = string(realm_buf[:]),
		from = {header = string(header_buf[:])},
	})
}

@(test)
test_bearer_settings_on_a_setup_stack :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	bearer_setup_stack(&app)
	testing.expect(t, core_overwrite_stack() > 0)
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "X-Api-Key: secret\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "X-Api-Key: wrong\r\n")
	testing.expect_value(t, res.status, 401)
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer realm=\"members\", error=\"invalid_token\"")
}
