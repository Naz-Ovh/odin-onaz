package server

import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/loop"

@(private = "file")
Mode :: enum {
	Answer, // Answer every request at once.
	Hold, // Keep the first request open; the test answers it later.
	Block, // Block the loop thread in the first request until the test lets go.
	Upload, // Answer when the body is complete.
	Big, // Answer with a large body.
}

@(private = "file")
Drain_Log :: struct {
	mode:     Mode,
	requests: int,
	aborted:  int,
	entered:  sync.Sema,
	release:  sync.Sema,
	handle:   Response_Handle,
	big:      []u8,
}

@(private = "file")
OK_BODY :: "ok"

@(private = "file")
drain_request :: proc (srv: ^Server, req: ^Request) {
	_ = srv
	log := cast(^Drain_Log)req.user_data
	first := sync.atomic_add(&log.requests, 1) == 0
	switch log.mode {
	case .Answer:
		_ = response_send(req.resp, 200, transmute([]u8)string(OK_BODY))
	case .Hold:
		if first {
			log.handle = req.resp
			sync.sema_post(&log.entered)
		}
	case .Block:
		if first {
			sync.sema_post(&log.entered)
			_ = sync.sema_wait_with_timeout(&log.release, 5 * time.Second)
		}
		_ = response_send(req.resp, 200, transmute([]u8)string(OK_BODY))
	case .Upload:
		sync.sema_post(&log.entered)
	case .Big:
		_ = response_end_with_body(req.resp, log.big)
	}
}

@(private = "file")
drain_body :: proc (srv: ^Server, req: ^Request, data: []u8, last: bool) {
	_, _ = srv, data
	log := cast(^Drain_Log)req.user_data
	if last && log.mode == .Upload {
		_ = response_send(req.resp, 200, transmute([]u8)string(OK_BODY))
	}
}

@(private = "file")
drain_aborted :: proc (srv: ^Server, req: ^Request) {
	_ = srv
	log := cast(^Drain_Log)req.user_data
	sync.atomic_add(&log.aborted, 1)
}

@(private = "file")
answer_job :: proc (l: ^loop.Loop, data: rawptr) {
	_ = l
	log := cast(^Drain_Log)data
	_ = response_send(log.handle, 200, transmute([]u8)string(OK_BODY))
}

@(private = "file")
start_drain_server :: proc (t: ^testing.T, ts: ^Test_Server, log: ^Drain_Log) -> bool {
	handler := Handler{
		user_data = log,
		on_request = drain_request,
		on_body = drain_body,
		on_aborted = drain_aborted,
	}
	return start_server(t, ts, Server_Options{handler = handler, max_body_bytes = 1024})
}

// finish_server joins the server thread once server_run has returned and the server is gone.
@(private = "file")
finish_server :: proc (ts: ^Test_Server) {
	if ts.thread != nil {
		thread.join(ts.thread)
		thread.destroy(ts.thread)
		ts.thread = nil
	}
}

// expect_server_ends waits for server_run to return. A server that stays is stopped, and the test fails.
@(private = "file")
expect_server_ends :: proc (t: ^testing.T, ts: ^Test_Server, within: time.Duration, loc := #caller_location) {
	if sync.sema_wait_with_timeout(&ts.done, within) {
		finish_server(ts)
		testing.expect_value(t, ts.err, loop.Error.None, loc = loc)
		return
	}
	testing.expectf(t, false, "the server did not end in time", loc = loc)
	_ = server_stop(&ts.srv)
	_ = sync.sema_wait_with_timeout(&ts.done, 2 * time.Second)
	finish_server(ts)
}

@(private = "file")
expect_server_stays :: proc (t: ^testing.T, ts: ^Test_Server, loc := #caller_location) {
	testing.expect(t, !sync.sema_wait_with_timeout(&ts.done, 100 * time.Millisecond), "the server ended early", loc = loc)
}

// expect_eof requires an orderly end of stream with no byte left in the client buffer. Then the
// client closes too, as a real one does; the server keeps a connection until the client does.
@(private = "file")
expect_eof :: proc (t: ^testing.T, c: ^Test_Client, loc := #caller_location) {
	testing.expect_value(t, c.pos, c.end, loc = loc)
	byte_buf: [1]u8
	n, err := net.recv_tcp(c.sock, byte_buf[:])
	testing.expectf(t, n == 0 && err == nil, "connection not closed: n=%d err=%v", n, err, loc = loc)
	client_close(c)
}

// Close_Header tells what expect_answer requires of the Connection header.
@(private = "file")
Close_Header :: enum {
	Any,
	Close,
	Absent,
}

// expect_answer reads one answer, checks the status and the Connection header, and returns the body.
@(private = "file")
expect_answer :: proc (t: ^testing.T, c: ^Test_Client, body: []u8, close_header: Close_Header, loc := #caller_location) -> int {
	head: [2048]u8
	info, n, ok := client_read_head_info(c, head[:])
	if !testing.expect(t, ok, "no answer head", loc = loc) {
		return -1
	}
	testing.expect_value(t, info.status, 200, loc = loc)
	value, has := head_header(head[:n], "Connection")
	switch close_header {
	case .Any:
	case .Close:
		testing.expect(t, has && value == "close", "Connection: close is missing", loc = loc)
	case .Absent:
		testing.expect(t, !has, "unexpected Connection header", loc = loc)
	}
	if !testing.expect(t, info.content_length >= 0 && info.content_length <= len(body), "bad length", loc = loc) {
		return -1
	}
	testing.expect(t, client_read_exact(c, body[:info.content_length]), "short body", loc = loc)
	return info.content_length
}

@(private = "file")
GET :: "GET / HTTP/1.1\r\nHost: x\r\n\r\n"

@(test)
test_drain_closes_idle_connection_at_once :: proc (t: ^testing.T) {
	log := Drain_Log{mode = .Answer}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, GET))
	body: [16]u8
	n := expect_answer(t, &c, body[:], .Absent)
	testing.expect_value(t, string(body[:max(n, 0)]), OK_BODY)
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	expect_eof(t, &c)
	expect_server_ends(t, &ts, 2 * time.Second)
	// The listener is gone with the loop.
	late, derr := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = ts.port})
	if derr == nil {
		net.close(late)
	}
	testing.expect(t, derr != nil, "a late client is refused")
}

@(test)
test_drain_finishes_slow_upload :: proc (t: ^testing.T) {
	log := Drain_Log{mode = .Upload}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 10\r\n\r\nhello"))
	testing.expect(t, sync.sema_wait_with_timeout(&log.entered, 2 * time.Second))
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	expect_server_stays(t, &ts)
	testing.expect(t, client_send_str(&c, "world"))
	body: [16]u8
	n := expect_answer(t, &c, body[:], .Close)
	testing.expect_value(t, string(body[:max(n, 0)]), OK_BODY)
	expect_eof(t, &c)
	expect_server_ends(t, &ts, 2 * time.Second)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 0)
}

// A request that is held open ends with Connection: close, and the next pipelined one never starts.
@(test)
test_drain_does_not_start_pipelined_request :: proc (t: ^testing.T) {
	log := Drain_Log{mode = .Hold}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, GET + GET))
	testing.expect(t, sync.sema_wait_with_timeout(&log.entered, 2 * time.Second))
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	// Jobs run in order, so the answer comes after the drain.
	testing.expect_value(t, loop.loop_defer(server_loop(&ts.srv), answer_job, &log), loop.Error.None)
	body: [16]u8
	n := expect_answer(t, &c, body[:], .Close)
	testing.expect_value(t, string(body[:max(n, 0)]), OK_BODY)
	expect_eof(t, &c)
	expect_server_ends(t, &ts, 2 * time.Second)
	testing.expect_value(t, sync.atomic_load(&log.requests), 1)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 0)
}

@(test)
test_drain_finishes_large_answer_to_slow_reader :: proc (t: ^testing.T) {
	SIZE :: 8 * 1024 * 1024
	big := make([]u8, SIZE)
	defer delete(big)
	for i in 0 ..< SIZE {
		big[i] = u8(i % 251)
	}
	log := Drain_Log{mode = .Big, big = big}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, GET))
	// The client reads nothing, so most of the answer waits in the server.
	time.sleep(50 * time.Millisecond)
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	expect_server_stays(t, &ts)
	got := make([]u8, SIZE)
	defer delete(got)
	n := expect_answer(t, &c, got, .Absent) // The head was sent before the drain.
	testing.expect_value(t, n, SIZE)
	same := n == SIZE
	for i in 0 ..< min(n, SIZE) {
		if got[i] != big[i] {
			same = false
			break
		}
	}
	testing.expect(t, same, "the body arrived whole")
	expect_eof(t, &c)
	client_close(&c)
	expect_server_ends(t, &ts, 2 * time.Second)
}

// A hard stop ends a drain: the request that is still open hears on_aborted once.
@(test)
test_drain_then_stop_aborts_open_request :: proc (t: ^testing.T) {
	log := Drain_Log{mode = .Hold}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, GET))
	testing.expect(t, sync.sema_wait_with_timeout(&log.entered, 2 * time.Second))
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	expect_server_stays(t, &ts)
	testing.expect_value(t, server_stop(&ts.srv), loop.Error.None)
	expect_server_ends(t, &ts, 2 * time.Second)
	expect_eof(t, &c)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 1)
}

// Clients that wait in the kernel queue while the loop is busy are still answered.
@(test)
test_drain_answers_queued_clients :: proc (t: ^testing.T) {
	log := Drain_Log{mode = .Block}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	defer sync.sema_post(&log.release)
	clients: [3]Test_Client
	defer {
		for &c in clients {
			client_close(&c)
		}
	}
	for i in 0 ..< len(clients) {
		c, ok := client_dial(t, ts.port)
		if !ok {
			return
		}
		clients[i] = c
		testing.expect(t, client_send_str(&clients[i], GET))
		if i == 0 {
			// The first request blocks the loop thread; the others stay in the queue.
			testing.expect(t, sync.sema_wait_with_timeout(&log.entered, 2 * time.Second))
		}
	}
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	sync.sema_post(&log.release)
	for &c in clients {
		body: [16]u8
		n := expect_answer(t, &c, body[:], .Any) // Close or not depends on who accepted the client.
		testing.expect_value(t, string(body[:max(n, 0)]), OK_BODY)
		expect_eof(t, &c)
	}
	expect_server_ends(t, &ts, 2 * time.Second)
}

// A client that connected and sent nothing is closed within a few seconds, not held until the limit.
@(test)
test_drain_closes_silent_new_connection :: proc (t: ^testing.T) {
	log := Drain_Log{mode = .Answer}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	client_set_timeout(&c, 9 * time.Second)
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	expect_eof(t, &c)
	expect_server_ends(t, &ts, 2 * time.Second)
}

@(test)
test_drain_twice_and_after_end :: proc (t: ^testing.T) {
	testing.expect_value(t, server_drain(nil), loop.Error.Invalid)
	log := Drain_Log{mode = .Hold}
	ts: Test_Server
	if !start_drain_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, GET))
	testing.expect(t, sync.sema_wait_with_timeout(&log.entered, 2 * time.Second))
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	expect_server_stays(t, &ts)
	testing.expect_value(t, loop.loop_defer(server_loop(&ts.srv), answer_job, &log), loop.Error.None)
	body: [16]u8
	n := expect_answer(t, &c, body[:], .Close)
	testing.expect_value(t, string(body[:max(n, 0)]), OK_BODY)
	expect_eof(t, &c)
	expect_server_ends(t, &ts, 2 * time.Second)
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.Invalid)
}
