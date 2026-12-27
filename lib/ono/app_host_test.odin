package ono

import "core:testing"

// App-level tests of host views and of the middleware of groups for a 404 and a 405.

ah_mw_x :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'X')
	return next(c)
}

ah_mw_y :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'Y')
	return next(c)
}

// ah_mw_options answers a preflight request itself, like a CORS middleware.
ah_mw_options :: proc(c: ^Ctx(Test_State)) -> Res {
	if method(c) == "OPTIONS" {
		return text(204, "")
	}
	return next(c)
}

ah_log :: proc(st: ^Test_State) -> string {
	return string(st.log[:st.log_len])
}

@(test)
test_app_host_views :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/who", ar_tag_a)
	get(&app, "/rootonly", ar_tag_a)
	get(&app, "/only", ar_tag_a)
	get(&app, "/mw", ar_tag_a)
	api := host(&app, "api.example.com")
	use(&api, ah_mw_x)
	get(&api, "/who", ar_tag_b)
	post(&api, "/only", ar_tag_b)
	get(&api, "/mw", ar_tag_b)
	same := host(&app, "Api.Example.Com") // The same host in another case is the same view.
	get(&same, "/extra", ar_tag_c)
	wild := host(&app, "*.example.com")
	get(&wild, "/who", ar_tag_c)
	tenant := host(&app, ":tenant.example.org")
	get(&tenant, "/t", ar_show)
	testing.expectf(t, app_error(&app) == "", "unexpected problem: %s", app_error(&app))

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)

	expect_answer(t, rs.port, "GET", "/who", 200, "B", "api.example.com") // An exact host beats a pattern.
	expect_answer(t, rs.port, "GET", "/who", 200, "B", "API.Example.COM:8080") // Case and port do not count.
	expect_answer(t, rs.port, "GET", "/who", 200, "C", "shop.example.com")
	expect_answer(t, rs.port, "GET", "/who", 200, "C", "a.b.example.com") // `*` takes one or more labels.
	expect_answer(t, rs.port, "GET", "/who", 200, "A", "example.com")
	expect_answer(t, rs.port, "GET", "/who", 200, "A", "other.org")
	expect_answer(t, rs.port, "GET", "/who", 200, "A", "")
	expect_answer(t, rs.port, "GET", "/extra", 200, "C", "api.example.com")
	expect_answer(t, rs.port, "GET", "/rootonly", 200, "A", "api.example.com") // The app's own routes answer.
	expect_answer(t, rs.port, "GET", "/only", 200, "A", "api.example.com") // The host has no GET: the app has.
	expect_answer(t, rs.port, "POST", "/only", 200, "B", "api.example.com")
	expect_answer(t, rs.port, "GET", "/t", 200, "tenant=acme", "acme.example.org")
	expect_answer(t, rs.port, "GET", "/t", 404, NOT_FOUND_BODY, "example.org")
	res := ask(rs.port, "PUT", "/only", "api.example.com")
	testing.expect_value(t, res.status, 405)
	allow, _ := resp_header(&res, "allow")
	testing.expect_value(t, allow, "POST") // The 405 of the host, as the app has no PUT either.

	app.state.log_len = 0
	expect_answer(t, rs.port, "GET", "/mw", 200, "B", "api.example.com")
	testing.expect_value(t, ah_log(&app.state), "X") // The middleware of a host view is for that host.
	app.state.log_len = 0
	expect_answer(t, rs.port, "GET", "/mw", 200, "A", "other.org")
	testing.expect_value(t, ah_log(&app.state), "")
}

@(test)
test_app_group_middleware_for_404_and_405 :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	api := group(&app, "/api", ah_mw_x)
	get(&api, "/ping", ar_tag_a)
	v2 := group(&api, "/v2", ah_mw_y)
	get(&v2, "/ping", ar_tag_b)
	cors := group(&app, "/cors", ah_mw_options)
	get(&cors, "/x", ar_tag_c)
	num := group(&app, "/t/:id{[0-9]+}", ah_mw_y)
	get(&num, "/x", ar_tag_c)
	host_api := host(&app, "api.example.com")
	hg := group(&host_api, "/h", ah_mw_x)
	get(&hg, "/x", ar_tag_c)
	get(&app, "/plain", ar_tag_a)
	testing.expectf(t, app_error(&app) == "", "unexpected problem: %s", app_error(&app))

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)

	Step :: struct {
		method, path, host: string,
		status:             int,
		log:                string,
	}
	steps := [?]Step{
		{"GET", "/api/ping", "x", 200, "X"}, // A route that matches runs its own chain.
		{"GET", "/api/nothing", "x", 404, "X"},
		{"GET", "/api", "x", 404, "X"}, // The prefix itself.
		{"GET", "/apix/nothing", "x", 404, ""}, // Whole segments only.
		{"GET", "/api/v2/nothing", "x", 404, "XY"}, // The longest prefix, which has its parent's middleware.
		{"POST", "/api/ping", "x", 405, "X"},
		{"POST", "/api/v2/ping", "x", 405, "XY"},
		{"OPTIONS", "/cors/anything", "x", 204, ""}, // A preflight answered by the middleware.
		{"GET", "/cors/anything", "x", 404, ""},
		{"GET", "/t/12/nothing", "x", 404, "Y"}, // A rule in the prefix.
		{"GET", "/t/ab/nothing", "x", 404, ""},
		{"GET", "/h/nothing", "api.example.com", 404, "X"}, // A group of a host view is for that host.
		{"GET", "/h/nothing", "other.org", 404, ""},
		{"GET", "/plain/nothing", "x", 404, ""},
		{"POST", "/plain", "x", 405, ""},
	}
	for step in steps {
		app.state.log_len = 0
		res := ask(rs.port, step.method, step.path, step.host)
		testing.expectf(t, res.status == step.status, "%s %s (host %s): status %d, want %d", step.method, step.path, step.host, res.status, step.status)
		testing.expectf(t, ah_log(&app.state) == step.log, "%s %s (host %s): middleware ran %q, want %q", step.method, step.path, step.host, ah_log(&app.state), step.log)
	}
	res := ask(rs.port, "POST", "/api/ping")
	allow, _ := resp_header(&res, "allow")
	testing.expect_value(t, allow, "GET, HEAD")
}
