package server

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

// A value of 1 s arms two ticks, so it fires 4 to 8 seconds after the last read.
@(private = "file")
TIMEOUT_SECONDS :: 1

// Longer than the slowest firing of the timer.
@(private = "file")
PAST_TIMEOUT :: 9 * time.Second

@(private = "file")
Answer :: enum {
	On_Last,
	Never,
	Half,
	Early,
}

@(private = "file")
Body_Log :: struct {
	answer:   Answer,
	aborted:  int,
	complete: sync.Sema,
	handle:   Response_Handle,
	count:    int,
	counted:  sync.Sema,
	ts:       Test_Server,
}

@(private = "file")
body_request :: proc (srv: ^Server, req: ^Request) {
	_ = srv
	log := cast(^Body_Log)req.user_data
	switch log.answer {
	case .On_Last, .Never:
	case .Half:
		_, _ = response_write(req.resp, transmute([]u8)string("part"))
	case .Early:
		_ = response_send(req.resp, 200, nil)
	}
}

@(private = "file")
body_data :: proc (srv: ^Server, req: ^Request, data: []u8, last: bool) {
	_, _ = srv, data
	log := cast(^Body_Log)req.user_data
	if !last {
		return
	}
	switch log.answer {
	case .On_Last:
		_ = response_send(req.resp, 200, nil)
	case .Never:
		log.handle = req.resp
		sync.sema_post(&log.complete)
	case .Half, .Early:
	}
}

@(private = "file")
body_aborted :: proc (srv: ^Server, req: ^Request) {
	_ = srv
	log := cast(^Body_Log)req.user_data
	// Seq_cst: the test thread reads the counter.
	sync.atomic_add(&log.aborted, 1)
}

@(private = "file")
start_body :: proc (t: ^testing.T, log: ^Body_Log, c: ^Test_Client, request: string, seconds := TIMEOUT_SECONDS) -> bool {
	handler := Handler{user_data = log, on_request = body_request, on_body = body_data, on_aborted = body_aborted}
	if !start_server(t, &log.ts, Server_Options{handler = handler, body_timeout_seconds = seconds}) {
		return false
	}
	client, ok := client_dial(t, log.ts.port)
	if !ok {
		stop_server(&log.ts)
		return false
	}
	c^ = client
	client_set_timeout(c, 12 * time.Second)
	testing.expect(t, client_send_str(c, request))
	return true
}

@(private = "file")
stop_body :: proc (log: ^Body_Log, c: ^Test_Client) {
	client_close(c)
	stop_server(&log.ts)
}

@(private = "file")
count_job :: proc (l: ^loop.Loop, data: rawptr) {
	_ = l
	log := cast(^Body_Log)data
	log.count = server_connection_count(&log.ts.srv)
	sync.sema_post(&log.counted)
}

// expect_released checks that the server dropped a connection the client still holds open.
@(private = "file")
expect_released :: proc (t: ^testing.T, log: ^Body_Log, loc := #caller_location) {
	testing.expect(t, loop.loop_defer(server_loop(&log.ts.srv), count_job, log) == .None, loc = loc)
	testing.expect(t, sync.sema_wait_with_timeout(&log.counted, 2 * time.Second), loc = loc)
	testing.expect_value(t, log.count, 0, loc = loc)
}

// read_to_end returns everything up to an orderly end of stream.
@(private = "file")
read_to_end :: proc (t: ^testing.T, c: ^Test_Client, out: []u8, loc := #caller_location) -> string {
	n := copy(out, c.buf[c.pos:c.end])
	c.pos = c.end
	for n < len(out) {
		got, err := net.recv_tcp(c.sock, out[n:])
		if got <= 0 || err != nil {
			testing.expectf(t, got == 0 && err == nil, "connection not closed: %v", err, loc = loc)
			break
		}
		n += got
	}
	return string(out[:n])
}

@(private = "file")
expect_408 :: proc (t: ^testing.T, log: ^Body_Log, c: ^Test_Client, loc := #caller_location) {
	out: [1024]u8
	answer := read_to_end(t, c, out[:], loc)
	testing.expectf(t, strings.has_prefix(answer, "HTTP/1.1 408 "), "answer: %q", answer, loc = loc)
	testing.expect_value(t, strings.count(answer, "HTTP/1.1 "), 1, loc = loc)
	expect_released(t, log, loc)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 1, loc = loc)
}

@(private = "file")
LENGTH_HEAD :: "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n\r\n"

@(private = "file")
CHUNKED_HEAD :: "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"

@(private = "file")
stalled :: proc (t: ^testing.T, request: string) {
	log: Body_Log
	c: Test_Client
	if !start_body(t, &log, &c, request) {
		return
	}
	defer stop_body(&log, &c)
	expect_408(t, &log, &c)
}

@(test)
test_body_timeout_content_length :: proc (t: ^testing.T) {
	stalled(t, LENGTH_HEAD + "0123456789")
}

@(test)
test_body_timeout_chunked :: proc (t: ^testing.T) {
	stalled(t, CHUNKED_HEAD + "a\r\n01234")
}

@(test)
test_body_timeout_after_head :: proc (t: ^testing.T) {
	stalled(t, LENGTH_HEAD)
}

@(test)
test_body_timeout_after_continue :: proc (t: ^testing.T) {
	log: Body_Log
	c: Test_Client
	head := "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 10\r\nExpect: 100-continue\r\n\r\n"
	if !start_body(t, &log, &c, head) {
		return
	}
	defer stop_body(&log, &c)
	interim: [128]u8
	n, ok := client_read_head(&c, interim[:])
	testing.expect(t, ok && strings.has_prefix(string(interim[:n]), "HTTP/1.1 100 "))
	expect_408(t, &log, &c)
}

// The second request starts from buffered pipelined input once the first is answered.
@(test)
test_body_timeout_pipelined :: proc (t: ^testing.T) {
	log: Body_Log
	log.answer = .Never
	c: Test_Client
	first := "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\nhi"
	request := strings.concatenate({first, LENGTH_HEAD, "0123"})
	defer delete(request)
	if !start_body(t, &log, &c, request) {
		return
	}
	defer stop_body(&log, &c)
	testing.expect(t, sync.sema_wait_with_timeout(&log.complete, 2 * time.Second))
	testing.expect(t, loop.loop_defer(server_loop(&log.ts.srv), late_answer, &log) == .None)
	body: [64]u8
	status, _, ok := client_read_response(&c, body[:])
	testing.expect(t, ok && status == 200)
	expect_408(t, &log, &c)
}

@(private = "file")
late_answer :: proc (l: ^loop.Loop, data: rawptr) {
	_ = l
	log := cast(^Body_Log)data
	_ = response_send(log.handle, 200, nil)
}

// Every gap is short, but the whole upload outlasts the slowest firing of the timer.
@(test)
test_body_timeout_slow_upload :: proc (t: ^testing.T) {
	log: Body_Log
	c: Test_Client
	if !start_body(t, &log, &c, "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\n\r\n") {
		return
	}
	defer stop_body(&log, &c)
	for _ in 0 ..< 6 {
		time.sleep(PAST_TIMEOUT / 6)
		testing.expect(t, client_send_str(&c, "x"))
	}
	body: [64]u8
	status, _, ok := client_read_response(&c, body[:])
	testing.expect(t, ok && status == 200)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 0)
}

// The body arrives in two reads, so the timer is armed and must then be cancelled.
@(test)
test_body_timeout_late_answer :: proc (t: ^testing.T) {
	log: Body_Log
	log.answer = .Never
	c: Test_Client
	if !start_body(t, &log, &c, "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhe") {
		return
	}
	defer stop_body(&log, &c)
	time.sleep(50 * time.Millisecond)
	testing.expect(t, client_send_str(&c, "llo"))
	testing.expect(t, sync.sema_wait_with_timeout(&log.complete, 2 * time.Second))
	time.sleep(PAST_TIMEOUT)
	testing.expect(t, loop.loop_defer(server_loop(&log.ts.srv), late_answer, &log) == .None)
	body: [64]u8
	status, _, ok := client_read_response(&c, body[:])
	testing.expect(t, ok && status == 200)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 0)
}

@(test)
test_body_timeout_half_sent :: proc (t: ^testing.T) {
	log: Body_Log
	log.answer = .Half
	c: Test_Client
	if !start_body(t, &log, &c, LENGTH_HEAD + "0123") {
		return
	}
	defer stop_body(&log, &c)
	out: [1024]u8
	answer := read_to_end(t, &c, out[:])
	testing.expectf(t, strings.has_prefix(answer, "HTTP/1.1 200 "), "answer: %q", answer)
	testing.expect_value(t, strings.count(answer, "HTTP/1.1 "), 1)
	testing.expect(t, strings.has_suffix(answer, "part\r\n"))
	expect_released(t, &log)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 1)
}

// The handler answered before the body ended, with keep-alive and with close.
@(test)
test_body_timeout_already_answered :: proc (t: ^testing.T) {
	requests := [3]string{
		LENGTH_HEAD + "0123",
		"POST / HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: 1000\r\n\r\n0123",
		"POST / HTTP/1.1\r\nHost: x\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n",
	}
	logs: [3]Body_Log
	clients: [3]Test_Client
	started := 0
	defer for i in 0 ..< started {
		stop_body(&logs[i], &clients[i])
	}
	for request, i in requests {
		logs[i].answer = .Early
		if !start_body(t, &logs[i], &clients[i], request) {
			return
		}
		started += 1
	}
	time.sleep(PAST_TIMEOUT)
	for i in 0 ..< started {
		out: [1024]u8
		answer := read_to_end(t, &clients[i], out[:])
		testing.expectf(t, strings.has_prefix(answer, "HTTP/1.1 200 "), "answer: %q", answer)
		testing.expect_value(t, strings.count(answer, "HTTP/1.1 "), 1)
		expect_released(t, &logs[i])
		testing.expect_value(t, sync.atomic_load(&logs[i].aborted), 0)
	}
}

@(test)
test_body_timeout_disabled :: proc (t: ^testing.T) {
	log: Body_Log
	c: Test_Client
	if !start_body(t, &log, &c, "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\nh", -1) {
		return
	}
	defer stop_body(&log, &c)
	time.sleep(PAST_TIMEOUT)
	testing.expect(t, client_send_str(&c, "i"))
	body: [64]u8
	status, _, ok := client_read_response(&c, body[:])
	testing.expect(t, ok && status == 200)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 0)
}

@(test)
test_body_timeout_options :: proc (t: ^testing.T) {
	opt, ok := normalize_options({})
	testing.expect(t, ok && opt.body_timeout_seconds == DEFAULT_BODY_TIMEOUT_SECONDS)
	opt, ok = normalize_options({body_timeout_seconds = -1})
	testing.expect(t, ok && opt.body_timeout_seconds == 0)
	_, ok = normalize_options({body_timeout_seconds = 1021})
	testing.expect(t, !ok)
}
