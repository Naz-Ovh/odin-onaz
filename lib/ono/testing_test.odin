package ono

import "core:net"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:thread"
import "onaz:net/http/parse"
import "onaz:net/http/server"
import "onaz:net/loop"

// Client_Test_State is the app state of the test client tests.
Client_Test_State :: struct {
	resp: server.Response_Handle,
}

// ct_hello answers a fixed text.
@(private)
ct_hello :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	return text(200, "hello")
}

// ct_json answers a small JSON object.
@(private)
ct_json :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	return json(c, 200, struct {
		id: int,
		ok: bool,
	}{7, true})
}

// ct_param echoes a path parameter.
@(private)
ct_param :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	id := param(c, "id") or_return
	return text(200, id)
}

// ct_echo returns the request body unchanged.
@(private)
ct_echo :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	return bytes(200, "application/octet-stream", c.body)
}

// ct_query returns the raw query.
@(private)
ct_query :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	return text(200, c.query)
}

// ct_echo_header returns the X-Test request header.
@(private)
ct_echo_header :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	return text(200, req_header(c, "X-Test"))
}

// ct_wild returns the wildcard value.
@(private)
ct_wild :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	value := param(c, "path") or_return
	return text(200, value)
}

// ct_gone answers no content.
@(private)
ct_gone :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	_ = c
	return empty(204)
}

// ct_cookie sets and reads a cookie.
@(private)
ct_cookie_set :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	if !set_cookie(c, Cookie{name = "sid", value = "abc", path = "/"}) {
		return err(500, "cookie failed")
	}
	return text(200, "set")
}

// ct_cookie_get returns the sid cookie.
@(private)
ct_cookie_get :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	return text(200, cookie(c, "sid"))
}

// ct_cookie_clear clears the sid cookie.
@(private)
ct_cookie_clear :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	if !set_cookie(c, Cookie{name = "sid", value = "", max_age = -1}) {
		return err(500, "cookie failed")
	}
	return text(200, "clear")
}

// ct_stream writes a streamed answer in three pieces.
@(private)
ct_stream :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	if !stream_begin(c, 200, "text/plain") {
		return err(500, "begin failed")
	}
	if _, werr := write_str(c, "one "); werr != .None {
		return err(500, "write failed")
	}
	if _, werr := write_str(c, "two "); werr != .None {
		return err(500, "write failed")
	}
	if _, werr := write_str(c, "three"); werr != .None {
		return err(500, "write failed")
	}
	if !end(c) {
		return err(500, "end failed")
	}
	return streamed()
}

// ct_open starts a raw chunked answer and leaves it open.
@(private)
ct_open :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	h := c.raw_resp
	if !server.response_status(h, 200) {
		return err(500, "status failed")
	}
	if !server.response_header(h, "Content-Type", "text/plain") {
		return err(500, "header failed")
	}
	n, werr := server.response_write(h, transmute([]u8)string("one"))
	if werr != .None || n != 3 {
		return err(500, "write failed")
	}
	c.app.resp = h
	return streamed()
}

// ct_big answers a large body to exercise backpressure.
@(private)
ct_big :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	data, aerr := make([]u8, 200 * 1024, c.arena)
	if aerr != nil {
		return err(500, "out of memory")
	}
	for i in 0 ..< len(data) {
		data[i] = u8('a' + i % 26)
	}
	return bytes(200, "application/octet-stream", data)
}

// ct_purge answers a custom method.
@(private)
ct_purge :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	_ = c
	return text(200, "purged")
}

// ct_mw marks that a middleware ran and passes the request on.
@(private)
ct_mw :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	return next(c)
}

// Open_Step is what the timer of the open answer test writes next.
Open_Step :: struct {
	resp:   server.Response_Handle,
	text:   string,
	finish: bool,
}

// open_step_run writes one more piece of the open answer.
@(private)
open_step_run :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	_ = l
	st := cast(^Open_Step)tm.data
	_, werr := server.response_write(st.resp, transmute([]u8)st.text)
	if werr != .None {
		return
	}
	if st.finish {
		_ = server.response_end(st.resp)
	}
}

// ct_make_app builds the app of the test client tests.
@(private)
ct_make_app :: proc() -> App(Client_Test_State) {
	app := app_init(Client_Test_State, Client_Test_State{})
	get(&app, "/hello", ct_hello)
	get(&app, "/json", ct_json)
	get(&app, "/items/:id", ct_param)
	post(&app, "/echo", ct_echo)
	put(&app, "/put", ct_echo)
	patch(&app, "/patch", ct_echo)
	del(&app, "/gone", ct_gone)
	get(&app, "/query", ct_query)
	get(&app, "/header", ct_echo_header)
	get(&app, "/wild/*path", ct_wild)
	get(&app, "/stream", ct_stream)
	get(&app, "/open", ct_open)
	get(&app, "/big", ct_big)
	get(&app, "/cookie/set", ct_cookie_set)
	get(&app, "/cookie/get", ct_cookie_get)
	get(&app, "/cookie/clear", ct_cookie_clear)
	on(&app, {"PURGE"}, {"/purge"}, ct_purge)
	return app
}

@(test)
test_testing_basic_requests :: proc(t: ^testing.T) {
	app := ct_make_app()
	defer app_destroy(&app)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	defer test_end(client)

	a := test_send(client, "GET", "/hello")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "hello")
	ct, ok := test_header(&a, "content-type")
	testing.expect(t, ok)
	testing.expect(t, strings.contains(ct, "text/plain"))

	a = test_send(client, "GET", "/json")
	testing.expect_value(t, a.error, Test_Error.None)
	value: struct {
		id: int,
		ok: bool,
	}
	testing.expect(t, test_json(&a, &value))
	testing.expect_value(t, value.id, 7)
	testing.expect(t, value.ok)

	a = test_send(client, "GET", "/items/42?q=1")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "42")

	body := transmute([]u8)string("posted body")
	a = test_send(client, "POST", "/echo", body)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "posted body")

	a = test_send(client, "GET", "/query?a=1&b=two")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "a=1&b=two")

	header := []Header_Pair{{name = "X-Test", value = "abc"}}
	a = test_send(client, "GET", "/header", nil, header)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "abc")

	a = test_send(client, "DELETE", "/gone")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 204)
	testing.expect_value(t, len(a.body), 0)

	a = test_send(client, "PURGE", "/purge")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "purged")

	a = test_send(client, "GET", "/missing")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 404)

	bad := []Header_Pair{{name = "X-Bad", value = "a\r\nb"}}
	a = test_send(client, "GET", "/hello", nil, bad)
	testing.expect_value(t, a.error, Test_Error.Bad_Request)
}

@(test)
test_testing_cookies :: proc(t: ^testing.T) {
	app := ct_make_app()
	defer app_destroy(&app)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000, keep_cookies = true})
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	a := test_send(client, "GET", "/cookie/set")
	testing.expect_value(t, a.error, Test_Error.None)
	a = test_send(client, "GET", "/cookie/get")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "abc")
	a = test_send(client, "GET", "/cookie/clear")
	testing.expect_value(t, a.error, Test_Error.None)
	a = test_send(client, "GET", "/cookie/get")
	testing.expect_value(t, string(a.body), "")
	test_end(client)

	no_jar, err2 := test_client(&app, Test_Options{timeout_ms = 1000})
	testing.expect_value(t, err2, loop.Error.None)
	if err2 != .None {
		return
	}
	defer test_end(no_jar)
	a = test_send(no_jar, "GET", "/cookie/set")
	testing.expect_value(t, a.error, Test_Error.None)
	a = test_send(no_jar, "GET", "/cookie/get")
	testing.expect_value(t, string(a.body), "")
}

@(test)
test_testing_stream_and_big_body :: proc(t: ^testing.T) {
	app := ct_make_app()
	defer app_destroy(&app)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	defer test_end(client)

	a := test_send(client, "GET", "/stream")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "one two three")
	te, has_te := test_header(&a, "Transfer-Encoding")
	testing.expect(t, has_te)
	testing.expect(t, strings.contains(te, "chunked"))

	a = test_send(client, "GET", "/big")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, len(a.body), 200 * 1024)
	testing.expect_value(t, a.body[0], u8('a'))
	testing.expect_value(t, a.body[len(a.body) - 1], u8('a' + (len(a.body) - 1) % 26))
}

@(test)
test_testing_open_answer_steps :: proc(t: ^testing.T) {
	app := ct_make_app()
	defer app_destroy(&app)
	client, err := test_client(&app, Test_Options{timeout_ms = 20})
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	defer test_end(client)

	a := test_send(client, "GET", "/open")
	testing.expect_value(t, a.error, Test_Error.Timeout)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "one")

	step1 := Open_Step{resp = app.state.resp, text = "two"}
	timer1: loop.Timer
	timer1.run = open_step_run
	timer1.data = &step1
	testing.expect_value(t, loop.timer_start(&client.worker.server.lp, &timer1, 2), loop.Error.None)
	a = test_more(client)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "onetwo")

	step2 := Open_Step{resp = app.state.resp, text = "three", finish = true}
	timer2: loop.Timer
	timer2.run = open_step_run
	timer2.data = &step2
	testing.expect_value(t, loop.timer_start(&client.worker.server.lp, &timer2, 2), loop.Error.None)
	a = test_more(client)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "onetwothree")

	a = test_send(client, "GET", "/hello")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "hello")
}

@(test)
test_testing_timeout_is_clear :: proc(t: ^testing.T) {
	app := ct_make_app()
	defer app_destroy(&app)
	client, err := test_client(&app, Test_Options{timeout_ms = 10})
	testing.expect_value(t, err, loop.Error.None)
	if err != .None {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/open")
	testing.expect_value(t, a.error, Test_Error.Timeout)
	testing.expect(t, len(test_error_text(a.error)) > 0)
	a = test_more(client)
	testing.expect_value(t, a.error, Test_Error.Timeout)
}

// ct_raw_request builds the same HTTP/1.1 request as test_send, for the real port comparison.
@(private)
ct_raw_request :: proc(method, target, body: string, header_name := "", header_value := "") -> string {
	b := strings.builder_make(context.allocator)
	strings.write_string(&b, method)
	strings.write_string(&b, " ")
	strings.write_string(&b, target)
	strings.write_string(&b, " HTTP/1.1\r\nHost: localhost\r\n")
	if len(header_name) > 0 {
		strings.write_string(&b, header_name)
		strings.write_string(&b, ": ")
		strings.write_string(&b, header_value)
		strings.write_string(&b, "\r\n")
	}
	if len(body) > 0 {
		buf: [24]u8
		text := strconv.write_int(buf[:], i64(len(body)), 10)
		strings.write_string(&b, "Content-Length: ")
		strings.write_string(&b, text)
		strings.write_string(&b, "\r\n")
	}
	strings.write_string(&b, "\r\n")
	strings.write_string(&b, body)
	return strings.to_string(b)
}

// ct_real_header_count counts the headers of res without Date.
@(private)
ct_real_header_count :: proc(headers: [32]parse.Header, count: int) -> int {
	n := 0
	for i in 0 ..< count {
		if !eq_ci_ascii(headers[i].name, "Date") {
			n += 1
		}
	}
	return n
}

@(test)
test_testing_matches_real_port_for_twenty_requests :: proc(t: ^testing.T) {
	app := ct_make_app()
	defer app_destroy(&app)
	rs, serr := start(&app, "127.0.0.1", 0)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)
	client, cerr := test_client(&app, Test_Options{timeout_ms = 2000})
	testing.expect_value(t, cerr, loop.Error.None)
	if cerr != .None {
		return
	}
	defer test_end(client)

	Cases :: struct {
		method, target, body: string,
		header_name: string,
		header_value: string,
	}
	cases := [?]Cases{
		{"GET", "/hello", "", "", ""},
		{"GET", "/hello?x=1", "", "", ""},
		{"GET", "/items/42", "", "", ""},
		{"GET", "/items/43?detail=1", "", "", ""},
		{"POST", "/echo", "hello body", "", ""},
		{"POST", "/echo", "{\"a\":1}", "", ""},
		{"PUT", "/put", "u", "", ""},
		{"PATCH", "/patch", "p", "", ""},
		{"DELETE", "/gone", "", "", ""},
		{"GET", "/wild/a/b/c", "", "", ""},
		{"GET", "/missing", "", "", ""},
		{"OPTIONS", "/hello", "", "", ""},
		{"GET", "/json", "", "", ""},
		{"GET", "/query?a=1&b=two", "", "", ""},
		{"GET", "/header", "", "X-Test", "abc"},
		{"POST", "/echo", "", "", ""},
		{"GET", "/stream", "", "", ""},
		{"GET", "/cookie/set", "", "", ""},
		{"GET", "/items/0", "", "", ""},
		{"GET", "/wild/x", "", "", ""},
	}
	for item in cases {
		body_slice: []u8 = nil
		if len(item.body) > 0 {
			body_slice = transmute([]u8)item.body
		}
		headers: []Header_Pair = nil
		if len(item.header_name) > 0 {
			headers = []Header_Pair{{name = item.header_name, value = item.header_value}}
		}
		a := test_send(client, item.method, item.target, body_slice, headers)
		testing.expect_value(t, a.error, Test_Error.None)
		raw := ct_raw_request(item.method, item.target, item.body, item.header_name, item.header_value)
		real := raw_request(rs.port, raw)
		if !testing.expectf(t, real.ok, "real port failed for %s %s", item.method, item.target) {
			delete(raw)
			continue
		}
		testing.expect_value(t, a.status, real.status)
		testing.expect_value(t, string(a.body), string(real.body[:real.body_len]))
		line: parse.Response_Line
		real_headers: [32]parse.Header
		_, hstatus := parse.parse_response(real.head[:real.head_len], &line, real_headers[:])
		if testing.expect_value(t, hstatus, parse.Status.Complete) {
			want_count := ct_real_header_count(real_headers, line.header_count)
			got_count := 0
			for h in a.headers {
				if !eq_ci_ascii(h.name, "Date") {
					got_count += 1
				}
			}
			testing.expect_value(t, got_count, want_count)
			for i in 0 ..< line.header_count {
				h := real_headers[i]
				if eq_ci_ascii(h.name, "Date") {
					continue
				}
				got, has := test_header(&a, h.name)
				testing.expect(t, has)
				testing.expect_value(t, got, h.value)
			}
		}
		delete(raw)
	}
}

// CT_Thread_Job is one thread of the parallel test client test.
CT_Thread_Job :: struct {
	app:    ^App(Client_Test_State),
	ok:     bool,
	status: int,
}

@(private)
ct_thread_main :: proc(data: rawptr) {
	job := cast(^CT_Thread_Job)data
	client, err := test_client(job.app, Test_Options{timeout_ms = 1000})
	if err != .None {
		return
	}
	defer test_end(client)
	for _ in 0 ..< 20 {
		a := test_send(client, "GET", "/hello")
		if a.error != .None || string(a.body) != "hello" {
			return
		}
		job.status = a.status
	}
	job.ok = true
}

@(test)
test_testing_parallel_threads :: proc(t: ^testing.T) {
	app := ct_make_app()
	defer app_destroy(&app)
	jobs: [2]CT_Thread_Job
	threads: [2]^thread.Thread
	for i in 0 ..< 2 {
		jobs[i].app = &app
		threads[i] = thread.create_and_start_with_data(&jobs[i], ct_thread_main)
	}
	for i in 0 ..< 2 {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
	}
	for i in 0 ..< 2 {
		testing.expect(t, jobs[i].ok)
		testing.expect_value(t, jobs[i].status, 200)
	}
}

// ct_address answers the address that the app sees for the client.
@(private)
ct_address :: proc(c: ^Ctx(Client_Test_State)) -> Res {
	address, ok := client_address(c)
	if !ok {
		return text(200, "unknown")
	}
	return text(200, net.address_to_string(address, c.arena))
}

@(test)
test_testing_client_address_from_a_header :: proc(t: ^testing.T) {
	app := app_init(Client_Test_State, Client_Test_State{}, App_Options{trusted_proxies = []string{"unix", "127.0.0.1"}})
	defer app_destroy(&app)
	get(&app, "/address", ct_address)
	client, err := test_client(&app)
	if !testing.expect_value(t, err, loop.Error.None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/address", nil, []Header_Pair{{name = "X-Forwarded-For", value = "203.0.113.7"}})
	testing.expect_value(t, string(a.body), "203.0.113.7")
	b := test_send(client, "GET", "/address", nil, []Header_Pair{{name = "X-Forwarded-For", value = "2001:db8::9"}})
	testing.expect_value(t, string(b.body), "2001:db8::9")
}
