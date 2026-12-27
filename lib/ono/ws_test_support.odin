package ono

import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import wc "onaz:net/ws/codec"

@(private)
WS_TEST_KEY :: "dGhlIHNhbXBsZSBub25jZQ=="
@(private)
WS_TEST_ACCEPT :: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="

@(private)
Ws_Test_Cli :: struct {
	sock: net.TCP_Socket,
	buf:  [4096]u8,
	pos:  int,
	end:  int,
	closed: bool,
}

@(private)
ws_test_dial :: proc(t: ^testing.T, port: int) -> (c: Ws_Test_Cli, ok: bool) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		testing.expectf(t, false, "dial failed: %v", err)
		return {}, false
	}
	_ = net.set_option(sock, .Receive_Timeout, 15 * time.Second)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	return Ws_Test_Cli{sock = sock}, true
}

@(private)
ws_test_close :: proc(c: ^Ws_Test_Cli) {
	// A second close would hit the socket of another test that got the same number.
	if c.closed {
		return
	}
	c.closed = true
	net.close(c.sock)
}

@(private)
ws_test_send :: proc(c: ^Ws_Test_Cli, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(c.sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

@(private)
ws_test_send_str :: proc(c: ^Ws_Test_Cli, s: string) -> bool {
	return ws_test_send(c, transmute([]u8)s)
}

@(private)
ws_test_byte :: proc(c: ^Ws_Test_Cli) -> (u8, bool) {
	if c.pos >= c.end {
		c.pos = 0
		n, err := net.recv_tcp(c.sock, c.buf[:])
		if err != nil || n <= 0 {
			c.end = 0
			return 0, false
		}
		c.end = n
	}
	b := c.buf[c.pos]
	c.pos += 1
	return b, true
}

@(private)
ws_test_read_exact :: proc(c: ^Ws_Test_Cli, out: []u8) -> bool {
	for i in 0 ..< len(out) {
		b, ok := ws_test_byte(c)
		if !ok {
			return false
		}
		out[i] = b
	}
	return true
}

@(private)
ws_test_head :: proc(c: ^Ws_Test_Cli, out: []u8) -> (head: string, ok: bool) {
	n := 0
	for n < len(out) {
		b, bok := ws_test_byte(c)
		if !bok {
			return string(out[:n]), false
		}
		out[n] = b
		n += 1
		if n >= 4 && string(out[n - 4:n]) == "\r\n\r\n" {
			return string(out[:n]), true
		}
	}
	return string(out[:n]), false
}

@(private)
ws_test_upgrade_request :: proc(path: string, extra := "", host := "x") -> string {
	b := strings.builder_make()
	strings.write_string(&b, "GET ")
	strings.write_string(&b, path)
	strings.write_string(&b, " HTTP/1.1\r\nHost: ")
	strings.write_string(&b, host)
	strings.write_string(&b, "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ")
	strings.write_string(&b, WS_TEST_KEY)
	strings.write_string(&b, "\r\nSec-WebSocket-Version: 13\r\n")
	strings.write_string(&b, extra)
	strings.write_string(&b, "\r\n")
	return strings.to_string(b)
}

// ws_test_open upgrades a connection and returns its 101 head. first is sent behind the head.
@(private)
ws_test_open :: proc(t: ^testing.T, port: int, path: string, first: []u8 = nil, extra := "", host := "x") -> (c: Ws_Test_Cli, head: string, ok: bool) {
	c, ok = ws_test_dial(t, port)
	if !ok {
		return
	}
	req := ws_test_upgrade_request(path, extra, host)
	defer delete(req)
	whole := make([]u8, len(req) + len(first))
	defer delete(whole)
	copy(whole, transmute([]u8)req)
	copy(whole[len(req):], first)
	testing.expect(t, ws_test_send(&c, whole))
	buf := make([]u8, 2048)
	defer delete(buf)
	text, hok := ws_test_head(&c, buf)
	head = strings.clone(text)
	testing.expectf(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "no 101: %q", head)
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Accept: " + WS_TEST_ACCEPT), "accept key")
	return c, head, hok
}

@(private)
ws_test_masked_frame :: proc(buf: []u8, opcode: wc.Opcode, payload: []u8) -> []u8 {
	return ws_test_masked_ex(buf, opcode, payload, true)
}

@(private)
ws_test_masked_ex :: proc(buf: []u8, opcode: wc.Opcode, payload: []u8, fin: bool) -> []u8 {
	n, _ := wc.encode_frame_ex(buf, opcode, payload, fin, false, [4]u8{0x11, 0x22, 0x33, 0x44}, true)
	return buf[:n]
}

@(private)
ws_test_masked_text :: proc(buf: []u8, text: string) -> []u8 {
	return ws_test_masked_frame(buf, .Text, transmute([]u8)text)
}

@(private)
ws_test_masked_binary :: proc(buf: []u8, data: []u8) -> []u8 {
	return ws_test_masked_frame(buf, .Binary, data)
}

@(private)
ws_test_read_frame :: proc(c: ^Ws_Test_Cli, payload: []u8) -> (opcode: u8, n: int, fin: bool, rsv1: bool, ok: bool) {
	b0, ok0 := ws_test_byte(c)
	b1, ok1 := ws_test_byte(c)
	if !ok0 || !ok1 {
		return 0, 0, false, false, false
	}
	length := int(b1 & 0x7f)
	if length == 126 {
		hi, _ := ws_test_byte(c)
		lo, lok := ws_test_byte(c)
		if !lok {
			return 0, 0, false, false, false
		}
		length = int(hi) << 8 | int(lo)
	}
	if length > len(payload) || !ws_test_read_exact(c, payload[:length]) {
		return 0, 0, false, false, false
	}
	return b0 & 0x0f, length, b0 & 0x80 != 0, b0 & 0x40 != 0, true
}

@(private)
ws_test_expect_text :: proc(t: ^testing.T, c: ^Ws_Test_Cli, want: string, loc := #caller_location) {
	payload: [1024]u8
	opcode, n, _, _, ok := ws_test_read_frame(c, payload[:])
	testing.expect(t, ok, "a frame arrives", loc = loc)
	testing.expect_value(t, opcode, u8(1), loc = loc)
	testing.expect_value(t, string(payload[:n]), want, loc = loc)
}

@(private)
ws_test_expect_binary :: proc(t: ^testing.T, c: ^Ws_Test_Cli, want: []u8, loc := #caller_location) {
	payload: [1024]u8
	opcode, n, _, _, ok := ws_test_read_frame(c, payload[:])
	testing.expect(t, ok, "a frame arrives", loc = loc)
	testing.expect_value(t, opcode, u8(2), loc = loc)
	testing.expect_value(t, string(payload[:n]), string(want), loc = loc)
}

@(private)
ws_test_expect_close :: proc(t: ^testing.T, c: ^Ws_Test_Cli, loc := #caller_location) -> int {
	payload: [256]u8
	opcode, n, _, _, ok := ws_test_read_frame(c, payload[:])
	testing.expect(t, ok, "a close frame arrives", loc = loc)
	testing.expect_value(t, opcode, u8(8), loc = loc)
	if n < 2 {
		return 1005
	}
	return int(payload[0]) << 8 | int(payload[1])
}

@(private)
ws_test_http_get :: proc(t: ^testing.T, port: int, path: string, extra_headers := "") -> (status: int, body: string) {
	c, ok := ws_test_dial(t, port)
	if !ok {
		return 0, ""
	}
	defer ws_test_close(&c)
	req := strings.concatenate({"GET ", path, " HTTP/1.1\r\nHost: x\r\n", extra_headers, "Connection: close\r\n\r\n"})
	defer delete(req)
	testing.expect(t, ws_test_send_str(&c, req))
	head_buf: [2048]u8
	head, hok := ws_test_head(&c, head_buf[:])
	testing.expect(t, hok, "answer head")
	if len(head) >= 12 {
		for ch in head[9:12] {
			status = status * 10 + int(ch - '0')
		}
	}
	idx := strings.index(head, "Content-Length: ")
	length := 0
	if idx >= 0 {
		for ch in head[idx + 16:] {
			if ch < '0' || ch > '9' {
				break
			}
			length = length * 10 + int(ch - '0')
		}
	}
	data := make([]u8, length)
	defer delete(data)
	testing.expect(t, ws_test_read_exact(&c, data))
	return status, strings.clone(string(data))
}

@(private)
ws_test_wait_until :: proc(check: proc(data: rawptr) -> bool, data: rawptr) -> bool {
	for _ in 0 ..< 600 {
		if check(data) {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return check(data)
}
