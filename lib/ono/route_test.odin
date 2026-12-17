package ono

import "core:testing"

route_health_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'h')
	return text(200, "health")
}

route_user_create_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'c')
	return text(200, "created")
}

route_user_id_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'i')
	return text(200, "user")
}

route_billing_info_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'b')
	return text(200, "billing")
}

route_open_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'o')
	return text(200, "open")
}

route_locked_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'l')
	return text(200, "locked")
}

route_admin_stats_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 's')
	return text(200, "stats")
}

route_cfg_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, c.app.name)
}

route_ret_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "ret")
}

route_mw_user :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'U')
	return next(c)
}

route_mw_billing :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'B')
	return next(c)
}

route_mw_auth :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'A')
	return next(c)
}

route_mw_admin :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'D')
	return next(c)
}

route_user_routes :: proc(r: ^App(Test_State)) {
	use(r, route_mw_user)
	post(r, "/create", route_user_create_handler)
	get(r, "/:id", route_user_id_handler)
}

route_billing_routes :: proc(r: ^App(Test_State)) {
	use(r, route_mw_billing)
	get(r, "/info", route_billing_info_handler)
}

route_mixed_routes :: proc(r: ^App(Test_State)) {
	get(r, "/open", route_open_handler)
	use(r, route_mw_auth)
	get(r, "/locked", route_locked_handler)
}

route_admin_routes :: proc(r: ^App(Test_State)) {
	use(r, route_mw_admin)
	get(r, "/stats", route_admin_stats_handler)
}

route_nested_user_routes :: proc(r: ^App(Test_State)) {
	use(r, route_mw_user)
	route(r, "/admin", route_admin_routes)
	post(r, "/create", route_user_create_handler)
}

Route_Cfg :: struct {
	label: string,
	path:  string,
}

route_cfg_routes :: proc(r: ^App(Test_State), cfg: Route_Cfg) {
	r._root.state.name = cfg.label
	get(r, cfg.path, route_cfg_handler)
}

route_ret_routes :: proc(r: ^App(Test_State)) -> int {
	get(r, "/one", route_ret_handler)
	return 42
}

route_ret_arg_routes :: proc(r: ^App(Test_State), n: int) -> int {
	get(r, "/one", route_ret_handler)
	return n * 2
}

@(test)
test_route_scoped_use_isolation :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)

	get(&app, "/health", route_health_handler)
	route(&app, "/api/user", route_user_routes)
	route(&app, "/api/billing", route_billing_routes)

	app_compile(&app)
	testing.expect_value(t, len(app.routes), 4)
	if len(app.routes) != 4 {
		return
	}
	testing.expect_value(t, app.routes[0].group_id, -1)
	testing.expect_value(t, len(app.routes[0].chain), 1)
	testing.expect_value(t, app.routes[1].group_id, 0)
	testing.expect_value(t, len(app.routes[1].chain), 2)
	testing.expect_value(t, app.routes[2].group_id, 0)
	testing.expect_value(t, len(app.routes[2].chain), 2)
	testing.expect_value(t, app.routes[3].group_id, 1)
	testing.expect_value(t, len(app.routes[3].chain), 2)

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)

	res := raw_request(rs.port, "GET /health HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "health")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "h")

	app.state.log_len = 0
	res = raw_request(rs.port, "POST /api/user/create HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "created")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "Uc")

	app.state.log_len = 0
	res = raw_request(rs.port, "GET /api/user/42 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "user")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "Ui")

	app.state.log_len = 0
	res = raw_request(rs.port, "GET /api/billing/info HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "billing")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "Bb")
}

@(test)
test_route_use_registration_order :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)

	route(&app, "/api/mixed", route_mixed_routes)

	app_compile(&app)
	testing.expect_value(t, len(app.routes), 2)
	if len(app.routes) != 2 {
		return
	}
	testing.expect_value(t, len(app.routes[0].chain), 1)
	testing.expect_value(t, len(app.routes[1].chain), 2)

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)

	res := raw_request(rs.port, "GET /api/mixed/open HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "open")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "o")

	app.state.log_len = 0
	res = raw_request(rs.port, "GET /api/mixed/locked HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "locked")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "Al")
}

@(test)
test_route_nested_and_params_and_return :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)

	route(&app, "/api/user", route_nested_user_routes)
	route(&app, "/cfg", route_cfg_routes, Route_Cfg{label = "cfg-ok", path = "/show"})
	n := route(&app, "/ret", route_ret_routes)
	v := route(&app, "/ret-arg", route_ret_arg_routes, 7)
	testing.expect_value(t, n, 42)
	testing.expect_value(t, v, 14)
	testing.expect_value(t, app.state.name, "cfg-ok")

	app_compile(&app)
	testing.expect_value(t, len(app.routes), 5)
	if len(app.routes) != 5 {
		return
	}
	testing.expect_value(t, len(app.routes[0].chain), 3)
	testing.expect_value(t, len(app.routes[1].chain), 2)
	testing.expect_value(t, len(app.routes[2].chain), 1)
	testing.expect_value(t, len(app.routes[3].chain), 1)
	testing.expect_value(t, len(app.routes[4].chain), 1)

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)

	res := raw_request(rs.port, "GET /api/user/admin/stats HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "stats")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "UDs")

	app.state.log_len = 0
	res = raw_request(rs.port, "POST /api/user/create HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "created")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "Uc")

	res = raw_request(rs.port, "GET /cfg/show HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "cfg-ok")
	res = raw_request(rs.port, "GET /ret/one HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "ret")
	res = raw_request(rs.port, "GET /ret-arg/one HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "ret")
}
