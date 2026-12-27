package ws_server

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import hs "onaz:net/http/server"
import hp "onaz:net/http/parse"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// ---------------- request_check ----------------

@(test)
test_request_check_verdicts :: proc(t: ^testing.T) {
	good := [?]hp.Header{
		{"Host", "x"}, {"Upgrade", "websocket"}, {"Connection", "Upgrade"},
		{"Sec-WebSocket-Key", KEY}, {"Sec-WebSocket-Version", "13"},
	}
	testing.expect_value(t, request_check(good[:], "GET", 1), Upgrade_Check.Ok)
	testing.expect_value(t, request_check(good[:], "POST", 1), Upgrade_Check.Bad)
	testing.expect_value(t, request_check(good[:], "GET", 0), Upgrade_Check.Bad)
	plain := [?]hp.Header{{"Host", "x"}, {"Accept", "*/*"}}
	testing.expect_value(t, request_check(plain[:], "GET", 1), Upgrade_Check.Not_Upgrade)
	other := [?]hp.Header{{"Host", "x"}, {"Upgrade", "h2c"}, {"Connection", "Upgrade"}}
	testing.expect_value(t, request_check(other[:], "GET", 1), Upgrade_Check.Not_Upgrade)
	old := [?]hp.Header{
		{"Host", "x"}, {"Upgrade", "websocket"}, {"Connection", "Upgrade"},
		{"Sec-WebSocket-Key", KEY}, {"Sec-WebSocket-Version", "8"},
	}
	testing.expect_value(t, request_check(old[:], "GET", 1), Upgrade_Check.Wrong_Version)
	no_key := [?]hp.Header{{"Host", "x"}, {"Upgrade", "websocket"}, {"Connection", "Upgrade"}, {"Sec-WebSocket-Version", "13"}}
	testing.expect_value(t, request_check(no_key[:], "GET", 1), Upgrade_Check.Bad)
	short_key := [?]hp.Header{
		{"Host", "x"}, {"Upgrade", "websocket"}, {"Connection", "Upgrade"},
		{"Sec-WebSocket-Key", "abc"}, {"Sec-WebSocket-Version", "13"},
	}
	testing.expect_value(t, request_check(short_key[:], "GET", 1), Upgrade_Check.Bad)
	testing.expect_value(t, request_check(nil, "GET", 1), Upgrade_Check.Not_Upgrade)
}

// ---------------- upgrade and echo ----------------

@(test)
test_adopt_echo_after_handler_decided :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, head, ok := ws_open(t, m.port, "/ws/echo")
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&c)
	buf: [64]u8
	testing.expect(t, cli_send(&c, masked_text(buf[:], "hi")))
	expect_text_frame(t, &c, "hi")
	testing.expect_value(t, sync.atomic_load(&m.opens), 1)
	testing.expect_value(t, sync.atomic_load(&m.bad_user), 0)
	testing.expect_value(t, sync.atomic_load(&m.adopt_err), int(Error.None))
}

@(test)
test_adopt_uses_the_server_handlers_when_none_are_given :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	// /ws/default passes no handlers and the server has none: the connection opens and stays quiet.
	c, head, ok := ws_open(t, m.port, "/ws/default")
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&c)
	buf: [64]u8
	testing.expect(t, cli_send(&c, masked_frame(buf[:], .Ping, transmute([]u8)string("p"))))
	payload: [16]u8
	opcode, n, rok := read_frame(&c, payload[:])
	testing.expect(t, rok && opcode == 10 && string(payload[:n]) == "p", "the codec still answers a ping")
}

@(test)
test_adopt_first_frames_in_the_head_packet :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	frames: [64]u8
	n := len(masked_text(frames[:], "one"))
	n += len(masked_text(frames[n:], "two"))
	c, head, ok := ws_open(t, m.port, "/ws/echo", frames[:n])
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&c)
	expect_text_frame(t, &c, "one")
	expect_text_frame(t, &c, "two")
}

@(test)
test_adopt_refused_with_a_normal_answer :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, ok := dial(t, m.port)
	if !ok {
		return
	}
	defer cli_close(&c)
	req := upgrade_request("/ws/refuse")
	defer delete(req)
	testing.expect(t, cli_send_str(&c, req))
	buf: [512]u8
	head, hok := cli_head(&c, buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 403 "), "a plain 403")
	no: [2]u8
	testing.expect(t, cli_read_exact(&c, no[:]))
	// The connection is still an HTTP connection.
	testing.expect(t, cli_send_str(&c, "GET /hello HTTP/1.1\r\nHost: x\r\n\r\n"))
	head, hok = cli_head(&c, buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 200 "), "the next request works")
	testing.expect_value(t, sync.atomic_load(&m.opens), 0)
}

@(test)
test_plain_and_wrong_requests_get_plain_answers :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	// A request without upgrade headers goes to a WebSocket route: answered as HTTP.
	status, body := http_get(t, m.port, "/ws/echo")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, body, "plain")
	// Version 8 is answered by the handler, the connection is not taken.
	c, ok := dial(t, m.port)
	if !ok {
		return
	}
	defer cli_close(&c)
	bad := "GET /ws/echo HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + KEY + "\r\nSec-WebSocket-Version: 8\r\n\r\n"
	testing.expect(t, cli_send_str(&c, bad))
	buf: [512]u8
	head, hok := cli_head(&c, buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 426 "), "426 for the wrong version")
	testing.expect_value(t, sync.atomic_load(&m.opens), 0)
}

// ---------------- both protocols at once ----------------

@(test)
test_http_and_websocket_at_the_same_time_on_one_port :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	clients: [3]Cli
	buf: [64]u8
	for i in 0 ..< len(clients) {
		c, head, ok := ws_open(t, m.port, "/ws/echo")
		delete(head)
		if !ok {
			return
		}
		clients[i] = c
	}
	defer for &c in clients {
		cli_close(&c)
	}
	for round in 0 ..< 5 {
		status, body := http_get(t, m.port, "/hello")
		testing.expect_value(t, status, 200)
		testing.expect_value(t, body, "hello")
		delete(body)
		for &c in clients {
			testing.expect(t, cli_send(&c, masked_text(buf[:], "ping")))
		}
		for &c in clients {
			expect_text_frame(t, &c, "ping")
		}
		_ = round
	}
	status, body := http_get(t, m.port, "/count")
	defer delete(body)
	testing.expect_value(t, status, 200)
	// Only the asking request is an HTTP connection; the three taken ones are WebSockets.
	testing.expect_value(t, body, "http=1 ws=3")
}

@(test)
test_publish_reaches_adopted_connections :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	a, head_a, ok_a := ws_open(t, m.port, "/ws/room")
	defer delete(head_a)
	b, head_b, ok_b := ws_open(t, m.port, "/ws/room")
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer cli_close(&a)
	defer cli_close(&b)
	status, body := http_get(t, m.port, "/publish")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, body, "2")
	expect_text_frame(t, &a, "from-http")
	expect_text_frame(t, &b, "from-http")
	// A client publishes to the room too.
	buf: [64]u8
	testing.expect(t, cli_send(&a, masked_text(buf[:], "say:hello room")))
	expect_text_frame(t, &a, "hello room")
	expect_text_frame(t, &b, "hello room")
	testing.expect(t, wait_for(&m.shared_released, 1), "shared frames released once")
}

@(test)
test_route_protocol_headers_and_payload_limit :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, head, ok := ws_open(t, m.port, "/ws/proto", nil, "v1, v2")
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&c)
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Protocol: v2\r\n"), "the route protocol is chosen")
	testing.expect(t, strings.contains(head, "X-Route: proto\r\n"), "the extra header is sent")
	testing.expect(t, strings.has_suffix(head, "\r\n\r\n"), "the head ends once")
	buf: [128]u8
	testing.expect(t, cli_send(&c, masked_text(buf[:], "short")))
	expect_text_frame(t, &c, "short")
	// The limit of this route is 16 bytes: a longer message closes with 1009.
	testing.expect(t, cli_send(&c, masked_text(buf[:], "this one is longer than sixteen")))
	testing.expect_value(t, expect_close_frame(t, &c), 1009)
}

@(test)
test_adopt_route_deflate_override :: proc(t: ^testing.T) {
	// The server has deflate off; a route can turn it on.
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	ext := "Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover\r\n"
	c, ok := dial(t, m.port)
	if !ok {
		return
	}
	req := ws_deflate_request("/ws/deflate", ext)
	defer delete(req)
	testing.expect(t, cli_send_str(&c, req))
	buf: [1024]u8
	head, hok := cli_head(&c, buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "101 answer")
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Extensions: permessage-deflate"), "the route turned deflate on")
	cli_close(&c)
	// The server has deflate on; a route can turn it off.
	m2: Mix
	m2.deflate = true
	if !start_mix(t, &m2) {
		return
	}
	defer stop_mix(&m2)
	c2, ok2 := dial(t, m2.port)
	if !ok2 {
		return
	}
	req2 := ws_deflate_request("/ws/nodeflate", ext)
	defer delete(req2)
	testing.expect(t, cli_send_str(&c2, req2))
	head, hok = cli_head(&c2, buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "101 answer")
	testing.expect(t, !strings.contains(head, "Sec-WebSocket-Extensions"), "the route turned deflate off")
	cli_close(&c2)
}

@(test)
test_adopt_shared_compressed_publish :: proc(t: ^testing.T) {
	m: Mix
	m.deflate = true
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	ext := "Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover\r\n"
	a, head_a, ok_a := raw_deflate_open(t, m.port, "/ws/room", ext)
	defer delete(head_a)
	b, head_b, ok_b := raw_deflate_open(t, m.port, "/ws/room", ext)
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer cli_close(&a)
	defer cli_close(&b)
	testing.expect(t, strings.contains(head_a, "Sec-WebSocket-Extensions: permessage-deflate"), "deflate negotiated")
	status, body := http_get(t, m.port, "/publish")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, body, "2")
	payload_a, payload_b: [1024]u8
	op_a, na, rsv1_a, ra := read_frame_ex(&a, payload_a[:])
	op_b, nb, rsv1_b, rb := read_frame_ex(&b, payload_b[:])
	testing.expect(t, ra && rb && op_a == 1 && op_b == 1, "text frames arrive")
	testing.expect(t, rsv1_a && rsv1_b, "the shared frame is compressed")
	testing.expect_value(t, na, nb)
	testing.expect_value(t, string(payload_a[:na]), string(payload_b[:nb]))
	plain, derr := wc.decompress_permessage(payload_a[:na], 1024, context.allocator)
	defer delete(plain)
	testing.expect_value(t, derr, wc.Error.None)
	testing.expect_value(t, string(plain), "from-http")
	testing.expect(t, wait_for(&m.shared_released, 1), "shared frames released once")
}

@(private)
raw_deflate_open :: proc(t: ^testing.T, port: int, path, extra: string) -> (c: Cli, head: string, ok: bool) {
	c, ok = dial(t, port)
	if !ok {
		return
	}
	req := ws_deflate_request(path, extra)
	defer delete(req)
	testing.expect(t, cli_send_str(&c, req))
	buf := make([]u8, 1024)
	defer delete(buf)
	text, hok := cli_head(&c, buf)
	head = strings.clone(text)
	testing.expectf(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "no 101: %q", head)
	return c, head, hok
}

@(private)
ws_deflate_request :: proc(path, extra: string) -> string {
	return fmt.aprintf(
		"GET %s HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n%s\r\n",
		path, KEY, extra,
	)
}

// ---------------- close ----------------

@(test)
test_close_from_the_client :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, head, ok := ws_open(t, m.port, "/ws/echo")
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&c)
	buf: [64]u8
	payload := []u8{0x03, 0xe8}
	testing.expect(t, cli_send(&c, masked_frame(buf[:], .Close, payload)))
	testing.expect_value(t, expect_close_frame(t, &c), 1000)
	testing.expect(t, wait_for(&m.closes, 1), "on_close ran")
	testing.expect_value(t, sync.atomic_load(&m.last_code), 1000)
}

@(test)
test_close_from_the_server :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	a, head_a, ok_a := ws_open(t, m.port, "/ws/echo")
	defer delete(head_a)
	b, head_b, ok_b := ws_open(t, m.port, "/ws/echo")
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer cli_close(&a)
	defer cli_close(&b)
	status, body := http_get(t, m.port, "/close-all")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, expect_close_frame(t, &a), 1001)
	testing.expect_value(t, expect_close_frame(t, &b), 1001)
	// Both answer; the server then ends the sockets.
	buf: [64]u8
	payload := []u8{0x03, 0xe9}
	testing.expect(t, cli_send(&a, masked_frame(buf[:], .Close, payload)))
	testing.expect(t, cli_send(&b, masked_frame(buf[:], .Close, payload)))
	testing.expect(t, wait_for(&m.closes, 2), "both on_close ran")
	testing.expect_value(t, sync.atomic_load(&m.last_code), 1001)
}

@(test)
test_close_when_the_client_does_not_answer :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, head, ok := ws_open(t, m.port, "/ws/echo")
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&c)
	status, body := http_get(t, m.port, "/close-all")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, expect_close_frame(t, &c), 1001)
	// No answer: the close timeout (one second, rounded up to the 4-second tick) ends the socket.
	start := time.tick_now()
	for sync.atomic_load(&m.closes) == 0 && time.tick_diff(start, time.tick_now()) < 9 * time.Second {
		time.sleep(20 * time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&m.closes), 1)
}

@(test)
test_client_that_vanishes :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, head, ok := ws_open(t, m.port, "/ws/echo")
	defer delete(head)
	if !ok {
		return
	}
	// Gone without a close frame.
	cli_close(&c)
	testing.expect(t, wait_for(&m.closes, 1), "on_close ran")
	testing.expect_value(t, sync.atomic_load(&m.last_code), 1006)
	status, body := http_get(t, m.port, "/count")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, body, "http=1 ws=0")
}

@(test)
test_connection_closed_inside_on_open :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, ok := dial(t, m.port)
	if !ok {
		return
	}
	defer cli_close(&c)
	req := upgrade_request("/ws/closing")
	defer delete(req)
	testing.expect(t, cli_send_str(&c, req))
	testing.expect(t, wait_for(&m.closes, 1), "on_close ran")
	testing.expect_value(t, sync.atomic_load(&m.adopt_err), int(Error.Closed))
	// The server is still fine.
	status, body := http_get(t, m.port, "/count")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, body, "http=1 ws=0")
}

@(test)
test_drain_with_open_websockets :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	ws, head, ok := ws_open(t, m.port, "/ws/echo")
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&ws)
	idle, iok := dial(t, m.port)
	if !iok {
		return
	}
	defer cli_close(&idle)
	testing.expect(t, cli_send_str(&idle, "GET /hello HTTP/1.1\r\nHost: x\r\n\r\n"))
	buf: [512]u8
	_, _ = cli_head(&idle, buf[:])
	body: [5]u8
	testing.expect(t, cli_read_exact(&idle, body[:]))
	testing.expect_value(t, hs.server_drain(&m.http), loop.Error.None)
	// The idle HTTP connection ends at once. The WebSocket is not touched by the HTTP drain.
	_, more := cli_byte(&idle)
	testing.expect(t, !more, "the HTTP connection is closed")
	frame: [64]u8
	testing.expect(t, cli_send(&ws, masked_text(frame[:], "still")))
	expect_text_frame(t, &ws, "still")
	testing.expect(t, !sync.sema_wait_with_timeout(&m.done, 100 * time.Millisecond), "the loop waits for the WebSocket")
	// The application closes the WebSockets, as the README says.
	testing.expect_value(t, defer_close_all(&m), loop.Error.None)
	testing.expect_value(t, expect_close_frame(t, &ws), 1001)
	payload := []u8{0x03, 0xe9}
	testing.expect(t, cli_send(&ws, masked_frame(frame[:], .Close, payload)))
	ended := sync.sema_wait_with_timeout(&m.done, 5 * time.Second)
	testing.expect(t, ended, "the loop ends when the last WebSocket is gone")
	if ended {
		stop_mix_ended(&m)
	}
	testing.expect_value(t, sync.atomic_load(&m.closes), 1)
}
