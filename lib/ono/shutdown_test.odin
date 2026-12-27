package ono

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/http/server"

@(private = "file")
Gate_State :: struct {
	entered: sync.Sema,
}

@(private = "file")
SLOW_TIME :: 300 * time.Millisecond

@(private = "file")
BIG_BYTES :: 8 * 1024 * 1024

@(private = "file")
ping_handler :: proc(c: ^Ctx(Gate_State)) -> Res {
	return text(200, "pong")
}

// slow_handler works for a while on the loop thread, as a handler that waits for a database would.
@(private = "file")
slow_handler :: proc(c: ^Ctx(Gate_State)) -> Res {
	sync.sema_post(&c.app.entered)
	time.sleep(SLOW_TIME)
	return text(200, "done")
}

@(private = "file")
big_handler :: proc(c: ^Ctx(Gate_State)) -> Res {
	large := make([]u8, BIG_BYTES, c.arena)
	return bytes(200, "application/octet-stream", large)
}

@(private = "file")
upload_handler :: proc(c: ^Ctx(Gate_State)) -> Res {
	return text(200, "stored")
}

// Client_Job is a client on its own thread, because the test thread is blocked in shutdown.
// It sends the request, waits for go if hold is set, reads until the server ends the stream,
// and closes. answered is posted once the reply contains want.
@(private = "file")
Client_Job :: struct {
	port:     int,
	request:  string,
	want:     string,
	hold:     bool,
	answered: sync.Sema,
	go_:      sync.Sema,
	data:     [4096]u8,
	used:     int,
	eof:      bool,
	thread:   ^thread.Thread,
}

@(private = "file")
client_job_run :: proc(data: rawptr) {
	j := cast(^Client_Job)data
	sock, derr := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = j.port})
	if derr != nil {
		sync.sema_post(&j.answered)
		return
	}
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 6 * time.Second)
	sent := 0
	request := transmute([]u8)j.request
	for sent < len(request) {
		n, err := net.send_tcp(sock, request[sent:])
		if err != nil || n <= 0 {
			sync.sema_post(&j.answered)
			return
		}
		sent += n
	}
	if j.hold {
		_ = sync.sema_wait_with_timeout(&j.go_, 10 * time.Second)
	}
	posted := false
	chunk: [4096]u8
	for {
		n, err := net.recv_tcp(sock, chunk[:])
		if err != nil {
			break
		}
		if n == 0 {
			j.eof = true
			break
		}
		take := min(n, len(j.data) - j.used)
		copy(j.data[j.used:], chunk[:take])
		j.used += take
		if !posted && len(j.want) > 0 && strings.contains(string(j.data[:j.used]), j.want) {
			posted = true
			sync.sema_post(&j.answered)
		}
	}
	if !posted {
		sync.sema_post(&j.answered)
	}
}

@(private = "file")
job_start :: proc(t: ^testing.T, j: ^Client_Job) -> bool {
	j.thread = thread.create_and_start_with_data(cast(rawptr)j, client_job_run)
	return testing.expect(t, j.thread != nil, "could not start a client thread")
}

@(private = "file")
job_finish :: proc(j: ^Client_Job) {
	if j.thread != nil {
		thread.join(j.thread)
		thread.destroy(j.thread)
		j.thread = nil
	}
}

@(private = "file")
job_reply :: proc(j: ^Client_Job) -> string {
	return string(j.data[:j.used])
}

@(private = "file")
Fixture :: struct {
	app:    App(Gate_State),
	server: Running_Server(Gate_State),
}

@(private = "file")
fixture_start :: proc(t: ^testing.T, f: ^Fixture, loops := 1) -> bool {
	f.app = app_init(Gate_State, Gate_State{}, App_Options{max_body_bytes = 1024})
	get(&f.app, "/ping", ping_handler)
	get(&f.app, "/slow", slow_handler)
	get(&f.app, "/big", big_handler)
	post(&f.app, "/upload", upload_handler)
	rs, err := start(&f.app, "127.0.0.1", 0, loops)
	f.server = rs
	testing.expectf(t, err == .None, "start failed: %v", err)
	return err == .None
}

@(private = "file")
fixture_end :: proc(f: ^Fixture) {
	stop(&f.server) // Nothing to do after a shutdown.
	app_destroy(&f.app)
}

@(private = "file")
KEEP_ALIVE_PING :: "GET /ping HTTP/1.1\r\nHost: x\r\n\r\n"

@(test)
test_shutdown_closes_idle_connection_at_once :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_end(&f)
	j := Client_Job{port = f.server.port, request = KEEP_ALIVE_PING, want = "pong"}
	if !job_start(t, &j) {
		return
	}
	defer job_finish(&j)
	testing.expect(t, sync.sema_wait_with_timeout(&j.answered, 2 * time.Second))
	began := time.tick_now()
	testing.expect(t, shutdown(&f.server, 5), "shutdown reports a cut")
	testing.expect(t, time.tick_since(began) < time.Second, "an idle connection held the shutdown")
	job_finish(&j)
	testing.expect(t, j.eof, "the client saw no end of stream")
	testing.expect(t, strings.contains(job_reply(&j), "pong"))
}

@(test)
test_shutdown_finishes_running_request :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_end(&f)
	j := Client_Job{port = f.server.port, request = "GET /slow HTTP/1.1\r\nHost: x\r\n\r\n", want = "done"}
	if !job_start(t, &j) {
		return
	}
	defer job_finish(&j)
	testing.expect(t, sync.sema_wait_with_timeout(&f.app.state.entered, 2 * time.Second))
	began := time.tick_now()
	testing.expect(t, shutdown(&f.server, 5), "shutdown reports a cut")
	elapsed := time.tick_since(began)
	testing.expect(t, elapsed > SLOW_TIME / 2, "the shutdown did not wait for the request")
	testing.expect(t, elapsed < 3 * time.Second, "the shutdown waited for the limit")
	job_finish(&j)
	reply := job_reply(&j)
	testing.expect(t, strings.has_prefix(reply, "HTTP/1.1 200"), reply)
	testing.expect(t, strings.has_suffix(reply, "done"), reply)
	// The handler holds the loop thread, so its head leaves before the drain runs: no Connection
	// header is required here. The server tests check that header.
	testing.expect(t, j.eof, "the client saw no end of stream")
}

@(test)
test_shutdown_cuts_client_that_never_reads :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_end(&f)
	j := Client_Job{port = f.server.port, request = "GET /big HTTP/1.1\r\nHost: x\r\n\r\n", hold = true}
	if !job_start(t, &j) {
		return
	}
	defer job_finish(&j)
	// The client reads nothing, so most of the answer stays in the server.
	time.sleep(100 * time.Millisecond)
	began := time.tick_now()
	testing.expect(t, !shutdown(&f.server, 1), "a stalled client was not reported")
	elapsed := time.tick_since(began)
	testing.expect(t, elapsed >= 900 * time.Millisecond, "the limit was not used")
	testing.expect(t, elapsed < 4 * time.Second, "the limit was passed by far")
	sync.sema_post(&j.go_)
	job_finish(&j)
}

@(test)
test_shutdown_cuts_unfinished_upload :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_end(&f)
	j := Client_Job{
		port = f.server.port,
		request = "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\nhello",
		hold = true,
	}
	if !job_start(t, &j) {
		return
	}
	defer job_finish(&j)
	time.sleep(100 * time.Millisecond)
	began := time.tick_now()
	testing.expect(t, !shutdown(&f.server, 1), "an unfinished upload was not reported")
	testing.expect(t, time.tick_since(began) < 4 * time.Second, "the limit was passed by far")
	sync.sema_post(&j.go_)
	job_finish(&j)
	testing.expect(t, j.eof || j.used == 0, "the cut connection was not closed")
}

@(test)
test_shutdown_several_loops :: proc(t: ^testing.T) {
	CLIENTS :: 6
	f: Fixture
	if !fixture_start(t, &f, 3) {
		return
	}
	defer fixture_end(&f)
	jobs: [CLIENTS]Client_Job
	for &j in jobs {
		j = Client_Job{port = f.server.port, request = KEEP_ALIVE_PING, want = "pong"}
		if !job_start(t, &j) {
			return
		}
	}
	defer for &j in jobs {
		job_finish(&j)
	}
	for &j in jobs {
		testing.expect(t, sync.sema_wait_with_timeout(&j.answered, 2 * time.Second))
	}
	began := time.tick_now()
	testing.expect(t, shutdown(&f.server, 5), "shutdown reports a cut")
	testing.expect(t, time.tick_since(began) < 2 * time.Second, "idle connections held the shutdown")
	for &j in jobs {
		job_finish(&j)
		testing.expect(t, j.eof && strings.contains(job_reply(&j), "pong"))
	}
}

@(test)
test_shutdown_twice_and_after_stop :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_end(&f)
	testing.expect(t, shutdown(&f.server, 2))
	testing.expect(t, !f.server.started, "the server is released")
	testing.expect(t, shutdown(&f.server, 2), "the second shutdown does nothing")
	stop(&f.server)
	testing.expect(t, shutdown(&f.server, 2), "a shutdown after stop does nothing")
}

// A loop that ended by itself is joined and released, and nothing is cut.
@(test)
test_shutdown_after_loop_ended :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_end(&f)
	testing.expect_value(t, server.server_stop(&f.server.workers[0].server), .None)
	testing.expect(t, sync.sema_wait_with_timeout(&f.server.workers[0].ended_sema, 3 * time.Second), "the loop did not end")
	began := time.tick_now()
	testing.expect(t, shutdown(&f.server, 5))
	testing.expect(t, time.tick_since(began) < time.Second, "an ended loop was waited for")
}

// A zero limit drains and cuts at once.
@(test)
test_shutdown_zero_seconds :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_end(&f)
	j := Client_Job{port = f.server.port, request = "GET /slow HTTP/1.1\r\nHost: x\r\n\r\n", want = "done"}
	if !job_start(t, &j) {
		return
	}
	defer job_finish(&j)
	testing.expect(t, sync.sema_wait_with_timeout(&f.app.state.entered, 2 * time.Second))
	testing.expect(t, !shutdown(&f.server, 0), "a running request was not reported")
}
