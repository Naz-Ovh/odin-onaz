package testws

import "core:net"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

// Cli is a small raw WebSocket client used by the realtime example tests.
Cli :: struct {
	sock:      net.TCP_Socket,
	inbuf:     [dynamic]u8,
	frame_buf: [dynamic]u8,
	closed:    bool,
}

KEY :: "dGhlIHNhbXBsZSBub25jZQ=="
ACCEPT :: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="

// open dials port and upgrades path; false when the handshake fails.
open :: proc(t: ^testing.T, port: int, path: string) -> (c: Cli, ok: bool) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		testing.expectf(t, false, "dial failed: %v", err)
		return {}, false
	}
	_ = net.set_option(sock, .Receive_Timeout, 5 * time.Second)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	c = Cli{sock = sock}
	c.inbuf.allocator = context.allocator
	c.frame_buf.allocator = context.allocator
	req := strings.concatenate({
		"GET ", path, " HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n",
		"Sec-WebSocket-Key: ", KEY, "\r\nSec-WebSocket-Version: 13\r\n\r\n",
	})
	sent := send_all(&c, transmute([]u8)req)
	delete(req)
	testing.expect(t, sent, "upgrade request sent")
	for len(c.inbuf) < 4 || !strings.contains(string(c.inbuf[:]), "\r\n\r\n") {
		if !fill(&c) {
			testing.expect(t, false, "no upgrade answer")
			close(&c)
			return c, false
		}
	}
	end := strings.index(string(c.inbuf[:]), "\r\n\r\n") + 4
	head := string(c.inbuf[:end])
	testing.expectf(t, strings.has_prefix(head, "HTTP/1.1 101 "), "no 101: %q", head)
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Accept: " + ACCEPT), "accept key")
	consume(&c, end)
	return c, true
}

// close closes the socket once and frees the client buffers.
close :: proc(c: ^Cli) {
	if c.closed {
		return
	}
	c.closed = true
	net.close(c.sock)
	delete(c.inbuf)
	delete(c.frame_buf)
}

// set_timeout_ms sets the receive timeout of c in milliseconds.
set_timeout_ms :: proc(c: ^Cli, ms: int) {
	_ = net.set_option(c.sock, .Receive_Timeout, time.Duration(ms) * time.Millisecond)
}

// send_all writes all of data to the socket.
send_all :: proc(c: ^Cli, data: []u8) -> bool {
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

// fill reads one socket chunk into the incoming buffer.
fill :: proc(c: ^Cli) -> bool {
	buf: [4096]u8
	n, err := net.recv_tcp(c.sock, buf[:])
	if err != nil || n <= 0 {
		return false
	}
	_, _ = append(&c.inbuf, ..buf[:n])
	return true
}

// consume drops the first n incoming bytes.
consume :: proc(c: ^Cli, n: int) {
	rest := len(c.inbuf) - n
	if rest > 0 {
		copy(c.inbuf[:], c.inbuf[n:])
	}
	_ = resize(&c.inbuf, rest)
}

// send_frame sends one masked client frame.
send_frame :: proc(t: ^testing.T, c: ^Cli, opcode: u8, payload: []u8) {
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
	testing.expect(t, send_all(c, frame[:]), "frame sent")
}

// send_text sends one masked text frame.
send_text :: proc(t: ^testing.T, c: ^Cli, text: string) {
	send_frame(t, c, 1, transmute([]u8)text)
}

// send_binary sends one masked binary frame.
send_binary :: proc(t: ^testing.T, c: ^Cli, payload: []u8) {
	send_frame(t, c, 2, payload)
}

// read_frame reads one server frame; payload is valid until the next read.
read_frame :: proc(c: ^Cli) -> (opcode: int, payload: []u8, ok: bool) {
	for {
		if len(c.inbuf) >= 2 {
			b0 := c.inbuf[0]
			b1 := c.inbuf[1]
			length := int(b1 & 0x7f)
			header := 2
			if length == 126 {
				if len(c.inbuf) < 4 {
					if !fill(c) {
						return 0, nil, false
					}
					continue
				}
				length = int(c.inbuf[2]) << 8 | int(c.inbuf[3])
				header = 4
			} else if length == 127 {
				if len(c.inbuf) < 10 {
					if !fill(c) {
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
				if !fill(c) {
					return 0, nil, false
				}
				continue
			}
			clear(&c.frame_buf)
			_, _ = append(&c.frame_buf, ..c.inbuf[header:header + length])
			opcode = int(b0 & 0x0f)
			consume(c, header + length)
			return opcode, c.frame_buf[:], true
		}
		if !fill(c) {
			return 0, nil, false
		}
	}
}

// next_text clones the next text frame (ping and pong skipped); caller deletes it.
next_text :: proc(t: ^testing.T, c: ^Cli) -> string {
	text, ok := try_next_text(c)
	testing.expect(t, ok, "a text frame arrives")
	if !ok {
		return ""
	}
	return text
}

// try_next_text clones the next text frame, or returns false on timeout or close.
try_next_text :: proc(c: ^Cli) -> (string, bool) {
	for {
		opcode, payload, ok := read_frame(c)
		if !ok {
			return "", false
		}
		if opcode == 9 || opcode == 10 {
			continue
		}
		if opcode != 1 {
			return "", false
		}
		return strings.clone(string(payload)), true
	}
}

// until_text reads text frames until one contains needle and returns a clone of it; caller deletes it.
until_text :: proc(t: ^testing.T, c: ^Cli, needle: string, max_frames := 200) -> string {
	for _ in 0 ..< max_frames {
		opcode, payload, ok := read_frame(c)
		testing.expect(t, ok, "a frame arrives while waiting")
		if !ok {
			return ""
		}
		if opcode == 9 || opcode == 10 {
			continue
		}
		testing.expectf(t, opcode == 1, "expected a text frame, got opcode %d", opcode)
		if strings.contains(string(payload), needle) {
			return strings.clone(string(payload))
		}
	}
	testing.expectf(t, false, "frame containing %q did not arrive", needle)
	return ""
}

// field_u64 reads one unsigned field of a flat frame.
field_u64 :: proc(text: string, field: string) -> (u64, bool) {
	key := strings.concatenate({`"`, field, `":`})
	defer delete(key)
	idx := strings.index(text, key)
	if idx < 0 {
		return 0, false
	}
	rest := text[idx + len(key):]
	end := 0
	for end < len(rest) && rest[end] >= '0' && rest[end] <= '9' {
		end += 1
	}
	if end == 0 {
		return 0, false
	}
	return strconv.parse_u64_of_base(rest[:end], 10)
}

// field_i64 reads one signed field of a flat frame.
field_i64 :: proc(text: string, field: string) -> (i64, bool) {
	if n, ok := field_u64(text, field); ok {
		return i64(n), true
	}
	key := strings.concatenate({`"`, field, `":-`})
	defer delete(key)
	idx := strings.index(text, key)
	if idx < 0 {
		return 0, false
	}
	rest := text[idx + len(key):]
	end := 0
	for end < len(rest) && rest[end] >= '0' && rest[end] <= '9' {
		end += 1
	}
	if end == 0 {
		return 0, false
	}
	m, mok := strconv.parse_i64_of_base(rest[:end], 10)
	return -m, mok
}

// string_field returns the raw contents of one string field (no escapes in test data).
string_field :: proc(text: string, field: string) -> (string, bool) {
	key := strings.concatenate({`"`, field, `":"`})
	defer delete(key)
	idx := strings.index(text, key)
	if idx < 0 {
		return "", false
	}
	rest := text[idx + len(key):]
	end := strings.index(rest, `"`)
	if end < 0 {
		return "", false
	}
	return rest[:end], true
}

// http_request sends one raw HTTP request and returns status and cloned body; caller deletes body.
http_request :: proc(t: ^testing.T, port: int, request: string) -> (status: int, body: string) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		testing.expectf(t, false, "dial failed: %v", err)
		return 0, ""
	}
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 5 * time.Second)
	raw := transmute([]u8)request
	sent := 0
	for sent < len(raw) {
		n, werr := net.send_tcp(sock, raw[sent:])
		if werr != nil || n <= 0 {
			testing.expectf(t, false, "send failed: %v", werr)
			return 0, ""
		}
		sent += n
	}
	buf: [dynamic]u8
	buf.allocator = context.allocator
	defer delete(buf)
	chunk: [4096]u8
	for {
		n, rerr := net.recv_tcp(sock, chunk[:])
		if rerr != nil || n <= 0 {
			break
		}
		_, _ = append(&buf, ..chunk[:n])
		if http_complete(buf[:]) {
			break
		}
	}
	head_end := strings.index(string(buf[:]), "\r\n\r\n")
	if head_end < 0 {
		testing.expectf(t, false, "no HTTP head in %q", string(buf[:]))
		return 0, ""
	}
	head := string(buf[:head_end])
	if len(head) >= 12 {
		for ch in head[9:12] {
			status = status * 10 + int(ch - '0')
		}
	}
	rest := buf[head_end + 4:]
	if strings.contains(head, "Transfer-Encoding: chunked") {
		return status, strings.clone(string(dechunk(rest)))
	}
	if idx := strings.index(head, "Content-Length: "); idx >= 0 {
		field := head[idx + 16:]
		end := 0
		for end < len(field) && field[end] >= '0' && field[end] <= '9' {
			end += 1
		}
		n64, pok := strconv.parse_i64_of_base(field[:end], 10)
		if pok && n64 >= 0 && n64 <= i64(len(rest)) {
			rest = rest[:n64]
		}
	}
	return status, strings.clone(string(rest))
}

// http_complete tells whether buf already holds a whole HTTP answer.
http_complete :: proc(buf: []u8) -> bool {
	head_end := strings.index(string(buf), "\r\n\r\n")
	if head_end < 0 {
		return false
	}
	head := string(buf[:head_end])
	rest := buf[head_end + 4:]
	if strings.contains(head, "Transfer-Encoding: chunked") {
		return strings.contains(string(rest), "\r\n0\r\n\r\n")
	}
	if idx := strings.index(head, "Content-Length: "); idx >= 0 {
		field := head[idx + 16:]
		end := 0
		for end < len(field) && field[end] >= '0' && field[end] <= '9' {
			end += 1
		}
		n64, pok := strconv.parse_i64_of_base(field[:end], 10)
		return pok && i64(len(rest)) >= n64
	}
	return false
}

// dechunk decodes a chunked body; the result is valid until the input is freed.
dechunk :: proc(data: []u8) -> []u8 {
	out := data[:0]
	i := 0
	for i < len(data) {
		nl := strings.index(string(data[i:]), "\r\n")
		if nl < 0 {
			break
		}
		size, pok := strconv.parse_u64_of_base(string(data[i:i + nl]), 16)
		if !pok || size == 0 {
			break
		}
		start := i + nl + 2
		if start + int(size) > len(data) {
			break
		}
		copy(out[len(out):len(out) + int(size)], data[start:start + int(size)])
		out = out[:len(out) + int(size)]
		i = start + int(size) + 2
	}
	return out
}

// http_get sends one GET and returns status and cloned body; caller deletes body.
http_get :: proc(t: ^testing.T, port: int, path: string) -> (int, string) {
	req := strings.concatenate({"GET ", path, " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"})
	defer delete(req)
	return http_request(t, port, req)
}

// http_post sends one POST with a JSON body; caller deletes the returned body.
http_post :: proc(t: ^testing.T, port: int, path: string, body_text: string) -> (int, string) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	_ = strings.write_string(&b, "POST ")
	_ = strings.write_string(&b, path)
	_ = strings.write_string(&b, " HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: ")
	_ = strings.write_int(&b, len(body_text))
	_ = strings.write_string(&b, "\r\n\r\n")
	_ = strings.write_string(&b, body_text)
	return http_request(t, port, strings.to_string(b))
}

// wait_until polls check until it holds or the deadline passes.
wait_until :: proc(t: ^testing.T, check: proc(data: rawptr) -> bool, data: rawptr) -> bool {
	deadline := time.tick_now()
	for !check(data) && time.tick_since(deadline) < 10 * time.Second {
		time.sleep(5 * time.Millisecond)
	}
	ok := check(data)
	testing.expect(t, ok, "wait deadline passed")
	return ok
}
