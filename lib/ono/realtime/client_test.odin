package realtime

import "core:net"
import "core:strings"
import "core:testing"
import "core:time"

// Rt_Cli is a small WebSocket test client over a real TCP socket.
Rt_Cli :: struct {
	sock:      net.TCP_Socket,
	inbuf:     [dynamic]u8,
	frame_buf: [dynamic]u8,
	closed:    bool,
}

// rt_dial opens one TCP connection to a test server.
rt_dial :: proc(t: ^testing.T, port: int) -> (c: Rt_Cli, ok: bool) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		testing.expectf(t, false, "dial failed: %v", err)
		return {}, false
	}
	_ = net.set_option(sock, .Receive_Timeout, 15 * time.Second)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	c = Rt_Cli{sock = sock}
	c.inbuf.allocator = context.allocator
	c.frame_buf.allocator = context.allocator
	return c, true
}

// rt_close_cli closes the socket once and frees the client buffers.
rt_close_cli :: proc(c: ^Rt_Cli) {
	if !c.closed {
		c.closed = true
		net.close(c.sock)
	}
	delete(c.inbuf)
	delete(c.frame_buf)
}

// rt_send_all writes all of data to the socket.
rt_send_all :: proc(c: ^Rt_Cli, data: []u8) -> bool {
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

// rt_fill reads one socket chunk into the incoming buffer.
rt_fill :: proc(c: ^Rt_Cli) -> bool {
	buf: [4096]u8
	n, err := net.recv_tcp(c.sock, buf[:])
	if err != nil || n <= 0 {
		return false
	}
	_, _ = append(&c.inbuf, ..buf[:n])
	return true
}

// rt_consume drops the first n incoming bytes.
rt_consume :: proc(c: ^Rt_Cli, n: int) {
	rest := len(c.inbuf) - n
	if rest > 0 {
		copy(c.inbuf[:], c.inbuf[n:])
	}
	_ = resize(&c.inbuf, rest)
}

// rt_open upgrades one connection and returns its client.
rt_open :: proc(t: ^testing.T, port: int, path: string) -> (c: Rt_Cli, ok: bool) {
	c, ok = rt_dial(t, port)
	if !ok {
		return c, false
	}
	req := strings.concatenate({
		"GET ", path, " HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n",
		"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
	})
	sent := rt_send_all(&c, transmute([]u8)req)
	delete(req)
	testing.expect(t, sent, "upgrade request sent")
	for len(c.inbuf) < 4 || !strings.contains(string(c.inbuf[:]), "\r\n\r\n") {
		if !rt_fill(&c) {
			testing.expect(t, false, "no upgrade answer")
			rt_close_cli(&c)
			return c, false
		}
	}
	end := strings.index(string(c.inbuf[:]), "\r\n\r\n") + 4
	head := string(c.inbuf[:end])
	testing.expectf(t, strings.has_prefix(head, "HTTP/1.1 101 "), "no 101: %q", head)
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="), "accept key")
	rt_consume(&c, end)
	return c, true
}

// rt_send_frame sends one masked client frame.
rt_send_frame :: proc(t: ^testing.T, c: ^Rt_Cli, opcode: u8, payload: []u8) {
	frame: [dynamic]u8
	frame.allocator = context.allocator
	defer delete(frame)
	append(&frame, 0x80 | opcode)
	if len(payload) < 126 {
		append(&frame, 0x80 | u8(len(payload)))
	} else if len(payload) < 65536 {
		append(&frame, 0x80 | 126, u8(len(payload) >> 8), u8(len(payload)))
	} else {
		append(&frame, 0x80 | 127)
		for shift := 56; shift >= 0; shift -= 8 {
			append(&frame, u8(len(payload) >> uint(shift)))
		}
	}
	mask := [4]u8{0x11, 0x22, 0x33, 0x44}
	append(&frame, ..mask[:])
	for b, i in payload {
		append(&frame, b ~ mask[i % 4])
	}
	testing.expect(t, rt_send_all(c, frame[:]), "frame sent")
}

// rt_send_text sends one masked text frame.
rt_send_text :: proc(t: ^testing.T, c: ^Rt_Cli, text: string) {
	rt_send_frame(t, c, 1, transmute([]u8)text)
}

// rt_read_frame reads one server frame. The payload stays valid until the next read.
rt_read_frame :: proc(c: ^Rt_Cli) -> (opcode: int, payload: []u8, ok: bool) {
	for {
		if len(c.inbuf) >= 2 {
			b0 := c.inbuf[0]
			b1 := c.inbuf[1]
			length := int(b1 & 0x7f)
			header := 2
			if length == 126 {
				if len(c.inbuf) < 4 {
					if !rt_fill(c) {
						return 0, nil, false
					}
					continue
				}
				length = int(c.inbuf[2]) << 8 | int(c.inbuf[3])
				header = 4
			} else if length == 127 {
				if len(c.inbuf) < 10 {
					if !rt_fill(c) {
						return 0, nil, false
					}
					continue
				}
				length = 0
				for i in 0 ..< 8 {
					length = length << 8 | int(c.inbuf[2 + i])
				}
				header = 10
				if length < 0 || length > 16 * 1024 * 1024 {
					return 0, nil, false
				}
			}
			if len(c.inbuf) < header + length {
				if !rt_fill(c) {
					return 0, nil, false
				}
				continue
			}
			clear(&c.frame_buf)
			_, _ = append(&c.frame_buf, ..c.inbuf[header:header + length])
			opcode = int(b0 & 0x0f)
			rt_consume(c, header + length)
			return opcode, c.frame_buf[:], true
		}
		if !rt_fill(c) {
			return 0, nil, false
		}
	}
}

// rt_next_text reads frames until one text frame arrives, skipping ping and pong.
rt_next_text :: proc(t: ^testing.T, c: ^Rt_Cli) -> string {
	for {
		opcode, payload, ok := rt_read_frame(c)
		testing.expect(t, ok, "a frame arrives")
		if !ok {
			return ""
		}
		if opcode == 9 || opcode == 10 {
			continue
		}
		testing.expectf(t, opcode == 1, "expected a text frame, got opcode %d", opcode)
		return string(payload)
	}
}

// rt_expect_text reads one text frame and compares it exactly.
rt_expect_text :: proc(t: ^testing.T, c: ^Rt_Cli, want: string, loc := #caller_location) {
	got := rt_next_text(t, c)
	testing.expect_value(t, got, want, loc = loc)
}

// rt_expect_contains reads one text frame and checks for one fixed part.
rt_expect_contains :: proc(t: ^testing.T, c: ^Rt_Cli, part: string, loc := #caller_location) {
	got := rt_next_text(t, c)
	testing.expectf(t, strings.contains(got, part), "frame %q does not contain %q", got, part, loc = loc)
}

// rt_expect_close reads frames until a close frame and returns its code.
rt_expect_close :: proc(t: ^testing.T, c: ^Rt_Cli) -> int {
	for {
		opcode, payload, ok := rt_read_frame(c)
		testing.expect(t, ok, "a close frame arrives")
		if !ok || opcode == 8 {
			if !ok || len(payload) < 2 {
				return 1005
			}
			return int(payload[0]) << 8 | int(payload[1])
		}
	}
}

// rt_wait_count waits until a test state counter reaches want.
rt_wait_count :: proc(check: proc(data: rawptr) -> bool, data: rawptr) -> bool {
	for _ in 0 ..< 400 {
		if check(data) {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return check(data)
}
