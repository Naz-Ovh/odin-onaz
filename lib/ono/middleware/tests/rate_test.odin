package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"
import "core:thread"
import loop "onaz:net/loop"

@(private)
rate_test_key :: proc(r: ^ono.Request) -> string {
	return ono.req_header(r, "X-Key")
}

@(private)
rate_test_response :: proc(r: ^ono.Request) -> ono.Res {
	return ono.text(429, "slow")
}

@(private)
Rate_Mount_State :: struct {}

@(private)
rate_mount_ok :: proc(c: ^ono.Ctx(Rate_Mount_State)) -> ono.Res {
	_ = c
	return ono.text(200, "inner")
}

@(test)
test_rate_limit_and_eviction :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Rate{limit = 2, window_seconds = 60, max_keys = 2, key = rate_test_key})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for _ in 0 ..< 2 {
		res := cors_req(rs.port, "GET", "/x", "X-Key: a\r\n")
		expect_ok(t, &res, 200, "ok")
		limit, _ := resp_header(&res, "RateLimit-Limit")
		testing.expect_value(t, limit, "2")
	}
	res := cors_req(rs.port, "GET", "/x", "X-Key: a\r\n")
	expect_ok(t, &res, 429, "Too Many Requests")
	retry, found := resp_header(&res, "Retry-After")
	testing.expect(t, found && len(retry) > 0, "retry header")
	res = cors_req(rs.port, "GET", "/x", "X-Key: b\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "X-Key: c\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "X-Key: a\r\n")
	expect_ok(t, &res, 200, "ok")
}

@(test)
test_rate_skip_custom_and_bad_settings :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Rate{limit = 1, key = rate_test_key, skip = core_skip_path, on_limit = rate_test_response, no_headers = true})
	ono.get(&app, "/skip", core_ok)
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for _ in 0 ..< 2 {
		res := core_get(rs.port, "/skip")
		expect_ok(t, &res, 200, "ok")
	}
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs.port, "/x")
	expect_ok(t, &res, 429, "slow")
	_, found := resp_header(&res, "RateLimit-Limit")
	testing.expect(t, !found, "headers disabled")
	err, has_text := core_bad_app(middleware.Rate{limit = -1})
	testing.expect(t, err == .Invalid && has_text, "negative limit is invalid")
}

@(test)
test_rate_group_route_and_mounted_levels :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	g := ono.group(&app, "/g", middleware.Rate{limit = 1, key = rate_test_key})
	ono.get(&g, "/x", core_ok)
	ono.get(&app, "/r", core_ok, middleware.Rate{limit = 1, key = rate_test_key})
	inner := ono.app_init(Rate_Mount_State, Rate_Mount_State{})
	defer ono.app_destroy(&inner)
	ono.get(&inner, "/x", rate_mount_ok, middleware.Rate{limit = 1, key = rate_test_key})
	testing.expect(t, ono.mount(&app, "/blog", &inner), "rate mount")
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/g/x", "X-Key: a\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/g/x", "X-Key: a\r\n")
	expect_ok(t, &res, 429, "Too Many Requests")
	res = cors_req(rs.port, "GET", "/g/x", "X-Key: b\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/r", "X-Key: a\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/r", "X-Key: a\r\n")
	expect_ok(t, &res, 429, "Too Many Requests")
	res = cors_req(rs.port, "GET", "/blog/x", "X-Key: a\r\n")
	expect_ok(t, &res, 200, "inner")
	res = cors_req(rs.port, "GET", "/blog/x", "X-Key: a\r\n")
	expect_ok(t, &res, 429, "Too Many Requests")
}

@(private)
Rate_Client :: struct {
	port:  int,
	count: int,
	pass:  int,
	deny:  int,
	fail:  int,
}

@(private)
rate_client_run :: proc(data: rawptr) {
	c := cast(^Rate_Client)data
	for _ in 0 ..< c.count {
		res := raw_request(c.port, "GET /x HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
		if !res.ok {
			c.fail += 1
		} else if res.status == 200 {
			c.pass += 1
		} else if res.status == 429 {
			c.deny += 1
		} else {
			c.fail += 1
		}
	}
}

@(test)
test_rate_two_loops_share_one_limit_for_a_key :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Rate{limit = 25, window_seconds = 3600})
	ono.get(&app, "/x", core_ok)
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	clients: [2]Rate_Client
	threads: [2]^thread.Thread
	for i in 0 ..< 2 {
		clients[i] = Rate_Client{port = rs.port, count = 60}
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&clients[i], rate_client_run)
	}
	for i in 0 ..< 2 {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
	}
	ono.stop(&rs)
	total_pass, total_deny, total_fail := 0, 0, 0
	for c in clients {
		testing.expect_value(t, c.fail, 0)
		total_pass += c.pass
		total_deny += c.deny
		total_fail += c.fail
	}
	testing.expect_value(t, total_fail, 0)
	testing.expect_value(t, total_pass, 25)
	testing.expect_value(t, total_deny, 95)
}

