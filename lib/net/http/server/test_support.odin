package server

import "core:mem"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

@(private)
Test_Server :: struct {
	t:      ^testing.T,
	srv:    Server,
	options:   Server_Options,
	allocator: mem.Allocator,
	port:      int,
	ready:  int,
	err:    loop.Error,
	thread: ^thread.Thread,
	done:   sync.Sema, // Posted by the server thread when server_run has returned and the server is gone.
}

@(private)
test_server_worker :: proc (data: rawptr) {
	ts := cast(^Test_Server)data
	allocator := ts.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	ts.err = server_init(&ts.srv, ts.options, allocator)
	if ts.err == .None {
		ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
		ts.err = server_listen(&ts.srv, ep, false)
	}
	if ts.err == .None {
		port, perr := server_local_port(&ts.srv)
		if perr != .None {
			ts.err = perr
		} else {
			ts.port = port
		}
	}
	// Seq_cst ready publish: ts.err and ts.port are visible to the test
	// thread after it observes ready == 1.
	sync.atomic_store(&ts.ready, 1)
	if ts.err == .None {
		ts.err = server_run(&ts.srv)
	}
	server_destroy(&ts.srv)
	sync.sema_post(&ts.done)
}

@(private)
start_server :: proc (t: ^testing.T, ts: ^Test_Server, options: Server_Options, allocator := context.allocator) -> bool {
	ts^ = Test_Server{t = t, options = options, allocator = allocator}
	ts.thread = thread.create_and_start_with_data(cast(rawptr)ts, test_server_worker)
	if ts.thread == nil {
		testing.expectf(t, false, "could not start server thread")
		return false
	}
	start := time.tick_now()
	for sync.atomic_load(&ts.ready) == 0 {
		if time.tick_diff(start, time.tick_now()) > 5 * time.Second {
			testing.expectf(t, false, "server did not become ready")
			return false
		}
		time.sleep(time.Millisecond)
	}
	if ts.err != .None {
		testing.expectf(t, ts.err == .None, "server setup failed: %v", ts.err)
		thread.join(ts.thread)
		thread.destroy(ts.thread)
		ts.thread = nil
		return false
	}
	return true
}

@(private)
stop_server :: proc (ts: ^Test_Server) {
	if ts.thread == nil {
		return
	}
	_ = server_stop(&ts.srv)
	thread.join(ts.thread)
	thread.destroy(ts.thread)
	ts.thread = nil
	testing.expect_value(ts.t, ts.err, .None)
}

@(private)
Test_Client :: struct {
	sock: net.TCP_Socket,
	buf:  [8192]u8,
	pos:  int,
	end:  int,
	open: bool,
}

@(private)
client_dial :: proc (t: ^testing.T, port: int) -> (c: Test_Client, ok: bool) {
	ep := net.Endpoint{address = net.IP4_Loopback, port = port}
	sock, err := net.dial_tcp(ep)
	if err != nil {
		testing.expectf(t, err == nil, "dial failed: %v", err)
		return {}, false
	}
	_ = net.set_option(sock, .Receive_Timeout, 5 * time.Second)
	return Test_Client{sock = sock, open = true}, true
}

@(private)
client_set_timeout :: proc (c: ^Test_Client, timeout: time.Duration) {
	_ = net.set_option(c.sock, .Receive_Timeout, timeout)
}

@(private)
client_close :: proc (c: ^Test_Client) {
	if c.open {
		net.close(c.sock)
		c.open = false
	}
}

@(private)
client_send :: proc (c: ^Test_Client, data: []u8) -> bool {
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
client_send_str :: proc (c: ^Test_Client, data: string) -> bool {
	return client_send(c, transmute([]u8)data)
}

@(private)
client_fill :: proc (c: ^Test_Client) -> bool {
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
client_read_byte :: proc (c: ^Test_Client) -> (byte, bool) {
	if !client_fill(c) {
		return 0, false
	}
	b := c.buf[c.pos]
	c.pos += 1
	return b, true
}

@(private)
client_read_exact :: proc (c: ^Test_Client, out: []u8) -> bool {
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
client_read_head :: proc (c: ^Test_Client, out: []u8) -> (int, bool) {
	n := 0
	for {
		b, ok := client_read_byte(c)
		if !ok {
			return n, false
		}
		if n >= len(out) {
			return n, false
		}
		out[n] = b
		n += 1
		if n >= 4 && out[n - 4] == '\r' && out[n - 3] == '\n' &&
		   out[n - 2] == '\r' && out[n - 1] == '\n' {
			return n, true
		}
	}
}

@(private)
Head_Info :: struct {
	status:         int,
	content_length: int,
	chunked:        bool,
}

@(private)
parse_test_head :: proc (head: []u8) -> (Head_Info, bool) {
	line: parse.Response_Line
	headers: [32]parse.Header
	_, status := parse.parse_response(head, &line, headers[:])
	if status != .Complete {
		return {}, false
	}
	info := Head_Info{status = int(line.status), content_length = -1}
	if v, ok := parse.header_get(headers[:line.header_count], "Content-Length"); ok {
		cl, parsed := parse.parse_u64_decimal(v)
		if !parsed || cl > u64(max(int)) {
			return {}, false
		}
		info.content_length = int(cl)
	}
	if v, ok := parse.header_get(headers[:line.header_count], "Transfer-Encoding"); ok {
		if has_ci_token(v, "chunked") {
			info.chunked = true
		}
	}
	return info, true
}

@(private)
client_read_head_info :: proc (c: ^Test_Client, head_out: []u8) -> (info: Head_Info, head_len: int, ok: bool) {
	head_len, ok = client_read_head(c, head_out)
	if !ok {
		return {}, head_len, false
	}
	info, ok = parse_test_head(head_out[:head_len])
	return info, head_len, ok
}

@(private)
client_read_line :: proc (c: ^Test_Client, out: []u8) -> (int, bool) {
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
client_read_chunked_body :: proc (c: ^Test_Client, body_out: []u8) -> (int, bool) {
	total := 0
	for {
		line_buf: [128]u8
		ln, ok := client_read_line(c, line_buf[:])
		if !ok {
			return total, false
		}
		line := string(line_buf[:ln])
		digits := len(line)
		for i in 0 ..< len(line) {
			if line[i] == ';' {
				digits = i
				break
			}
		}
		size: u64 = 0
		if digits == 0 {
			return total, false
		}
		for i in 0 ..< digits {
			ch := line[i]
			v: u64 = 0
			switch {
			case ch >= '0' && ch <= '9': v = u64(ch - '0')
			case ch >= 'a' && ch <= 'f': v = u64(ch - 'a' + 10)
			case ch >= 'A' && ch <= 'F': v = u64(ch - 'A' + 10)
			case: return total, false
			}
			if size > (max(u64) - v) / 16 {
				return total, false
			}
			size = size * 16 + v
		}
		if size == 0 {
			trailer_buf: [128]u8
			for {
				tlen, tok := client_read_line(c, trailer_buf[:])
				if !tok {
					return total, false
				}
				if tlen == 0 {
					return total, true
				}
			}
		}
		if size > u64(len(body_out) - total) {
			return total, false
		}
		count := int(size)
		if !client_read_exact(c, body_out[total:total + count]) {
			return total, false
		}
		total += count
		crlf: [2]u8
		if !client_read_exact(c, crlf[:]) || crlf[0] != '\r' || crlf[1] != '\n' {
			return total, false
		}
	}
}

@(private)
client_read_response :: proc (c: ^Test_Client, body_out: []u8) -> (status: int, body_n: int, ok: bool) {
	head_buf: [2048]u8
	info, _, hok := client_read_head_info(c, head_buf[:])
	if !hok {
		return 0, 0, false
	}
	if info.chunked {
		n, cok := client_read_chunked_body(c, body_out)
		return info.status, n, cok
	}
	if info.content_length < 0 {
		return info.status, 0, false
	}
	if info.content_length > len(body_out) {
		return info.status, 0, false
	}
	if !client_read_exact(c, body_out[:info.content_length]) {
		return info.status, 0, false
	}
	return info.status, info.content_length, true
}

@(private)
head_header :: proc (head: []u8, name: string) -> (string, bool) {
	line: parse.Response_Line
	headers: [32]parse.Header
	_, status := parse.parse_response(head, &line, headers[:])
	if status != .Complete {
		return "", false
	}
	return parse.header_get(headers[:line.header_count], name)
}
