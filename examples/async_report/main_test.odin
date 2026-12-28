package main

import "core:fmt"
import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"
import tw "onaz:../examples/realtime/testws"

// Inflight is one sent request whose answer is still being read.
Inflight :: struct {
	sock: net.TCP_Socket,
	buf:  [dynamic]u8,
	live: bool,
	done: bool,
}

// open_inflight sends one GET request and returns its open client; free it with free_inflight.
open_inflight :: proc(t: ^testing.T, port: int, path: string) -> Inflight {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		testing.expectf(t, false, "dial failed: %v", err)
		return {}
	}
	_ = net.set_option(sock, .Receive_Timeout, 5 * time.Millisecond)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	req := strings.concatenate({"GET ", path, " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"})
	defer delete(req)
	raw := transmute([]u8)req
	sent := 0
	for sent < len(raw) {
		n, serr := net.send_tcp(sock, raw[sent:])
		if serr != nil || n <= 0 {
			testing.expectf(t, false, "send failed: %v", serr)
			net.close(sock)
			return {}
		}
		sent += n
	}
	buf: [dynamic]u8
	buf.allocator = context.allocator
	return Inflight{sock = sock, buf = buf, live = true}
}

// free_inflight closes one client and frees its buffer.
free_inflight :: proc(c: ^Inflight) {
	if !c.live {
		return
	}
	c.live = false
	net.close(c.sock)
	delete(c.buf)
	c^ = {}
}

// poll_inflight reads once; true when the answer of c is complete.
poll_inflight :: proc(c: ^Inflight) -> bool {
	if c.done {
		return true
	}
	if tw.http_complete(c.buf[:]) {
		c.done = true
		return true
	}
	chunk: [4096]u8
	n, err := net.recv_tcp(c.sock, chunk[:])
	if err != nil || n <= 0 {
		if err != nil {
			return false // A timeout: nothing new arrived yet.
		}
		c.done = tw.http_complete(c.buf[:])
		return c.done
	}
	_, _ = append(&c.buf, ..chunk[:n])
	if tw.http_complete(c.buf[:]) {
		c.done = true
	}
	return c.done
}

// collect_inflights reads until every client is done or the deadline passes; returns elapsed milliseconds since started.
collect_inflights :: proc(t: ^testing.T, clients: []Inflight, started: time.Tick, deadline_ms: i64) -> i64 {
	for {
		all_done := true
		for &c in clients {
			if !poll_inflight(&c) {
				all_done = false
			}
		}
		if all_done {
			break
		}
		if i64(time.tick_since(started) / time.Millisecond) >= deadline_ms {
			testing.expect(t, false, "waiting requests did not finish in time")
			break
		}
	}
	return i64(time.tick_since(started) / time.Millisecond)
}

// expect_wait_answer checks that the answer of c is 200 and reports a wait of about ms.
expect_wait_answer :: proc(t: ^testing.T, c: ^Inflight, ms: int) {
	text := string(c.buf[:])
	testing.expect(t, strings.has_prefix(text, "HTTP/1.1 200"), "wait answer status")
	needle := fmt.aprintf(`"ms":%d`, ms)
	defer delete(needle)
	testing.expect(t, strings.contains(text, needle), "wait answer asked ms")
	elapsed, eok := tw.field_i64(text, "elapsed_ms")
	testing.expectf(t, eok && elapsed >= i64(ms) && elapsed < i64(ms) + 1000, "elapsed_ms %d for a %d ms wait", elapsed, ms)
}

// check_wait_batch sends count requests to /wait/ms at once, optionally checks /quick while they wait, then checks every answer; returns total elapsed milliseconds.
check_wait_batch :: proc(t: ^testing.T, port: int, count: int, ms: int, deadline_ms: i64, check_quick: bool) -> i64 {
	storage: [50]Inflight
	clients := storage[:count]
	path := fmt.aprintf("/wait/%d", ms)
	defer delete(path)
	started := time.tick_now()
	for i in 0 ..< count {
		clients[i] = open_inflight(t, port, path)
	}
	if check_quick {
		qstarted := time.tick_now()
		status, body := tw.http_get(t, port, "/quick")
		qms := i64(time.tick_since(qstarted) / time.Millisecond)
		testing.expect_value(t, status, 200)
		testing.expect(t, strings.contains(body, `"quick":true`), "quick answer while waiting")
		testing.expectf(t, qms < 1000, "quick took %d ms while waits were in flight", qms)
		delete(body)
		for &c in clients {
			testing.expect(t, !poll_inflight(&c), "a wait finished before /quick answered")
		}
	}
	total := collect_inflights(t, clients, started, deadline_ms)
	for &c in clients {
		expect_wait_answer(t, &c, ms)
	}
	for &c in clients {
		free_inflight(&c)
	}
	return total
}

@(test)
// test_async_report checks the page, quick, many waits at once, /quick while waiting, /report and bad ms values.
test_async_report :: proc(t: ^testing.T) {
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	setup(&app)
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)

	status, body := tw.http_get(t, rs.port, "/")
	testing.expect_value(t, status, 200)
	testing.expect(t, strings.contains(body, "<title>Async report</title>"), "async report page served")
	delete(body)

	status, body = tw.http_get(t, rs.port, "/quick")
	testing.expect_value(t, status, 200)
	testing.expect(t, strings.contains(body, `"quick":true`), "quick answer")
	delete(body)

	status, body = tw.http_get(t, rs.port, "/report")
	testing.expect_value(t, status, 200)
	a, aok := tw.field_i64(body, "a")
	b, bok := tw.field_i64(body, "b")
	total, tok := tw.field_i64(body, "total")
	rms, rok := tw.field_i64(body, "ms")
	testing.expect(t, aok && a == 49 && bok && b == 64 && tok && total == 113, "report parts and total")
	testing.expectf(t, rok && rms >= 200 && rms < 550, "report took %d ms for two 300 ms parts in parallel", rms)
	delete(body)

	status, body = tw.http_get(t, rs.port, "/blocked/10")
	testing.expect_value(t, status, 200)
	belapsed, beok := tw.field_i64(body, "elapsed_ms")
	testing.expect(t, beok && belapsed >= 10, "blocked answer elapsed")
	delete(body)

	for path in ([5]string{"/wait/0", "/wait/10001", "/wait/nope", "/blocked/0", "/blocked/3001"}) {
		st, b := tw.http_get(t, rs.port, path)
		testing.expectf(t, st == 400, "%s gave %d, want 400", path, st)
		delete(b)
	}

	elapsed50 := check_wait_batch(t, rs.port, 50, 200, 2000, false)
	testing.expectf(t, elapsed50 < 2000, "50 waits took %d ms", elapsed50)

	elapsed10 := check_wait_batch(t, rs.port, 10, 2000, 5000, true)
	testing.expectf(t, elapsed10 < 5000, "10 waits took %d ms", elapsed10)
}
