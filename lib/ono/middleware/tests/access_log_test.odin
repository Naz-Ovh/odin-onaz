package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import njson "onaz:encoding/njson"
import loop "onaz:net/loop"

@(private)
Access_Capture :: struct {
	lock: sync.Mutex,
	data: [dynamic]u8,
}

@(private)
acap_append :: proc(cap: ^Access_Capture, lines: []u8) {
	sync.mutex_guard(&cap.lock)
	_, _ = append(&cap.data, ..lines)
}

@(private)
acap_reset :: proc(cap: ^Access_Capture) {
	sync.mutex_guard(&cap.lock)
	clear(&cap.data)
}

@(private)
acap_text :: proc(cap: ^Access_Capture) -> string {
	sync.mutex_guard(&cap.lock)
	return string(cap.data[:])
}

@(private)
acap_free :: proc(cap: ^Access_Capture) {
	sync.mutex_guard(&cap.lock)
	delete(cap.data)
	cap.data = nil
}

@(private)
acap_a: Access_Capture
@(private)
acap_b: Access_Capture
@(private)
acap_c: Access_Capture
@(private)
acap_d: Access_Capture
@(private)
acap_e: Access_Capture

@(private)
acap_a_write :: proc(lines: []u8) { acap_append(&acap_a, lines) }
@(private)
acap_b_write :: proc(lines: []u8) { acap_append(&acap_b, lines) }
@(private)
acap_c_write :: proc(lines: []u8) { acap_append(&acap_c, lines) }
@(private)
acap_d_write :: proc(lines: []u8) { acap_append(&acap_d, lines) }
@(private)
acap_e_write :: proc(lines: []u8) { acap_append(&acap_e, lines) }

@(private)
ac_log_error :: proc(c: ^ono.Ctx(Test_State), e: ono.Http_Error) -> ono.Res {
	_ = c
	_ = e
	return ono.text(418, "teapot")
}

@(private)
ac_log_slow :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	time.sleep(8 * time.Millisecond)
	return ono.text(200, "slow")
}

@(private)
ac_log_ok :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.text(200, "hi")
}

@(private)
ac_log_fail :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.err(500, "boom")
}

@(private)
ac_skip_path :: proc(r: ^ono.Request) -> bool {
	return r.path == "/skip"
}

@(private)
ac_line_count :: proc(text: string) -> int {
	n := 0
	for ch in transmute([]u8)text {
		if ch == '\n' {
			n += 1
		}
	}
	return n
}

@(test)
test_access_log_middleware_json_final_status :: proc(t: ^testing.T) {
	acap_reset(&acap_a)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.on_error(&app, ac_log_error)
	ono.use(&app, middleware.Access_Log{
		format = .Json,
		fields = {.Time, .Method, .Path, .Query, .Status, .Bytes, .Duration, .Address, .Route, .User_Agent},
		output = acap_a_write,
	})
	ono.get(&app, "/ok", ac_log_ok)
	ono.get(&app, "/fail", ac_log_fail)
	rs, serr := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/ok?x=1", "User-Agent: a\"b\\c\r\n")
	expect_ok(t, &res, 200, "hi")
	res = core_get(rs.port, "/fail")
	expect_ok(t, &res, 418, "teapot")
	ono.stop(&rs)
	text := acap_text(&acap_a)
	defer acap_free(&acap_a)
	testing.expect_value(t, ac_line_count(text), 2)
	pos := 0
	found_ok, found_fail := false, false
	for pos < len(text) {
		end := pos
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		if end >= len(text) {
			break
		}
		doc, perr := njson.parse(text[pos:end])
		if testing.expectf(t, perr.code == .None, "access log line is not JSON: %v", perr) {
			path_id, _ := njson.object_get(&doc, doc.root, "path")
			path, _ := njson.node_as_string(&doc, path_id)
			status_id, _ := njson.object_get(&doc, doc.root, "status")
			status, _ := njson.node_as_i64(&doc, status_id)
			bytes_id, _ := njson.object_get(&doc, doc.root, "bytes")
			bytes, _ := njson.node_as_i64(&doc, bytes_id)
			if path == "/ok" {
				found_ok = true
				query_id, _ := njson.object_get(&doc, doc.root, "query")
				query, _ := njson.node_as_string(&doc, query_id)
				ua_id, _ := njson.object_get(&doc, doc.root, "user_agent")
				ua, _ := njson.node_as_string(&doc, ua_id)
				testing.expect_value(t, status, i64(200))
				testing.expect_value(t, bytes, i64(2))
				testing.expect_value(t, query, "x=1")
				testing.expect_value(t, ua, "a\"b\\c")
				addr_id, _ := njson.object_get(&doc, doc.root, "address")
				addr, _ := njson.node_as_string(&doc, addr_id)
				testing.expect(t, len(addr) > 0 && addr != "", "client address is logged")
			}
			if path == "/fail" {
				found_fail = true
				testing.expect_value(t, status, i64(418))
				testing.expect_value(t, bytes, i64(6))
				route_id, _ := njson.object_get(&doc, doc.root, "route")
				route, _ := njson.node_as_string(&doc, route_id)
				testing.expect_value(t, route, "/fail")
			}
			time_id, _ := njson.object_get(&doc, doc.root, "time")
			time_text, _ := njson.node_as_string(&doc, time_id)
			testing.expect(t, len(time_text) >= 20, "time is RFC 3339")
			njson.document_destroy(&doc)
		}
		pos = end + 1
	}
	testing.expect(t, found_ok && found_fail, "both access log lines")
}

@(test)
test_access_log_middleware_filters_and_skip :: proc(t: ^testing.T) {
	acap_reset(&acap_b)
	acap_reset(&acap_c)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Access_Log{
		format = .Text,
		fields = {.Method, .Path, .Status},
		only_failed = true,
		output = acap_b_write,
	})
	ono.get(&app, "/ok", ac_log_ok)
	ono.get(&app, "/bad", ac_log_fail)
	rs, serr := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/ok")
	expect_ok(t, &res, 200, "hi")
	res = core_get(rs.port, "/bad")
	expect_ok(t, &res, 500, "boom")
	ono.stop(&rs)
	text := acap_text(&acap_b)
	defer acap_free(&acap_b)
	testing.expect(t, strings.contains(text, "path=/bad status=500"), "failed request is logged")
	testing.expect(t, !strings.contains(text, "path=/ok"), "success is left out")
	testing.expect_value(t, ac_line_count(text), 1)

	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Access_Log{
		format = .Text,
		fields = {.Path, .Status},
		only_slow_ms = 5,
		output = acap_c_write,
		skip = ac_skip_path,
	})
	ono.get(&app2, "/fast", ac_log_ok)
	ono.get(&app2, "/slow", ac_log_slow)
	ono.get(&app2, "/skip", ac_log_ok)
	rs2, serr2 := ono.start(&app2, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr2, loop.Error.None)
	if serr2 != .None {
		return
	}
	res = core_get(rs2.port, "/fast")
	expect_ok(t, &res, 200, "hi")
	res = core_get(rs2.port, "/slow")
	expect_ok(t, &res, 200, "slow")
	res = core_get(rs2.port, "/skip")
	expect_ok(t, &res, 200, "hi")
	ono.stop(&rs2)
	text = acap_text(&acap_c)
	defer acap_free(&acap_c)
	testing.expect(t, strings.contains(text, "path=/slow"), "slow request is logged")
	testing.expect(t, !strings.contains(text, "path=/fast"), "fast request is left out")
	testing.expect(t, !strings.contains(text, "path=/skip"), "skipped request is left out")
}

@(private)
Ac_Client :: struct {
	port:  int,
	id:    int,
	count: int,
	fail:  int,
}

@(private)
ac_client_run :: proc(data: rawptr) {
	c := cast(^Ac_Client)data
	for i in 0 ..< c.count {
		path := "/x" if (i + c.id) % 2 == 0 else "/y"
		req := strings.concatenate({"GET ", path, " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"})
		res := raw_request(c.port, req)
		delete(req)
		if !res.ok || res.status != 200 {
			c.fail += 1
		}
	}
}

@(test)
test_access_log_middleware_two_loops_exact :: proc(t: ^testing.T) {
	acap_reset(&acap_d)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Access_Log{
		format = .Text,
		fields = {.Method, .Path, .Status},
		output = acap_d_write,
	})
	ono.get(&app, "/x", ac_log_ok)
	ono.get(&app, "/y", ac_log_ok)
	rs, serr := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	clients: [4]Ac_Client
	threads: [4]^thread.Thread
	for i in 0 ..< 4 {
		clients[i] = Ac_Client{port = rs.port, id = i, count = 50}
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&clients[i], ac_client_run)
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
	ono.stop(&rs)
	text := acap_text(&acap_d)
	defer acap_free(&acap_d)
	testing.expect_value(t, ac_line_count(text), 200)
	testing.expect_value(t, strings.count(text, "path=/x"), 100)
	testing.expect_value(t, strings.count(text, "path=/y"), 100)
}

@(private = "file")
gone_entered, gone_closed: sync.Sema

// ac_log_wait_gone answers only after the client has closed its connection.
@(private = "file")
ac_log_wait_gone :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	sync.sema_post(&gone_entered)
	_ = sync.sema_wait_with_timeout(&gone_closed, 2 * time.Second)
	return ono.text(200, "hi")
}

@(test)
test_access_log_has_the_address_of_a_client_that_is_gone :: proc(t: ^testing.T) {
	acap_reset(&acap_e)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Access_Log{fields = {.Path, .Address}, output = acap_e_write})
	ono.get(&app, "/gone", ac_log_wait_gone)
	rs, serr := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	sock, derr := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = rs.port})
	testing.expect_value(t, derr, nil)
	if derr == nil {
		_, werr := net.send_tcp(sock, transmute([]u8)string("GET /gone HTTP/1.1\r\nHost: x\r\n\r\n"))
		testing.expect(t, werr == nil, "the request was sent")
		testing.expect(t, sync.sema_wait_with_timeout(&gone_entered, 2 * time.Second), "the handler runs")
		// Without lingering the close is a reset, and the server cannot ask for the address any more.
		testing.expect(t, net.set_option(sock, .Linger, time.Duration(0)) == nil, "no lingering")
		net.close(sock)
		time.sleep(5 * time.Millisecond)
		sync.sema_post(&gone_closed)
	}
	ono.stop(&rs)
	defer acap_free(&acap_e)
	text := acap_text(&acap_e)
	testing.expectf(t, strings.contains(text, "address=127.0.0.1"), "log line %q", text)
}
