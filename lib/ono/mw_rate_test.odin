package ono

import "core:testing"
import "core:thread"
import loop "onaz:net/loop"

@(private)
rate_test_key :: proc(r: ^Request) -> string {
	return req_header(r, "X-Key")
}

@(private)
rate_test_response :: proc(r: ^Request) -> Res {
	return text(429, "slow")
}

@(private)
Rate_Mount_State :: struct {}

@(private)
rate_mount_ok :: proc(c: ^Ctx(Rate_Mount_State)) -> Res {
	_ = c
	return text(200, "inner")
}

@(test)
test_rate_limit_and_eviction :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Rate_Config{limit = 2, window_seconds = 60, max_keys = 2, key = rate_test_key})
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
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
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Rate_Config{limit = 1, key = rate_test_key, skip = core_skip_path, on_limit = rate_test_response, no_headers = true})
	get(&app, "/skip", core_ok)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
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
	err, has_text := core_bad_app(Rate_Config{limit = -1})
	testing.expect(t, err == .Invalid && has_text, "negative limit is invalid")
}

@(test)
test_rate_group_route_and_mounted_levels :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	g := group(&app, "/g", Rate_Config{limit = 1, key = rate_test_key})
	get(&g, "/x", core_ok)
	get(&app, "/r", core_ok, Rate_Config{limit = 1, key = rate_test_key})
	inner := app_init(Rate_Mount_State, Rate_Mount_State{})
	defer app_destroy(&inner)
	get(&inner, "/x", rate_mount_ok, Rate_Config{limit = 1, key = rate_test_key})
	testing.expect(t, mount(&app, "/blog", &inner), "rate mount")
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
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
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Rate_Config{limit = 25, window_seconds = 3600})
	get(&app, "/x", core_ok)
	rs, err := start(&app, "127.0.0.1", 0, 2)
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
	stop(&rs)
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

@(test)
test_rate_shards_are_separate_cache_lines :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Rate_Config{limit = 10, max_keys = 160})
	rate_run_marker: proc(c: ^Ctx(Test_State), data: rawptr) -> Res = rate_run
	data: ^Rate_Data
	for item in app.mw_items {
		for entry in item.entries {
			if entry.run == rate_run_marker {
				data = (^Rate_Data)(entry.data)
			}
		}
	}
	if !testing.expect(t, data != nil, "rate data") {
		return
	}
	testing.expect_value(t, len(data.shards), RATE_SHARDS)
	for shard, i in data.shards {
		testing.expect_value(t, uintptr(shard) % 64, uintptr(0))
		if i > 0 {
			diff := int(uintptr(shard)) - int(uintptr(data.shards[i - 1]))
			if diff < 0 {
				diff = -diff
			}
			testing.expect(t, diff >= 64, "two shards share a cache line")
		}
	}
}
