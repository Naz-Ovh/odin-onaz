package server

import "core:fmt"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/loop"

// A taken socket runs an echo context. Its extension holds a pointer to the Take_Log of the test.
@(private = "file")
Take_Log :: struct {
	rest_len:   int, // Bytes given as rest, by the last take-over.
	took:       int, // Take-overs that worked.
	refused:    int, // Take-overs that gave ok = false.
	closed:     int, // Taken sockets that closed.
	count_seen: int, // server_connection_count right after a take-over.
	held:       Response_Handle,
	has_held:   bool,
}

@(private = "file")
log_of :: proc (l: ^loop.Loop, s: loop.Socket) -> ^Take_Log {
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return nil
	}
	return (cast(^^Take_Log)ext)^
}

@(private = "file")
echo_data :: proc (l: ^loop.Loop, s: loop.Socket, data: []u8) {
	_, _ = loop.write(l, s, data)
}

@(private = "file")
echo_close :: proc (l: ^loop.Loop, s: loop.Socket) {
	if log := log_of(l, s); log != nil {
		sync.atomic_add(&log.closed, 1)
	}
}

@(private = "file")
echo_context := loop.Context{
	ext_size = size_of(rawptr),
	on_data = echo_data,
	on_close = echo_close,
}

@(private = "file")
SWITCH_HEAD :: "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: echo\r\n\r\n"

// start_echo takes the request over and answers 101, then echoes rest.
@(private = "file")
start_echo :: proc (srv: ^Server, log: ^Take_Log, h: Response_Handle) -> bool {
	sock, rest, ok := response_take_over(h, &echo_context)
	if !ok {
		sync.atomic_add(&log.refused, 1)
		return false
	}
	ext := loop.socket_ext(&srv.lp, sock)
	(cast(^^Take_Log)ext)^ = log
	sync.atomic_store(&log.rest_len, len(rest))
	sync.atomic_store(&log.count_seen, server_connection_count(srv))
	sync.atomic_add(&log.took, 1)
	_, _ = loop.write(&srv.lp, sock, transmute([]u8)string(SWITCH_HEAD))
	if len(rest) > 0 {
		_, _ = loop.write(&srv.lp, sock, rest)
	}
	return true
}

@(private = "file")
take_request :: proc (srv: ^Server, req: ^Request) {
	log := cast(^Take_Log)req.user_data
	switch req.path {
	case "/take":
		if !start_echo(srv, log, req.resp) {
			_ = response_send(req.resp, 500, transmute([]u8)string("refused"))
		}
	case "/after-head":
		// Part of the answer is out, so the connection cannot be given away.
		_, _ = response_write(req.resp, transmute([]u8)string("part"))
		if start_echo(srv, log, req.resp) {
			return
		}
		_ = response_end(req.resp)
	case "/hold":
		log.held = req.resp
		log.has_held = true
	case "/release":
		if log.has_held {
			log.has_held = false
			if !start_echo(srv, log, log.held) {
				_ = response_send(log.held, 500, transmute([]u8)string("refused"))
			}
		}
		_ = response_send(req.resp, 200, transmute([]u8)string("released"))
	case "/count":
		body := fmt.tprintf("%d", server_connection_count(srv))
		_ = response_send(req.resp, 200, transmute([]u8)body)
	case:
		_ = response_send(req.resp, 200, transmute([]u8)string("hello"))
	}
}

@(private = "file")
start_take_server :: proc (t: ^testing.T, ts: ^Test_Server, log: ^Take_Log, idle := 0) -> bool {
	handler := Handler{user_data = log, on_request = take_request}
	return start_server(t, ts, Server_Options{handler = handler, idle_timeout_seconds = idle, header_timeout_seconds = idle})
}

@(private = "file")
UPGRADE_HEAD :: "GET /take HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: echo\r\n\r\n"

// expect_switch reads the 101 head of a taken connection.
@(private = "file")
expect_switch :: proc (t: ^testing.T, c: ^Test_Client, loc := #caller_location) -> bool {
	head: [256]u8
	n, ok := client_read_head(c, head[:])
	testing.expect_value(t, string(head[:n]), SWITCH_HEAD, loc = loc)
	return ok
}

@(private = "file")
expect_echo :: proc (t: ^testing.T, c: ^Test_Client, want: string, loc := #caller_location) {
	got := make([]u8, len(want))
	defer delete(got)
	testing.expect(t, client_read_exact(c, got), "echo is missing", loc = loc)
	testing.expect_value(t, string(got), want, loc = loc)
}

@(private = "file")
fetch_count :: proc (t: ^testing.T, port: int) -> string {
	c, ok := client_dial(t, port)
	if !ok {
		return ""
	}
	defer client_close(&c)
	_ = client_send_str(&c, "GET /count HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	body: [16]u8
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200, "count answer")
	return fmt.aprintf("%s", string(body[:n]))
}

@(test)
test_take_over_gives_rest_and_forgets_connection :: proc (t: ^testing.T) {
	log: Take_Log
	ts: Test_Server
	if !start_take_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	// The first bytes of the new protocol arrive in the same packet as the request.
	testing.expect(t, client_send_str(&c, UPGRADE_HEAD + "abc"))
	testing.expect(t, expect_switch(t, &c))
	expect_echo(t, &c, "abc")
	testing.expect(t, client_send_str(&c, "def"))
	expect_echo(t, &c, "def")
	testing.expect_value(t, sync.atomic_load(&log.rest_len), 3)
	testing.expect_value(t, sync.atomic_load(&log.took), 1)
	// The server does not count the taken connection any more: only the asking one is there.
	testing.expect_value(t, sync.atomic_load(&log.count_seen), 0)
	count := fetch_count(t, ts.port)
	defer delete(count)
	testing.expect_value(t, count, "1")
	client_close(&c)
	for _ in 0 ..< 200 {
		if sync.atomic_load(&log.closed) == 1 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&log.closed), 1)
}

@(test)
test_take_over_head_cut_at_every_byte :: proc (t: ^testing.T) {
	log: Take_Log
	ts: Test_Server
	if !start_take_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	whole := UPGRADE_HEAD + "xyz"
	for cut in 1 ..< len(whole) {
		c, ok := client_dial(t, ts.port)
		if !ok {
			return
		}
		_ = net.set_option(c.sock, .TCP_Nodelay, true)
		testing.expect(t, client_send_str(&c, whole[:cut]))
		time.sleep(time.Millisecond)
		testing.expect(t, client_send_str(&c, whole[cut:]))
		if !expect_switch(t, &c) {
			client_close(&c)
			return
		}
		expect_echo(t, &c, "xyz")
		client_close(&c)
	}
	testing.expect_value(t, sync.atomic_load(&log.took), len(whole) - 1)
}

@(test)
test_take_over_is_refused_after_the_answer_started :: proc (t: ^testing.T) {
	log: Take_Log
	ts: Test_Server
	if !start_take_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, "GET /after-head HTTP/1.1\r\nHost: x\r\nUpgrade: echo\r\n\r\n"))
	body: [16]u8
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200, "the normal answer arrives")
	testing.expect_value(t, string(body[:n]), "part")
	testing.expect_value(t, sync.atomic_load(&log.refused), 1)
	// The connection is still an HTTP connection.
	testing.expect(t, client_send_str(&c, "GET /x HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200, "the connection is still usable")
	testing.expect_value(t, string(body[:n]), "hello")
}

@(test)
test_take_over_refused_without_upgrade_header_in_handler :: proc (t: ^testing.T) {
	log: Take_Log
	ts: Test_Server
	if !start_take_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	// No Upgrade header: inside on_request there is no leftover to give, so the call says no.
	testing.expect(t, client_send_str(&c, "GET /take HTTP/1.1\r\nHost: x\r\n\r\n"))
	body: [16]u8
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 500, "the handler answers instead")
	testing.expect_value(t, string(body[:n]), "refused")
	testing.expect_value(t, sync.atomic_load(&log.refused), 1)
}

@(test)
test_take_over_later_gives_the_bytes_that_came_meanwhile :: proc (t: ^testing.T) {
	log: Take_Log
	ts: Test_Server
	if !start_take_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	a, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&a)
	// The request waits for its answer; the next bytes wait in the server.
	testing.expect(t, client_send_str(&a, "GET /hold HTTP/1.1\r\nHost: x\r\n\r\n"))
	time.sleep(20 * time.Millisecond)
	testing.expect(t, client_send_str(&a, "late"))
	time.sleep(50 * time.Millisecond)
	b, bok := client_dial(t, ts.port)
	if !bok {
		return
	}
	defer client_close(&b)
	testing.expect(t, client_send_str(&b, "GET /release HTTP/1.1\r\nHost: x\r\n\r\n"))
	body: [16]u8
	status, n, rok := client_read_response(&b, body[:])
	testing.expect(t, rok && status == 200, "release answered")
	testing.expect_value(t, string(body[:n]), "released")
	testing.expect(t, expect_switch(t, &a))
	expect_echo(t, &a, "late")
	testing.expect_value(t, sync.atomic_load(&log.rest_len), 4)
	testing.expect(t, client_send_str(&a, "more"))
	expect_echo(t, &a, "more")
}

@(test)
test_take_over_leaves_no_timer :: proc (t: ^testing.T) {
	log: Take_Log
	ts: Test_Server
	if !start_take_server(t, &ts, &log, 1) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, UPGRADE_HEAD))
	testing.expect(t, expect_switch(t, &c))
	// The idle and header timeouts are one second and the loop checks every 4 seconds.
	time.sleep(9 * time.Second)
	testing.expect(t, client_send_str(&c, "alive"))
	expect_echo(t, &c, "alive")
	testing.expect_value(t, sync.atomic_load(&log.closed), 0)
}

@(test)
test_drain_does_not_wait_for_a_taken_connection :: proc (t: ^testing.T) {
	log: Take_Log
	ts: Test_Server
	if !start_take_server(t, &ts, &log) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, UPGRADE_HEAD))
	testing.expect(t, expect_switch(t, &c))
	h, hok := client_dial(t, ts.port)
	if !hok {
		return
	}
	defer client_close(&h)
	testing.expect(t, client_send_str(&h, "GET /x HTTP/1.1\r\nHost: x\r\n\r\n"))
	body: [16]u8
	_, _, _ = client_read_response(&h, body[:])
	testing.expect_value(t, server_drain(&ts.srv), loop.Error.None)
	// The HTTP connection ends. The taken one is not touched: its new owner closes it.
	byte_buf: [1]u8
	n, err := net.recv_tcp(h.sock, byte_buf[:])
	testing.expectf(t, n == 0 && err == nil, "the HTTP connection is closed: n=%d err=%v", n, err)
	testing.expect(t, client_send_str(&c, "still"))
	expect_echo(t, &c, "still")
	testing.expect(t, !sync.sema_wait_with_timeout(&ts.done, 100 * time.Millisecond), "the loop stays for the taken socket")
	client_close(&c)
	ended := sync.sema_wait_with_timeout(&ts.done, 3 * time.Second)
	testing.expect(t, ended, "the loop ends with the last socket")
	if ended {
		thread.join(ts.thread)
		thread.destroy(ts.thread)
		ts.thread = nil
		testing.expect_value(t, ts.err, loop.Error.None)
	}
}
