package ono

import "onaz:ono/middleware"
import "core:strings"
import "core:testing"
import "core:thread"
import loop "onaz:net/loop"

@(private)
met_http :: proc(port: int, method, path: string, extra := "") -> Test_Response {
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
met_handler_ok :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "hello")
}

@(private)
met_handler_made :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(201, "made")
}

@(private)
met_handler_anything :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "ok")
}

@(private)
met_skip_path :: proc(r: ^Request) -> bool {
	return r.path == "/skip"
}

@(test)
test_metrics_middleware_default_and_labels :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Metrics{})
	get(&app, "/users/:id", met_handler_ok)
	post(&app, "/users", met_handler_made)
	all(&app, "/anything", met_handler_anything)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/users/42")
	expect_ok(t, &res, 200, "hello")
	res = core_get(rs.port, "/users/7")
	expect_ok(t, &res, 200, "hello")
	res = met_http(rs.port, "POST", "/users")
	expect_ok(t, &res, 201, "made")
	res = met_http(rs.port, "BREW", "/anything")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs.port, "/missing")
	expect_ok(t, &res, 404, "Not Found\n")
	res = core_get(rs.port, "/metrics")
	testing.expect_value(t, res.status, 200)
	stop(&rs)
	body := string(res.body[:res.body_len])
	content_type, has_ct := resp_header(&res, "Content-Type")
	testing.expect(t, has_ct && strings.contains(content_type, "version=0.0.4"), "Prometheus content type")
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="/users/:id",status="200"} 2`), "GET route pattern total")
	testing.expect(t, met_contains(body, `http_requests_total{method="POST",route="/users",status="201"} 1`), "POST route total")
	testing.expect(t, met_contains(body, `http_requests_total{method="other",route="/anything",status="200"} 1`), "unknown method total")
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="",status="404"} 1`), "no route total")
	testing.expect(t, !met_contains(body, `route="/users/42"`), "raw path is not a label")
	testing.expect(t, !met_contains(body, `route="/metrics"`), "metrics request is not counted")
	testing.expect(t, met_contains(body, `http_request_duration_seconds_count{route="/users/:id"} 2`), "histogram count")
	testing.expect(t, met_contains(body, `http_request_duration_seconds_bucket{route="/users/:id",le="+Inf"} 2`), "histogram inf")
	testing.expect(t, met_contains(body, `http_response_body_bytes_total{route="/users/:id"} 10`), "body bytes by route")
	testing.expect(t, met_contains(body, `http_response_body_bytes_total{route="/users"} 4`), "POST body bytes")
	testing.expect(t, met_contains(body, `http_response_body_bytes_total{route=""} 10`), "no route body bytes")
	testing.expect(t, !met_contains(body, "\nhttp_requests_in_progress "), "zero gauge left out")
}

@(test)
test_metrics_middleware_options_allow_and_skip :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Metrics{
		path = "/stats",
		name_prefix = "my_",
		buckets = []f64{0.001, 1},
		allow = []string{"127.0.0.1"},
	})
	get(&app, "/p/:id", met_handler_anything)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/p/1")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs.port, "/stats")
	testing.expect_value(t, res.status, 200)
	stop(&rs)
	body := string(res.body[:res.body_len])
	testing.expect(t, met_contains(body, `my_http_requests_total{method="GET",route="/p/:id",status="200"} 1`), "custom prefix and path")
	testing.expect(t, met_contains(body, `my_http_request_duration_seconds_bucket{route="/p/:id",le="0.001"}`), "custom bucket")
	testing.expect(t, met_contains(body, `my_http_request_duration_seconds_bucket{route="/p/:id",le="1"}`), "custom bucket 1")

	denied := app_init(Test_State, Test_State{})
	defer app_destroy(&denied)
	use(&denied, middleware.Metrics{allow = []string{"10.0.0.1"}})
	get(&denied, "/x", met_handler_anything)
	rs2, serr2 := start(&denied, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr2, loop.Error.None)
	if serr2 != .None {
		return
	}
	res = core_get(rs2.port, "/metrics")
	testing.expect_value(t, res.status, 403)
	stop(&rs2)

	skipped := app_init(Test_State, Test_State{})
	defer app_destroy(&skipped)
	use(&skipped, middleware.Metrics{skip = met_skip_path})
	get(&skipped, "/count", met_handler_anything)
	get(&skipped, "/skip", met_handler_anything)
	rs3, serr3 := start(&skipped, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr3, loop.Error.None)
	if serr3 != .None {
		return
	}
	res = core_get(rs3.port, "/skip")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs3.port, "/count")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs3.port, "/metrics")
	testing.expect_value(t, res.status, 200)
	stop(&rs3)
	body = string(res.body[:res.body_len])
	testing.expect(t, met_contains(body, `route="/count"`), "counted route")
	testing.expect(t, !met_contains(body, `route="/skip"`), "skipped route is left out")
}

@(test)
test_metrics_middleware_wrong_settings :: proc(t: ^testing.T) {
	Bad :: struct {
		cfg: middleware.Metrics,
	}
	cases := []Bad{
		{middleware.Metrics{path = "metrics"}},
		{middleware.Metrics{path = "/a?b"}},
		{middleware.Metrics{buckets = []f64{0.5, 0.1}}},
		{middleware.Metrics{name_prefix = "1bad"}},
		{middleware.Metrics{allow = []string{"not-an-address"}}},
	}
	for tc in cases {
		app := app_init(Test_State, Test_State{})
		use(&app, tc.cfg)
		get(&app, "/x", met_handler_anything)
		_, err := start(&app, "127.0.0.1", 0, 1)
		testing.expect_value(t, err, loop.Error.Invalid)
		testing.expect(t, len(app_error(&app)) > 0, "metrics setting problem is noted")
		app_destroy(&app)
	}
}

@(test)
test_metrics_middleware_group_and_route_levels :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	api := group(&app, "/api", middleware.Metrics{path = "/api/metrics"})
	get(&api, "/users/:id", met_handler_anything)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/api/users/3")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs.port, "/api/metrics")
	testing.expect_value(t, res.status, 200)
	stop(&rs)
	body := string(res.body[:res.body_len])
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="/api/users/:id",status="200"} 1`), "group level metrics")

	route_app := app_init(Test_State, Test_State{})
	defer app_destroy(&route_app)
	get(&route_app, "/r/metrics", met_handler_anything, middleware.Metrics{path = "/r/metrics"})
	rs2, serr2 := start(&route_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr2, loop.Error.None)
	if serr2 != .None {
		return
	}
	res = core_get(rs2.port, "/r/metrics")
	testing.expect_value(t, res.status, 200)
	res_body := string(res.body[:res.body_len])
	testing.expect(t, met_contains(res_body, "# HELP http_requests_total"), "route level metrics endpoint")
	stop(&rs2)
}

@(private)
Met_Client :: struct {
	port:  int,
	count: int,
	fail:  int,
}

@(private)
met_client_run :: proc(data: rawptr) {
	c := cast(^Met_Client)data
	for _ in 0 ..< c.count {
		res := core_get(c.port, "/x")
		if !res.ok || res.status != 200 {
			c.fail += 1
		}
	}
}

@(test)
test_metrics_middleware_two_loops_exact :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Metrics{})
	get(&app, "/x", met_handler_anything)
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	clients: [4]Met_Client
	threads: [4]^thread.Thread
	for i in 0 ..< 4 {
		clients[i] = Met_Client{port = rs.port, count = 50}
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&clients[i], met_client_run)
	}
	for i in 0 ..< 4 {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
	}
	for i in 0 ..< 4 {
		testing.expect_value(t, clients[i].fail, 0)
	}
	res := core_get(rs.port, "/metrics")
	testing.expect_value(t, res.status, 200)
	stop(&rs)
	body := string(res.body[:res.body_len])
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="/x",status="200"} 200`), "exact total over loops")
	testing.expect(t, met_contains(body, `http_request_duration_seconds_count{route="/x"} 200`), "exact histogram over loops")
	testing.expect(t, met_contains(body, `http_response_body_bytes_total{route="/x"} 400`), "exact body bytes over loops")
}
