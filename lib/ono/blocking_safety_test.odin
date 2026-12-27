package ono

import "core:fmt"
import "core:net"
import "core:strings"
import "core:testing"
import "onaz:ono/middleware"

@(private = "file")
Blk_Safe_State :: struct {}

@(private = "file")
blk_safe_pass :: proc(c: ^Ctx(Blk_Safe_State)) -> Res {
	return next(c)
}

@(private = "file")
blk_safe_noop :: proc(c: ^Ctx(Blk_Safe_State), data: rawptr) -> Res {
	_ = c
	_ = data
	return nil
}

@(private = "file")
blk_safe_addr :: proc(c: ^Ctx(Blk_Safe_State)) -> Res {
	addr, ok := client_address(c)
	if !ok {
		return err(500, "no address")
	}
	return text(200, net.address_to_string(addr, c.arena))
}

@(test)
test_blocking_client_address_works_and_matches_loop :: proc(t: ^testing.T) {
	app := app_init(Blk_Safe_State, Blk_Safe_State{}, App_Options{
		trusted_proxies = []string{"127.0.0.1"},
	})
	defer app_destroy(&app)
	get_blocking(&app, "/blocking", blk_safe_addr)
	get(&app, "/loop", blk_safe_addr)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	for path in ([2]string{"/blocking", "/loop"}) {
		req_buf: [256]u8
		raw := fmt.bprintf(req_buf[:], "GET %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", path)
		res := raw_request(rs.port, raw)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "127.0.0.1")
		raw = fmt.bprintf(
			req_buf[:],
			"GET %s HTTP/1.1\r\nHost: x\r\nX-Forwarded-For: 8.8.8.8\r\nConnection: close\r\n\r\n",
			path,
		)
		res = raw_request(rs.port, raw)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "8.8.8.8")
	}
}

@(private = "file")
blk_forbidden_call :: proc(c: ^Ctx(Blk_Safe_State)) -> Res {
	kind := param(c, "kind") or_return
	switch kind {
	case "send_file":
		return send_file(c, "/ono/definitely/missing/file.txt")
	case "stream_begin":
		if !stream_begin(c, 200, "text/plain") {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	case "write":
		n, werr := write(c, transmute([]u8)string("x"))
		if n == 0 && werr != .None {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	case "write_str":
		n, werr := write_str(c, "x")
		if n == 0 && werr != .None {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	case "end":
		if !end(c) {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	case "streamed":
		return streamed()
	case "defer_reply":
		if _, ok := defer_reply(c, 1); !ok {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	case "late_run":
		if !late_run(Late(Blk_Safe_State){}, blk_safe_noop) {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	case "late_run_after":
		if !late_run_after(Late(Blk_Safe_State){}, 1, blk_safe_noop) {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	case "loop_state":
		if loop_state(c, 0) == nil {
			return text(200, "failed")
		}
		return text(200, "succeeded")
	}
	return text(400, "unknown")
}

@(test)
test_blocking_forbidden_calls_are_safe :: proc(t: ^testing.T) {
	app := app_init(Blk_Safe_State, Blk_Safe_State{})
	defer app_destroy(&app)
	use(&app, blocking(blk_safe_pass))
	get(&app, "/call/:kind", blk_forbidden_call)
	if !static_dir(&app, "/files", "/tmp") {
		testing.expect(t, false, "static_dir failed")
		return
	}
	client, err := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	Case :: struct {
		path:   string,
		status: int,
		body:   string,
	}
	cases := [?]Case{
		{"/call/send_file", 500, "send_file is not available in a blocking handler"},
		{"/call/stream_begin", 200, "failed"},
		{"/call/write", 200, "failed"},
		{"/call/write_str", 200, "failed"},
		{"/call/end", 200, "failed"},
		{"/call/streamed", 500, "stream not supported in a blocking handler"},
		{"/call/defer_reply", 200, "failed"},
		{"/call/late_run", 200, "failed"},
		{"/call/late_run_after", 200, "failed"},
		{"/call/loop_state", 200, "failed"},
		{"/files/nope.txt", 500, "send_file is not available in a blocking handler"},
	}
	for tc in cases {
		a := test_send(client, "GET", tc.path)
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expectf(t, a.status == tc.status, "%s status %d != %d", tc.path, a.status, tc.status)
		testing.expectf(t, string(a.body) == tc.body, "%s body %q != %q", tc.path, string(a.body), tc.body)
	}
}

@(private = "file")
Blk_Order_State :: struct {}

@(private = "file")
blk_order_pass :: proc(c: ^Ctx(Blk_Order_State)) -> Res {
	return next(c)
}

@(private = "file")
blk_order_ok :: proc(c: ^Ctx(Blk_Order_State)) -> Res {
	_ = c
	return text(200, "ok")
}

@(private = "file")
blk_order_sink :: proc(lines: []u8) {
	_ = lines
}

@(private = "file")
blk_order_key :: proc(r: ^Request) -> string {
	_ = r
	return "test"
}

@(private = "file")
blk_order_bad :: proc(t: ^testing.T, name: string, add: proc(a: ^App(Blk_Order_State))) {
	app := app_init(Blk_Order_State, Blk_Order_State{})
	defer app_destroy(&app)
	add(&app)
	get(&app, "/x", blk_order_ok)
	msg := app_error(&app)
	testing.expectf(t, strings.contains(msg, name), "%s missing from %q", name, msg)
	testing.expectf(t, strings.contains(msg, "before"), "message lacks before: %q", msg)
	testing.expectf(t, strings.contains(msg, "blocking"), "message lacks blocking: %q", msg)
	_, err := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, .Invalid)
	msg = app_error(&app)
	testing.expectf(t, strings.contains(msg, name), "after start %s missing from %q", name, msg)
}

@(private = "file")
blk_order_add_cache :: proc(a: ^App(Blk_Order_State)) {
	use(a, blocking(blk_order_pass), middleware.Cache{})
}

@(private = "file")
blk_order_add_metrics :: proc(a: ^App(Blk_Order_State)) {
	use(a, blocking(blk_order_pass), middleware.Metrics{})
}

@(private = "file")
blk_order_add_request_id :: proc(a: ^App(Blk_Order_State)) {
	use(a, blocking(blk_order_pass), middleware.Request_Id{})
}

@(private = "file")
blk_order_add_idempotency :: proc(a: ^App(Blk_Order_State)) {
	use(a, blocking(blk_order_pass), middleware.Idempotency{})
}

@(private = "file")
blk_order_add_timeout :: proc(a: ^App(Blk_Order_State)) {
	use(a, blocking(blk_order_pass), middleware.Timeout{})
}

@(test)
test_blocking_middleware_that_needs_loop_after_is_app_error :: proc(t: ^testing.T) {
	blk_order_bad(t, "cache", blk_order_add_cache)
	blk_order_bad(t, "metrics", blk_order_add_metrics)
	blk_order_bad(t, "request_id", blk_order_add_request_id)
	blk_order_bad(t, "idempotency", blk_order_add_idempotency)
	blk_order_bad(t, "timeout", blk_order_add_timeout)
}

@(test)
test_blocking_safe_middleware_after_is_allowed :: proc(t: ^testing.T) {
	app := app_init(Blk_Order_State, Blk_Order_State{})
	defer app_destroy(&app)
	use(
		&app,
		blocking(blk_order_pass),
		middleware.Access_Log{output = blk_order_sink},
		middleware.Compress{min_bytes = 1},
		middleware.Timing{},
		middleware.Rate{limit = 1000, key = blk_order_key},
	)
	get(&app, "/safe", blk_order_ok)
	testing.expect_value(t, app_error(&app), "")
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/safe")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "ok")
	_, has_time := test_header(&a, "Server-Timing")
	testing.expect(t, has_time, "timing header missing after blocking")
	_, has_rate := test_header(&a, "RateLimit-Remaining")
	testing.expect(t, has_rate, "rate header missing after blocking")
	vary, has_vary := test_header(&a, "Vary")
	testing.expect(t, has_vary && strings.contains(vary, "Accept-Encoding"), "compress vary missing")
}

@(test)
test_middleware_before_blocking_still_works :: proc(t: ^testing.T) {
	app := app_init(Blk_Order_State, Blk_Order_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{}, blocking(blk_order_pass))
	get(&app, "/x", blk_order_ok)
	testing.expect_value(t, app_error(&app), "")
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/x")
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "ok")
	a = test_send(client, "GET", "/x")
	testing.expect_value(t, a.status, 200)
	xcache, has_cache := test_header(&a, "X-Cache")
	testing.expect(t, has_cache && xcache == "HIT", "cache before blocking did not hit")
}
