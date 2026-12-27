package ono

import "onaz:ono/middleware"
import "core:strings"
import "core:sync"
import "core:testing"
import loop "onaz:net/loop"

@(private)
Url_Capture :: struct {
	lock: sync.Mutex,
	data: [dynamic]u8,
}

@(private)
url_capture: Url_Capture

@(private)
url_capture_write :: proc(lines: []u8) {
	sync.mutex_guard(&url_capture.lock)
	_, _ = append(&url_capture.data, ..lines)
}

@(private)
url_capture_reset :: proc() {
	sync.mutex_guard(&url_capture.lock)
	clear(&url_capture.data)
}

@(private)
url_capture_text :: proc() -> string {
	sync.mutex_guard(&url_capture.lock)
	return string(url_capture.data[:])
}

@(private)
url_capture_free :: proc() {
	sync.mutex_guard(&url_capture.lock)
	delete(url_capture.data)
	url_capture.data = nil
}

@(private)
url_add_header_mw :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = header(c, "X-Global", "yes")
	return next(c)
}

@(private)
url_path_query_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, strings.concatenate({c.path, "?", c.query}, c.arena))
}

@(private)
url_method_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, c.method)
}

@(private)
url_ok_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "ok")
}

@(test)
test_url_rules_redirect_and_rewrite :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	testing.expect(t, redirect_rule(&app, "/old/:id", "/new/:id"), "redirect rule")
	testing.expect(t, redirect_rule(&app, "/oldwild/*", "/newwild/*", 307), "wild redirect rule")
	testing.expect(t, rewrite_rule(&app, "/v1/*", "/api/v1/*"), "wild rewrite rule")
	testing.expect(t, rewrite_rule(&app, "/v/:id", "/w/:id"), "param rewrite rule")
	get(&app, "/api/v1/items/:id", url_path_query_handler)
	get(&app, "/w/:id", url_path_query_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/old/42?x=1")
	testing.expect_value(t, res.status, 301)
	testing.expect_value(t, res.body_len, 0)
	location, has := resp_header(&res, "Location")
	testing.expect(t, has && location == "/new/42?x=1", "param redirect keeps query")
	res = core_get(rs.port, "/oldwild/a/b?z=2")
	testing.expect_value(t, res.status, 307)
	location, has = resp_header(&res, "Location")
	testing.expect(t, has && location == "/newwild/a/b?z=2", "wild redirect keeps query")
	res = core_get(rs.port, "/v1/items/7?k=v")
	expect_ok(t, &res, 200, "/api/v1/items/7?k=v")
	res = core_get(rs.port, "/v/9?q=1")
	expect_ok(t, &res, 200, "/w/9?q=1")
}

@(test)
test_url_rules_bad_targets_are_refused :: proc(t: ^testing.T) {
	bad := app_init(Test_State, Test_State{})
	defer app_destroy(&bad)
	testing.expect(t, !redirect_rule(&bad, "/x", "//evil.example"), "scheme-relative target refused")
	testing.expect(t, len(app_error(&bad)) > 0, "bad redirect target is noted")
	bad_target := app_init(Test_State, Test_State{})
	defer app_destroy(&bad_target)
	testing.expect(t, !rewrite_rule(&bad_target, "/x", "/a\\b"), "backslash target refused")
	testing.expect(t, len(app_error(&bad_target)) > 0, "bad rewrite target is noted")
	line_app := app_init(Test_State, Test_State{})
	defer app_destroy(&line_app)
	testing.expect(t, !redirect_rule(&line_app, "/x", "/a\nb"), "line break target refused")
	status_app := app_init(Test_State, Test_State{})
	defer app_destroy(&status_app)
	testing.expect(t, !redirect_rule(&status_app, "/x", "/y", 200), "200 redirect status refused")
	testing.expect(t, !redirect_rule(&status_app, "/x2", "/y", 300), "300 redirect status refused")
	testing.expect(t, !redirect_rule(&status_app, "/x3", "/y", 399), "399 redirect status refused")
	testing.expect(t, len(app_error(&status_app)) > 0, "bad redirect status is noted")
	testing.expect(t, redirect_rule(&status_app, "/ok302", "/y", 302), "302 allowed") // The earlier error is kept.
	param_app := app_init(Test_State, Test_State{})
	defer app_destroy(&param_app)
	testing.expect(t, !redirect_rule(&param_app, "/old/:id", "/new/:name"), "target parameter missing")
	testing.expect(t, len(app_error(&param_app)) > 0, "missing target parameter is noted")
	query_app := app_init(Test_State, Test_State{})
	defer app_destroy(&query_app)
	testing.expect(t, !rewrite_rule(&query_app, "/v1/*", "/api/v1/*?x=1"), "rewrite target query refused")
	testing.expect(t, len(app_error(&query_app)) > 0, "rewrite target query is noted")
}

@(test)
test_redirect_slash_remove_and_add :: proc(t: ^testing.T) {
	remove_app := app_init(Test_State, Test_State{}, App_Options{redirect_slash = .Remove})
	defer app_destroy(&remove_app)
	get(&remove_app, "/docs", url_ok_handler)
	get(&remove_app, "/both", url_ok_handler)
	get(&remove_app, "/both/", url_ok_handler)
	rs, serr := start(&remove_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/docs/")
	testing.expect_value(t, res.status, 301)
	location, has := resp_header(&res, "Location")
	testing.expect(t, has && location == "/docs", "remove slash redirect")
	res = core_get(rs.port, "/docs/?a=1")
	location, has = resp_header(&res, "Location")
	testing.expect(t, has && location == "/docs?a=1", "remove slash keeps query")
	res = core_get(rs.port, "/docs")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs.port, "/none/")
	testing.expect_value(t, res.status, 404)
	res = core_get(rs.port, "/both/")
	expect_ok(t, &res, 200, "ok")
	stop(&rs)

	add_app := app_init(Test_State, Test_State{}, App_Options{redirect_slash = .Add})
	defer app_destroy(&add_app)
	get(&add_app, "/docs/", url_ok_handler)
	post(&add_app, "/docs/", url_ok_handler)
	rs2, serr2 := start(&add_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr2, loop.Error.None)
	if serr2 != .None {
		return
	}
	res = core_get(rs2.port, "/docs")
	testing.expect_value(t, res.status, 301)
	location, has = resp_header(&res, "Location")
	testing.expect(t, has && location == "/docs/", "add slash redirect")
	res = met_http(rs2.port, "POST", "/docs")
	testing.expect_value(t, res.status, 308)
	location, has = resp_header(&res, "Location")
	testing.expect(t, has && location == "/docs/", "POST add slash keeps the method with 308")
	res = core_get(rs2.port, "/docs/")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs2.port, "/none")
	testing.expect_value(t, res.status, 404)
	stop(&rs2)
}

@(test)
test_method_override_and_bad_option :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{}, App_Options{method_override = "X-HTTP-Method-Override"})
	defer app_destroy(&app)
	put(&app, "/m", url_method_handler)
	patch(&app, "/p", url_method_handler)
	del(&app, "/d", url_method_handler)
	post(&app, "/post", url_method_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)
	res := met_http(rs.port, "POST", "/m", "X-HTTP-Method-Override: PUT\r\n")
	expect_ok(t, &res, 200, "PUT")
	res = met_http(rs.port, "POST", "/p", "x-http-method-override: PATCH\r\n")
	expect_ok(t, &res, 200, "PATCH")
	res = met_http(rs.port, "POST", "/d", "X-HTTP-Method-Override: DELETE\r\n")
	expect_ok(t, &res, 200, "DELETE")
	res = met_http(rs.port, "POST", "/m", "X-HTTP-Method-Override: PATCH\r\n")
	testing.expect_value(t, res.status, 405)
	res = core_get(rs.port, "/m", "X-HTTP-Method-Override: PUT\r\n")
	testing.expect_value(t, res.status, 405)
	res = met_http(rs.port, "POST", "/m", "X-HTTP-Method-Override: FROB\r\n")
	testing.expect_value(t, res.status, 405)

	bad_app := app_init(Test_State, Test_State{}, App_Options{method_override = "Bad Header"})
	defer app_destroy(&bad_app)
	get(&bad_app, "/x", url_ok_handler)
	_, bad_err := start(&bad_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, bad_err, loop.Error.Invalid)
	testing.expect(t, len(app_error(&bad_app)) > 0, "bad method_override header is noted")
}

@(test)
test_url_rule_added_after_compile_works :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/new", url_ok_handler)
	app_compile(&app)
	testing.expect(t, redirect_rule(&app, "/old", "/new"), "rule added after compile")
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/old")
	testing.expect_value(t, res.status, 301)
	location, has := resp_header(&res, "Location")
	testing.expect(t, has && location == "/new", "late rule redirect")
	stop(&rs)
}

@(test)
test_redirect_runs_global_middleware_and_log_keeps_client_path :: proc(t: ^testing.T) {
	url_capture_reset()
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Request_Id{}, middleware.Access_Log{
		format = .Text,
		fields = {.Path, .Status},
		output = url_capture_write,
	}, middleware.Metrics{}, url_add_header_mw)
	redirect_rule(&app, "/old", "/new", 302)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/old?x=1")
	testing.expect_value(t, res.status, 302)
	added, has_added := resp_header(&res, "X-Global")
	testing.expect(t, has_added && added == "yes", "global middleware ran for redirect")
	_, has_id := resp_header(&res, "X-Request-Id")
	testing.expect(t, has_id, "request id global middleware ran for redirect")
	res = core_get(rs.port, "/metrics")
	testing.expect_value(t, res.status, 200)
	body := string(res.body[:res.body_len])
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="",status="302"} 1`), "redirect counted")
	stop(&rs)
	text := url_capture_text()
	testing.expect(t, strings.contains(text, "path=/old status=302"), "redirect access log line")

	url_capture_reset()
	rewrite_app := app_init(Test_State, Test_State{})
	defer app_destroy(&rewrite_app)
	use(&rewrite_app, middleware.Access_Log{
		format = .Text,
		fields = {.Path, .Status},
		output = url_capture_write,
	})
	rewrite_rule(&rewrite_app, "/v1/*", "/api/v1/*")
	get(&rewrite_app, "/api/v1/item", url_path_query_handler)
	rs2, serr2 := start(&rewrite_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr2, loop.Error.None)
	if serr2 != .None {
		return
	}
	res = core_get(rs2.port, "/v1/item?q=1")
	expect_ok(t, &res, 200, "/api/v1/item?q=1")
	stop(&rs2)
	text = url_capture_text()
	testing.expect(t, strings.contains(text, "path=/v1/item status=200"), "access log shows the client path")
	testing.expect(t, !strings.contains(text, "path=/api/v1/item"), "access log hides the rewritten path")
	url_capture_free()
}
