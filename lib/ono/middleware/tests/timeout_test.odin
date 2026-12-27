package ono_middleware_tests

import "onaz:ono"
import "core:fmt"
import "core:testing"
import "onaz:ono/middleware"

@(private = "file")
mwto_late_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	late, ok := ono.defer_reply(c, 5)
	if !ok {
		return ono.err(503, "busy")
	}
	_ = late
	return ono.later()
}

@(private = "file")
mwto_cancel_probe :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	ok := ono.on_cancel(c, proc(r: ^ono.Request, data: rawptr) {
		_ = r
		_ = data
	})
	return ono.text(200, fmt.aprintf("%v|%v", ono.cancelled(c), ok, allocator = c.arena))
}

@(test)
test_timeout_limits_late_handler_with_config_status_and_message :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Timeout{seconds = 1, status = 503, message = "late slow"})
	ono.get(&app, "/late", mwto_late_handler)
	client, err := ono.test_client(&app, ono.Test_Options{timeout_ms = 2500})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.test_end(client)
	a := ono.test_send(client, "GET", "/late")
	testing.expect_value(t, a.error, ono.Test_Error.None)
	testing.expect_value(t, a.status, 503)
	testing.expect_value(t, string(a.body), "late slow")
}

@(test)
test_timeout_helpers_are_false_outside_blocking :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/probe", mwto_cancel_probe)
	client, err := ono.test_client(&app, ono.Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.test_end(client)
	a := ono.test_send(client, "GET", "/probe")
	testing.expect_value(t, string(a.body), "false|false")
}
