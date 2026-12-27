package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"

@(test)
test_ip_filter_requests :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Ip_Filter{allow = []string{"127.0.0.0/8"}})
	ono.get(&app, "/allowed", core_ok)
	ono.get(&app, "/denied", core_ok, middleware.Ip_Filter{deny = []string{"127.0.0.1"}})
	g := ono.group(&app, "/group", middleware.Ip_Filter{allow = []string{"::1"}})
	ono.get(&g, "/x", core_ok)
	ono.get(&app, "/skip", core_ok, middleware.Ip_Filter{deny = []string{"127.0.0.1"}, skip = core_skip_path})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/allowed")
	expect_ok(t, &res, 200, "ok")
	res = core_get(rs.port, "/denied")
	expect_ok(t, &res, 403, "Forbidden")
	res = core_get(rs.port, "/group/x")
	expect_ok(t, &res, 403, "Forbidden")
	res = core_get(rs.port, "/skip")
	expect_ok(t, &res, 200, "ok")
}

@(test)
test_ip_filter_bad_settings :: proc(t: ^testing.T) {
	bad := [?]string{"unix", "10.0.0.0/33", "bad", "10.0.0.2-10.0.0.1"}
	for text in bad {
		err, has_text := core_bad_app(middleware.Ip_Filter{deny = []string{text}})
		testing.expectf(t, err == .Invalid && has_text, "bad range %s", text)
	}
}
