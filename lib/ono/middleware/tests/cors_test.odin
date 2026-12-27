package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"

// Tests of the CORS middleware with middleware.Cors.

@(private)
cors_req :: proc(port: int, method, path, extra: string) -> Test_Response {
	buf: [768]u8
	n := copy(buf[:], method)
	n += copy(buf[n:], " ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	return raw_request(port, string(buf[:n]))
}

@(private)
cors_allow_of :: proc(res: ^Test_Response) -> string {
	value, _ := resp_header(res, "Access-Control-Allow-Origin")
	return value
}

@(test)
test_cors_wildcard_subdomain_origins :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Cors{allow_origins = []string{"https://app.example", "https://*.example.com"}})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	allowed := [?]string{"https://app.example", "https://a.example.com", "https://a.b-c.example.com"}
	for origin in allowed {
		line := [128]u8{}
		n := copy(line[:], "Origin: ")
		n += copy(line[n:], origin)
		n += copy(line[n:], "\r\n")
		res := cors_req(rs.port, "GET", "/x", string(line[:n]))
		testing.expectf(t, cors_allow_of(&res) == origin, "origin %q must be allowed", origin)
		vary, _ := resp_header(&res, "Vary")
		testing.expect_value(t, vary, "Origin")
	}
	denied := [?]string{
		"https://example.com", "https://evil.com", "https://a.example.com.evil.com", "http://a.example.com",
		"https://.example.com", "https://a..example.com", "https://a/b.example.com", "https://app.example.evil",
	}
	for origin in denied {
		line := [128]u8{}
		n := copy(line[:], "Origin: ")
		n += copy(line[n:], origin)
		n += copy(line[n:], "\r\n")
		res := cors_req(rs.port, "GET", "/x", string(line[:n]))
		testing.expectf(t, len(cors_allow_of(&res)) == 0, "origin %q must be denied", origin)
		vary, _ := resp_header(&res, "Vary")
		testing.expect_value(t, vary, "Origin")
	}
	res := cors_req(rs.port, "GET", "/x", "")
	testing.expect_value(t, cors_allow_of(&res), "")
}

@(private)
cors_decide :: proc(r: ^ono.Request, origin: string) -> bool {
	return len(origin) > 8 && origin[len(origin) - 4:] == ".dev" && r.path == "/x"
}

@(test)
test_cors_procedure_decides :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Cors{allow_origin_fn = cors_decide})
	ono.get(&app, "/x", core_ok)
	ono.get(&app, "/y", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "Origin: https://my.dev\r\n")
	testing.expect_value(t, cors_allow_of(&res), "https://my.dev")
	res = cors_req(rs.port, "GET", "/x", "Origin: https://my.com\r\n")
	testing.expect_value(t, cors_allow_of(&res), "")
	res = cors_req(rs.port, "GET", "/y", "Origin: https://my.dev\r\n")
	testing.expect_value(t, cors_allow_of(&res), "")
	vary, _ := resp_header(&res, "Vary")
	testing.expect_value(t, vary, "Origin")
}

@(test)
test_cors_credentials_never_use_star :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Cors{allow_origins = []string{"*"}, allow_credentials = true, expose_headers = "X-Id"})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "Origin: https://c.example\r\n")
	testing.expect_value(t, cors_allow_of(&res), "https://c.example")
	creds, _ := resp_header(&res, "Access-Control-Allow-Credentials")
	testing.expect_value(t, creds, "true")
	expose, _ := resp_header(&res, "Access-Control-Expose-Headers")
	testing.expect_value(t, expose, "X-Id")
	vary, _ := resp_header(&res, "Vary")
	testing.expect_value(t, vary, "Origin")
	res = cors_req(rs.port, "GET", "/x", "")
	_, has_creds := resp_header(&res, "Access-Control-Allow-Credentials")
	testing.expect(t, cors_allow_of(&res) != "*" && !has_creds, "no origin, no credentials header, never `*`")
}

@(test)
test_cors_preflight_and_plain_options :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Cors{
		allow_origins = []string{"https://a.example"},
		allow_methods = "GET, PUT",
		allow_headers = "X-Key",
		max_age = 90,
	})
	ono.get(&app, "/x", core_ok)
	ono.options(&app, "/x", proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
		return ono.text(200, "route options")
	})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	pre := "Origin: https://a.example\r\nAccess-Control-Request-Method: PUT\r\n"
	res := cors_req(rs.port, "OPTIONS", "/x", pre)
	expect_ok(t, &res, 204, "")
	methods, _ := resp_header(&res, "Access-Control-Allow-Methods")
	headers, _ := resp_header(&res, "Access-Control-Allow-Headers")
	age, _ := resp_header(&res, "Access-Control-Max-Age")
	testing.expect_value(t, methods, "GET, PUT")
	testing.expect_value(t, headers, "X-Key")
	testing.expect_value(t, age, "90")
	testing.expect_value(t, cors_allow_of(&res), "https://a.example")
	// A preflight from another origin is answered with 204 and none of the CORS headers.
	res = cors_req(rs.port, "OPTIONS", "/x", "Origin: https://b.example\r\nAccess-Control-Request-Method: PUT\r\n")
	expect_ok(t, &res, 204, "")
	_, has_methods := resp_header(&res, "Access-Control-Allow-Methods")
	testing.expect(t, !has_methods && cors_allow_of(&res) == "", "a denied preflight carries no CORS header")
	// A plain OPTIONS request has no Access-Control-Request-Method: the route answers it.
	res = cors_req(rs.port, "OPTIONS", "/x", "Origin: https://a.example\r\n")
	expect_ok(t, &res, 200, "route options")
	_, has_methods = resp_header(&res, "Access-Control-Allow-Methods")
	testing.expect(t, !has_methods, "a plain OPTIONS answer carries no method list")
	testing.expect_value(t, cors_allow_of(&res), "https://a.example")
	// A plain GET carries neither list.
	res = cors_req(rs.port, "GET", "/x", "Origin: https://a.example\r\n")
	_, has_methods = resp_header(&res, "Access-Control-Allow-Methods")
	_, has_age := resp_header(&res, "Access-Control-Max-Age")
	testing.expect(t, !has_methods && !has_age, "a plain GET carries no preflight header")
}

@(test)
test_cors_defaults_and_max_age :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	g1 := ono.group(&app, "/a", middleware.Cors{})
	g2 := ono.group(&app, "/b", middleware.Cors{max_age = -1})
	ono.options(&g1, "/x", core_ok)
	ono.options(&g2, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	pre := "Origin: https://a.example\r\nAccess-Control-Request-Method: GET\r\n"
	res := cors_req(rs.port, "OPTIONS", "/a/x", pre)
	expect_ok(t, &res, 204, "")
	methods, _ := resp_header(&res, "Access-Control-Allow-Methods")
	headers, _ := resp_header(&res, "Access-Control-Allow-Headers")
	age, _ := resp_header(&res, "Access-Control-Max-Age")
	testing.expect_value(t, methods, middleware.CORS_ALLOW_METHODS)
	testing.expect_value(t, headers, middleware.CORS_ALLOW_HEADERS)
	testing.expect_value(t, age, middleware.CORS_DEFAULT_MAX_AGE)
	testing.expect_value(t, cors_allow_of(&res), "*")
	res = cors_req(rs.port, "OPTIONS", "/b/x", pre)
	_, has_age := resp_header(&res, "Access-Control-Max-Age")
	testing.expect(t, !has_age, "a negative max_age leaves the header out")
}

@(private)
cors_boom :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.Http_Error{status = 500, message = "boom"}
}

@(private)
cors_never_skip_health :: proc(r: ^ono.Request) -> bool {
	return r.path == "/health"
}

@(test)
test_cors_headers_survive_errors_and_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Cors{allow_origins = []string{"https://a.example"}, skip = cors_never_skip_health})
	ono.get(&app, "/boom", cors_boom)
	ono.get(&app, "/health", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/boom", "Origin: https://a.example\r\n")
	expect_ok(t, &res, 500, "boom")
	testing.expect_value(t, cors_allow_of(&res), "https://a.example")
	res = cors_req(rs.port, "GET", "/missing", "Origin: https://a.example\r\n")
	expect_ok(t, &res, 404, "Not Found\n")
	testing.expect_value(t, cors_allow_of(&res), "https://a.example")
	res = cors_req(rs.port, "GET", "/health", "Origin: https://a.example\r\n")
	expect_ok(t, &res, 200, "ok")
	_, has_vary := resp_header(&res, "Vary")
	testing.expect(t, cors_allow_of(&res) == "" && !has_vary, "skip: no CORS at all")
}
