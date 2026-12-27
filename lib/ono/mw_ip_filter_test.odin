package ono

import "core:testing"

@(test)
test_ip_filter_ranges :: proc(t: ^testing.T) {
	inputs := [?]string{"10.1.0.0/16", "10.0.0.0/8", "2001:db8::/32", "192.0.2.1-192.0.2.9"}
	env := Prepare_Env{allocator = context.allocator}
	list, ok := ip_filter_prepare_list(inputs[:], &env)
	testing.expect(t, ok, "ranges prepare")
	defer delete(list)
	values := [?]struct {address: string, contains: bool}{
		{"10.2.3.4", true}, {"11.0.0.1", false}, {"192.0.2.9", true}, {"192.0.2.10", false},
		{"2001:db8::1", true}, {"2001:db9::1", false},
	}
	for item in values {
		addr, valid := ip_parse(item.address)
		value, v6 := ip_filter_value(addr)
		testing.expectf(t, valid && ip_filter_contains(list, value, v6) == item.contains, "address %s", item.address)
	}
}

@(test)
test_ip_filter_requests :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Ip_Filter_Config{allow = []string{"127.0.0.0/8"}})
	get(&app, "/allowed", core_ok)
	get(&app, "/denied", core_ok, Ip_Filter_Config{deny = []string{"127.0.0.1"}})
	g := group(&app, "/group", Ip_Filter_Config{allow = []string{"::1"}})
	get(&g, "/x", core_ok)
	get(&app, "/skip", core_ok, Ip_Filter_Config{deny = []string{"127.0.0.1"}, skip = core_skip_path})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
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
		err, has_text := core_bad_app(Ip_Filter_Config{deny = []string{text}})
		testing.expectf(t, err == .Invalid && has_text, "bad range %s", text)
	}
}
