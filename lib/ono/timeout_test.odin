package ono

import "core:fmt"
import "core:strings"
import "core:testing"
import "onaz:ono/middleware"

@(private = "file")
Mwto_Show :: proc(c: ^Ctx(Test_State)) -> Res {
	d, ok := timeout_setting(c)
	if !ok {
		return text(200, "none")
	}
	return text(200, fmt.aprintf("%d|%d|%s", d.seconds, d.status, d.message, allocator = c.arena))
}

@(private = "file")
mwto_late_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	_ = late
	return later()
}

@(private = "file")
mwto_cancel_probe :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	ok := on_cancel(c, proc(r: ^Request, data: rawptr) {
		_ = r
		_ = data
	})
	return text(200, fmt.aprintf("%v|%v", cancelled(c), ok, allocator = c.arena))
}

@(private = "file")
mwto_skip_path :: proc(r: ^Request) -> bool {
	return r.path == "/skip"
}

@(test)
test_timeout_settings_defaults_skip_and_stack_copy :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	buf: [16]u8 = ---
	copy(buf[:], "stack msg")
	cfg := middleware.Timeout{seconds = 7, status = 503, message = string(buf[:9])}
	use(&app, cfg)
	for i in 0 ..< 9 {
		buf[i] = 'x'
	}
	g := group(&app, "/g", middleware.Timeout{seconds = 2})
	get(&g, "/x", Mwto_Show)
	get(&app, "/root", Mwto_Show)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	a := test_send(client, "GET", "/root")
	testing.expect_value(t, string(a.body), "7|503|stack msg")
	a = test_send(client, "GET", "/g/x")
	testing.expect_value(t, string(a.body), "2|504|Gateway Timeout")
	test_end(client)

	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	get(&app2, "/zero", Mwto_Show, middleware.Timeout{})
	get(&app2, "/route", Mwto_Show, middleware.Timeout{seconds = 4, status = 500, message = "route"})
	get(&app2, "/skip", Mwto_Show, middleware.Timeout{seconds = 1, skip = mwto_skip_path})
	c2, err2 := test_client(&app2, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err2, .None) {
		return
	}
	a = test_send(c2, "GET", "/zero")
	testing.expect_value(t, string(a.body), "30|504|Gateway Timeout")
	a = test_send(c2, "GET", "/route")
	testing.expect_value(t, string(a.body), "4|500|route")
	a = test_send(c2, "GET", "/skip")
	testing.expect_value(t, string(a.body), "none")
	test_end(c2)

	app3 := app_init(Test_State, Test_State{})
	defer app_destroy(&app3)
	use(&app3, middleware.Timeout{skip = mwto_skip_path})
	get(&app3, "/skip", Mwto_Show)
	c3, err3 := test_client(&app3, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err3, .None) {
		return
	}
	a = test_send(c3, "GET", "/skip")
	testing.expect_value(t, string(a.body), "none")
	test_end(c3)
}

@(test)
test_timeout_wrong_settings_are_app_error :: proc(t: ^testing.T) {
	bad := []middleware.Timeout{
		{seconds = -1},
		{status = 200},
		{status = 600},
	}
	for cfg in bad {
		app := app_init(Test_State, Test_State{})
		use(&app, cfg)
		get(&app, "/x", Mwto_Show)
		msg := app_error(&app)
		testing.expect(t, strings.contains(msg, "timeout"), "wrong timeout setting was accepted")
		_, err := start(&app, "127.0.0.1", 0, 1)
		testing.expect_value(t, err, .Invalid)
		app_destroy(&app)
	}
}

@(test)
test_timeout_limits_late_handler_with_config_status_and_message :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Timeout{seconds = 1, status = 503, message = "late slow"})
	get(&app, "/late", mwto_late_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 2500})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/late")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 503)
	testing.expect_value(t, string(a.body), "late slow")
}

@(test)
test_timeout_helpers_are_false_outside_blocking :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/probe", mwto_cancel_probe)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/probe")
	testing.expect_value(t, string(a.body), "false|false")
}
