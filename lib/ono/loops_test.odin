package ono

import "onaz:ono/middleware"
import "core:strings"
import "core:sync"
import "core:testing"
import loop "onaz:net/loop"

@(private)
Mwl_Capture :: struct {
	lock: sync.Mutex,
	data: [dynamic]u8,
}

@(private)
mwl_capture: Mwl_Capture

@(private)
mwl_capture_write :: proc(lines: []u8) {
	sync.mutex_guard(&mwl_capture.lock)
	_, _ = append(&mwl_capture.data, ..lines)
}

@(private)
mwl_capture_reset :: proc() {
	sync.mutex_guard(&mwl_capture.lock)
	clear(&mwl_capture.data)
}

@(private)
mwl_capture_text :: proc() -> string {
	sync.mutex_guard(&mwl_capture.lock)
	return string(mwl_capture.data[:])
}

@(private)
mwl_capture_free :: proc() {
	sync.mutex_guard(&mwl_capture.lock)
	delete(mwl_capture.data)
	mwl_capture.data = nil
}

@(private)
mwl_id_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, middleware.request_id(c))
}

@(private)
mwl_hex_id :: proc(s: string) -> bool {
	if len(s) != 32 {
		return false
	}
	for ch in transmute([]u8)s {
		switch ch {
		case '0' ..= '9', 'a' ..= 'f':
		case:
			return false
		}
	}
	return true
}

@(test)
test_middleware_two_started_servers_and_stop_one :: proc(t: ^testing.T) {
	mwl_capture_reset()
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Access_Log{
		format = .Text,
		fields = {.Method, .Path, .Status},
		output = mwl_capture_write,
	}, middleware.Request_Id{}, middleware.Metrics{})
	get(&app, "/a", mwl_id_handler)
	get(&app, "/b", mwl_id_handler)
	rs1, err1 := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err1, loop.Error.None)
	if err1 != .None {
		return
	}
	rs2, err2 := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err2, loop.Error.None)
	if err2 != .None {
		stop(&rs1)
		return
	}
	seen := make(map[string]bool)
	defer {
		for key in seen {
			delete(key)
		}
		delete(seen)
	}
	add_id := proc(t: ^testing.T, res: ^Test_Response, seen: ^map[string]bool) -> bool {
		id := string(res.body[:res.body_len])
		if !testing.expectf(t, mwl_hex_id(id), "id %q", id) {
			return false
		}
		header, has := resp_header(res, "X-Request-Id")
		testing.expect(t, has && header == id, "request id header")
		if id in seen^ {
			testing.expectf(t, false, "duplicate request id %q", id)
			return false
		}
		key, _ := strings.clone(id)
		seen^[key] = true
		return true
	}
	for _ in 0 ..< 3 {
		res := core_get(rs1.port, "/a")
		expect_ok(t, &res, 200, string(res.body[:res.body_len]))
		_ = add_id(t, &res, &seen)
	}
	for _ in 0 ..< 2 {
		res := core_get(rs2.port, "/b")
		testing.expect_value(t, res.status, 200)
		_ = add_id(t, &res, &seen)
	}
	stop(&rs1)
	res := core_get(rs2.port, "/metrics")
	testing.expect_value(t, res.status, 200)
	body := string(res.body[:res.body_len])
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="/a",status="200"} 3`), "stopped server total kept")
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="/b",status="200"} 2`), "running server total")
	for _ in 0 ..< 2 {
		res = core_get(rs2.port, "/b")
		testing.expect_value(t, res.status, 200)
		_ = add_id(t, &res, &seen)
	}
	res = core_get(rs2.port, "/metrics")
	testing.expect_value(t, res.status, 200)
	body = string(res.body[:res.body_len])
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="/a",status="200"} 3`), "stopped server stays in totals")
	testing.expect(t, met_contains(body, `http_requests_total{method="GET",route="/b",status="200"} 4`), "running server continues")
	testing.expect(t, met_contains(body, `http_request_duration_seconds_count{route="/a"} 3`), "histogram kept")
	testing.expect(t, met_contains(body, `http_request_duration_seconds_count{route="/b"} 4`), "histogram continued")
	testing.expect(t, met_contains(body, `http_response_body_bytes_total{route="/a"} 96`), "body bytes kept")
	testing.expect(t, met_contains(body, `http_response_body_bytes_total{route="/b"} 128`), "body bytes continued")
	stop(&rs2)
	text := mwl_capture_text()
	defer mwl_capture_free()
	testing.expect_value(t, strings.count(text, "\n"), 9)
	testing.expect_value(t, strings.count(text, "path=/a status=200"), 3)
	testing.expect_value(t, strings.count(text, "path=/b status=200"), 4)
	testing.expect_value(t, strings.count(text, "path=/metrics status=200"), 2)
}

@(private)
mwl_inner_id :: proc(c: ^Ctx(Inner_State)) -> Res {
	return text(200, middleware.request_id(c))
}

// The middleware of a mounted app keeps its state on the loops of the outer app, next to the state of
// the outer middleware, and counts the full route patterns.
@(test)
test_middleware_state_in_mounted_apps :: proc(t: ^testing.T) {
	inner := app_init(Inner_State, Inner_State{name = "in"})
	defer app_destroy(&inner)
	use(&inner, middleware.Metrics{buckets = []f64{1}}, middleware.Request_Id{header = "X-Inner"})
	get(&inner, "/x", mwl_inner_id)
	outer := app_init(Outer_State, Outer_State{name = "out"})
	defer app_destroy(&outer)
	use(&outer, middleware.Request_Id{header = "X-Outer"}, middleware.Metrics{name_prefix = "outer_", buckets = []f64{1}})
	get(&outer, "/first", mt_outer_ok)
	testing.expect(t, mount(&outer, "/a", &inner), "first mount")
	testing.expect(t, mount(&outer, "/b", &inner), "second mount")
	for round in 0 ..< 2 {
		rs, err := start(&outer, "127.0.0.1", 0, 1)
		testing.expectf(t, err == .None, "start: %v (%s)", err, app_error(&outer))
		if err != .None {
			return
		}
		res := mt_ask(rs.port, "GET", "/a/x")
		in_id, _ := resp_header(&res, "X-Inner")
		out_id, _ := resp_header(&res, "X-Outer")
		testing.expect(t, mwl_hex_id(in_id) && mwl_hex_id(out_id) && in_id != out_id, "both request IDs")
		testing.expect_value(t, string(res.body[:res.body_len]), in_id)
		mt_expect(t, rs.port, "GET", "/first", 200, "outer:out")
		_ = mt_ask(rs.port, "GET", "/b/x")
		for path in ([2]string{"/a/metrics", "/metrics"}) {
			got := mt_ask(rs.port, "GET", path)
			page := string(got.body[:got.body_len])
			testing.expectf(t, strings.contains(page, `route="/a/x"`) && strings.contains(page, `route="/b/x"`), "round %d %s: %s", round, path, page)
			testing.expect(t, strings.contains(page, `route="/first"`) == (path == "/metrics"), "only the outer middleware sees /first")
		}
		stop(&rs)
	}
}
