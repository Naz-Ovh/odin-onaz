package ono_middleware_tests

import "onaz:ono"
import "core:mem"
import "core:net"
import "core:testing"
import "core:time"
import "onaz:net/http/parse"
import loop "onaz:net/loop"

// Shared helpers for the whole-app middleware tests in this package.

Test_State :: struct {
	name:    string,
	hits:    int,
	counter: int,
	log:     [64]u8,
	log_len: int,
}

@(private)
eq_ci_test :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@(private)
contains_sub :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(haystack) {
		return false
	}
	for i in 0 ..= len(haystack) - len(needle) {
		if haystack[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

Socket_Client :: struct {
	sock: net.TCP_Socket,
	buf:  [8192]u8,
	pos:  int,
	end:  int,
	open: bool,
}

@(private)
client_dial :: proc(port: int) -> (Socket_Client, bool) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return {}, false
	}
	_ = net.set_option(sock, .Receive_Timeout, 3 * time.Second)
	return Socket_Client{sock = sock, open = true}, true
}

@(private)
client_close :: proc(c: ^Socket_Client) {
	if c.open {
		net.close(c.sock)
		c.open = false
	}
}

@(private)
client_send_str :: proc(c: ^Socket_Client, data: string) -> bool {
	bytes := transmute([]u8)data
	sent := 0
	for sent < len(bytes) {
		n, err := net.send_tcp(c.sock, bytes[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

@(private)
client_fill :: proc(c: ^Socket_Client) -> bool {
	if c.pos < c.end {
		return true
	}
	c.pos = 0
	c.end = 0
	n, err := net.recv_tcp(c.sock, c.buf[:])
	if err != nil || n <= 0 {
		return false
	}
	c.end = n
	return true
}

@(private)
client_read_byte :: proc(c: ^Socket_Client) -> (u8, bool) {
	if !client_fill(c) {
		return 0, false
	}
	b := c.buf[c.pos]
	c.pos += 1
	return b, true
}

@(private)
client_read_exact :: proc(c: ^Socket_Client, out: []u8) -> bool {
	written := 0
	for written < len(out) {
		if !client_fill(c) {
			return false
		}
		take := min(len(out) - written, c.end - c.pos)
		copy(out[written:written + take], c.buf[c.pos:c.pos + take])
		c.pos += take
		written += take
	}
	return true
}

@(private)
client_read_line :: proc(c: ^Socket_Client, out: []u8) -> (int, bool) {
	n := 0
	for {
		b, ok := client_read_byte(c)
		if !ok {
			return n, false
		}
		if b == '\n' {
			return n, true
		}
		if b == '\r' {
			continue
		}
		if n >= len(out) {
			return n, false
		}
		out[n] = b
		n += 1
	}
}

@(private)
parse_hex_size :: proc(line: string) -> (int, bool) {
	digits := len(line)
	for i in 0 ..< len(line) {
		if line[i] == ';' {
			digits = i
			break
		}
	}
	if digits == 0 {
		return 0, false
	}
	v: u64 = 0
	for i in 0 ..< digits {
		ch := line[i]
		d: u64
		switch {
		case ch >= '0' && ch <= '9':
			d = u64(ch - '0')
		case ch >= 'a' && ch <= 'f':
			d = u64(ch - 'a' + 10)
		case ch >= 'A' && ch <= 'F':
			d = u64(ch - 'A' + 10)
		case:
			return 0, false
		}
		if v > (max(u64) - d) / 16 {
			return 0, false
		}
		v = v * 16 + d
	}
	if v > u64(max(int)) {
		return 0, false
	}
	return int(v), true
}

Test_Response :: struct {
	head:     [2048]u8,
	head_len: int,
	body:     [8192]u8,
	body_len: int,
	status:   int,
	ok:       bool,
}

@(private)
raw_request :: proc(port: int, raw: string) -> (res: Test_Response) {
	c, ok := client_dial(port)
	if !ok {
		return res
	}
	defer client_close(&c)
	if !client_send_str(&c, raw) {
		return res
	}
	for {
		b, rok := client_read_byte(&c)
		if !rok {
			return res
		}
		if res.head_len >= len(res.head) {
			return res
		}
		res.head[res.head_len] = b
		res.head_len += 1
		if res.head_len >= 4 &&
		   res.head[res.head_len - 4] == '\r' && res.head[res.head_len - 3] == '\n' &&
		   res.head[res.head_len - 2] == '\r' && res.head[res.head_len - 1] == '\n' {
			break
		}
	}
	line: parse.Response_Line
	hdrs: [32]parse.Header
	_, st := parse.parse_response(res.head[:res.head_len], &line, hdrs[:])
	if st != .Complete {
		return res
	}
	res.status = int(line.status)
	if v, has_te := parse.header_get(hdrs[:line.header_count], "Transfer-Encoding"); has_te {
		if contains_sub(v, "chunked") {
			for {
				ln_buf: [128]u8
				ln, lok := client_read_line(&c, ln_buf[:])
				if !lok {
					return res
				}
				size, sok := parse_hex_size(string(ln_buf[:ln]))
				if !sok {
					return res
				}
				if size == 0 {
					for {
						tbuf: [128]u8
						tl, tok := client_read_line(&c, tbuf[:])
						if !tok {
							return res
						}
						if tl == 0 {
							res.ok = true
							return res
						}
					}
				}
				if res.body_len + size > len(res.body) {
					return res
				}
				if !client_read_exact(&c, res.body[res.body_len:res.body_len + size]) {
					return res
				}
				res.body_len += size
				crlf: [2]u8
				if !client_read_exact(&c, crlf[:]) || crlf[0] != '\r' || crlf[1] != '\n' {
					return res
				}
			}
		}
	}
	cl := 0
	if v, has_cl := parse.header_get(hdrs[:line.header_count], "Content-Length"); has_cl {
		parsed, pok := parse.parse_u64_decimal(v)
		if !pok || parsed > u64(len(res.body)) {
			return res
		}
		cl = int(parsed)
	}
	if cl > 0 && !client_read_exact(&c, res.body[:cl]) {
		return res
	}
	res.body_len = cl
	res.ok = true
	return res
}

@(private)
resp_header :: proc(r: ^Test_Response, name: string) -> (string, bool) {
	line: parse.Response_Line
	hdrs: [32]parse.Header
	_, st := parse.parse_response(r.head[:r.head_len], &line, hdrs[:])
	if st != .Complete {
		return "", false
	}
	return parse.header_get(hdrs[:line.header_count], name)
}

@(private)
resp_header_count :: proc(r: ^Test_Response, name: string) -> int {
	line: parse.Response_Line
	hdrs: [32]parse.Header
	_, st := parse.parse_response(r.head[:r.head_len], &line, hdrs[:])
	if st != .Complete {
		return 0
	}
	count := 0
	for i in 0 ..< line.header_count {
		if eq_ci_test(hdrs[i].name, name) {
			count += 1
		}
	}
	return count
}

@(private)
expect_ok :: proc(t: ^testing.T, res: ^Test_Response, want_status: int, want_body: string) {
	testing.expectf(t, res.ok, "request failed (status=%d)", res.status)
	if !res.ok {
		return
	}
	testing.expectf(t, res.status == want_status, "status %d want %d", res.status, want_status)
	body := string(res.body[:res.body_len])
	testing.expectf(t, body == want_body, "body %q want %q", body, want_body)
}

@(private)
core_ok :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.text(200, "ok")
}

@(private)
core_start :: proc(t: ^testing.T, app: ^ono.App(Test_State)) -> (ono.Running_Server(Test_State), bool) {
	rs, err := ono.start(app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, loop.Error.None)
	return rs, err == .None
}

@(private)
core_get :: proc(port: int, path: string, extra := "") -> Test_Response {
	buf: [512]u8
	n := copy(buf[:], "GET ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	return raw_request(port, string(buf[:n]))
}

@(private)
core_skip_path :: proc(r: ^ono.Request) -> bool {
	return r.path == "/skip"
}

@(private)
core_bad_app :: proc(mw: ono.Middleware(Test_State)) -> (loop.Error, bool) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, mw)
	ono.get(&app, "/x", core_ok)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if err == .None {
		ono.stop(&rs)
	}
	return err, len(ono.app_error(&app)) > 0
}

@(private)
core_overwrite_stack :: #force_no_inline proc() -> int {
	junk: [4096]u8
	for &b, i in junk {
		b = u8(i * 7 + 1)
	}
	sum := 0
	for b in junk {
		sum += int(b)
	}
	return sum
}

@(private)
stream_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	if !ono.stream_begin(c, 200, "text/plain") {
		return ono.err(500, "begin failed")
	}
	_, _ = ono.write_str(c, "hello ")
	_, _ = ono.write(c, transmute([]u8)string("stream"))
	_ = ono.end(c)
	return ono.streamed()
}

// Fail_Alloc passes calls to its backing allocator until `limit` allocations or growths were made.
Fail_Alloc :: struct {
	backing: mem.Allocator,
	count:   int,
	limit:   int,
}

oa_fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	fa := cast(^Fail_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fa.count += 1
		if fa.count > fa.limit {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
