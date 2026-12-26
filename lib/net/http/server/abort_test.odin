package server

import "core:net"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

// Abort_Log counts callbacks on the loop thread; the test thread polls them.
@(private = "file")
Abort_Log :: struct {
	aborted:  int,
	bodies:   int,
	answered: int,
	complete: sync.Sema,
	handle:   Response_Handle,
}

@(private = "file")
log_request :: proc(srv: ^Server, req: ^Request) {
	_, _ = srv, req
}

@(private = "file")
log_body :: proc(srv: ^Server, req: ^Request, data: []u8, last: bool) {
	_, _ = srv, data
	log := cast(^Abort_Log)req.user_data
	// Seq_cst: every counter here is read by the polling test thread.
	sync.atomic_add(&log.bodies, 1)
	if last {
		log.handle = req.resp
		sync.sema_post(&log.complete)
	}
}

@(private = "file")
log_aborted :: proc(srv: ^Server, req: ^Request) {
	_ = srv
	log := cast(^Abort_Log)req.user_data
	// The handler must not be able to answer any more.
	if response_send(req.resp, 200, nil) {
		sync.atomic_add(&log.answered, 1)
	}
	sync.atomic_add(&log.aborted, 1)
}

@(private = "file")
early_answer :: proc(srv: ^Server, req: ^Request) {
	_ = srv
	_ = response_send(req.resp, 200, nil)
}

@(private = "file")
start_logged :: proc(t: ^testing.T, ts: ^Test_Server, log: ^Abort_Log, on_request: Request_Proc) -> bool {
	handler := Handler{
		user_data = log,
		on_request = on_request,
		on_body = log_body,
		on_aborted = log_aborted,
	}
	return start_server(t, ts, Server_Options{handler = handler, max_body_bytes = 64})
}

// expect_closed requires an orderly end of stream, not a receive timeout.
@(private = "file")
expect_closed :: proc(t: ^testing.T, c: ^Test_Client, loc := #caller_location) {
	byte_buf: [1]u8
	n, err := net.recv_tcp(c.sock, byte_buf[:])
	testing.expectf(t, n == 0 && err == nil, "connection not closed: n=%d err=%v", n, err, loc = loc)
}

// expect_one_abort waits for the callback and then checks it did not repeat.
@(private = "file")
expect_one_abort :: proc(t: ^testing.T, log: ^Abort_Log, loc := #caller_location) {
	start := time.tick_now()
	for sync.atomic_load(&log.aborted) == 0 && time.tick_since(start) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	time.sleep(20 * time.Millisecond)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 1, loc = loc)
	testing.expect_value(t, sync.atomic_load(&log.answered), 0, loc = loc)
}

@(private = "file")
CHUNKED :: "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"

@(test)
test_abort_rejected_body :: proc(t: ^testing.T) {
	Case :: struct {
		body:   string,
		status: int,
	}
	cases := [2]Case{{"41\r\n" + "0123456789012345678901234567890123456789012345678901234567890123x\r\n", 413}, {"zz\r\n", 400}}
	for item in cases {
		log: Abort_Log
		ts: Test_Server
		if !start_logged(t, &ts, &log, log_request) {
			return
		}
		defer stop_server(&ts)
		c, ok := client_dial(t, ts.port)
		if !ok {
			return
		}
		testing.expect(t, client_send_str(&c, CHUNKED))
		testing.expect(t, client_send_str(&c, item.body))
		body: [64]u8
		status, _, read := client_read_response(&c, body[:])
		testing.expect(t, read)
		testing.expect_value(t, status, item.status)
		expect_closed(t, &c)
		client_close(&c)
		expect_one_abort(t, &log)
		testing.expect_value(t, sync.atomic_load(&log.bodies), 0)
	}
}

@(test)
test_abort_unfinished_body_end :: proc(t: ^testing.T) {
	requests := [2]string{"POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 10\r\n\r\nhello", CHUNKED + "5\r\nhello\r\n"}
	for request in requests {
		for half in ([2]bool{true, false}) {
			log: Abort_Log
			ts: Test_Server
			if !start_logged(t, &ts, &log, log_request) {
				return
			}
			defer stop_server(&ts)
			c, ok := client_dial(t, ts.port)
			if !ok {
				return
			}
			defer client_close(&c)
			client_set_timeout(&c, 2 * time.Second)
			testing.expect(t, client_send_str(&c, request))
			if half {
				testing.expect(t, net.shutdown(c.sock, .Send) == nil)
				expect_closed(t, &c)
			} else {
				client_close(&c)
			}
			expect_one_abort(t, &log)
		}
	}
}

@(private = "file")
answer_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	log := cast(^Abort_Log)data
	_ = response_send(log.handle, 200, transmute([]u8)string("late"))
}

@(test)
test_abort_not_after_complete_request :: proc(t: ^testing.T) {
	log: Abort_Log
	ts: Test_Server
	if !start_logged(t, &ts, &log, log_request) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhello"))
	testing.expect(t, net.shutdown(c.sock, .Send) == nil)
	testing.expect(t, sync.sema_wait_with_timeout(&log.complete, 2 * time.Second))
	// Time for the loop to see the end of stream before the answer.
	time.sleep(50 * time.Millisecond)
	testing.expect(t, loop.loop_defer(server_loop(&ts.srv), answer_job, &log) == .None)
	body: [64]u8
	status, n, read := client_read_response(&c, body[:])
	testing.expect(t, read && status == 200 && string(body[:n]) == "late")
	expect_closed(t, &c)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 0)
}

@(test)
test_abort_not_after_response_ended :: proc(t: ^testing.T) {
	log: Abort_Log
	ts: Test_Server
	if !start_logged(t, &ts, &log, early_answer) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, CHUNKED))
	body: [64]u8
	status, _, read := client_read_response(&c, body[:])
	testing.expect(t, read && status == 200)
	testing.expect(t, client_send_str(&c, "zz\r\n"))
	testing.expect(t, net.shutdown(c.sock, .Send) == nil)
	time.sleep(50 * time.Millisecond)
	testing.expect_value(t, sync.atomic_load(&log.aborted), 0)
}
