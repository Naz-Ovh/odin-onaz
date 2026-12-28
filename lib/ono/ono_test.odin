package ono

import "onaz:ono/middleware"
import "core:mem"
import "core:net"
import "core:testing"
import "core:time"
import "onaz:net/http/parse"
Test_State :: struct {
	name:    string,
	hits:    int,
	counter: int,
	log:     [64]u8,
	log_len: int,
}
@(private)
log_add :: proc(st: ^Test_State, ch: u8) {
	if st.log_len < len(st.log) {
		st.log[st.log_len] = ch
		st.log_len += 1
	}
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
@(private)
met_contains :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 || len(needle) > len(haystack) {
		return false
	}
	for i in 0 ..= len(haystack) - len(needle) {
		if haystack[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}
@(private)
met_http :: proc(port: int, method, path: string, extra := "") -> Test_Response {
	buf: [768]u8
	n := copy(buf[:], method)
	n += copy(buf[n:], " ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	return raw_request(port, string(buf[:n]))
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
resp_any_header_contains :: proc(r: ^Test_Response, name, needle: string) -> bool {
	line: parse.Response_Line
	hdrs: [32]parse.Header
	_, st := parse.parse_response(r.head[:r.head_len], &line, hdrs[:])
	if st != .Complete {
		return false
	}
	for i in 0 ..< line.header_count {
		if eq_ci_test(hdrs[i].name, name) && contains_sub(hdrs[i].value, needle) {
			return true
		}
	}
	return false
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
state_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	return text(200, c.app.name)
}
Item_Resp :: struct {
	id:       i64,
	scale:    i64,
	fallback: i64,
	flag:     string,
}
item_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	id := param_i64(c, "id") or_return
	scale := query_i64(c, "scale") or_return
	flag := query(c, "flag")
	fallback := query_or(c, "missing", 7)
	guard(id > 0, 400, "id must be positive") or_return
	return json(c, 200, Item_Resp{id = id, scale = scale, fallback = fallback, flag = flag})
}
u_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	u := param_u64(c, "id") or_return
	tag := query_req(c, "tag") or_return
	_ = u
	return text(200, tag)
}
hdr_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, req_header(c, "x-test"))
}
Bind_Input :: struct {
	name:  string,
	count: int,
}
bind_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	v := bind_json(c, Bind_Input) or_return
	if v.count < 0 {
		return err(422, "negative")
	}
	return text(200, v.name)
}
echo_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return bytes(200, "application/octet-stream", body(c))
}
method_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, method(c))
}
empty_post_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "empty-ok")
}
@(test)
test_e2e_basics_and_extractors :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{name = "state-ok"})
	defer app_destroy(&app)
	get(&app, "/state", state_handler)
	get(&app, "/items/:id", item_handler)
	get(&app, "/u/:id", u_handler)
	get(&app, "/hdr", hdr_handler)
	post(&app, "/bind", bind_handler)
	post(&app, "/echo", echo_handler)
	post(&app, "/empty-post", empty_post_handler)
	put(&app, "/put/:id", method_handler)
	del(&app, "/del/:id", method_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	testing.expect(t, rs.port > 0, "ephemeral port missing")
	res := raw_request(rs.port, "GET /state HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "state-ok")
	ct, has_ct := resp_header(&res, "Content-Type")
	testing.expect(t, has_ct && contains_sub(ct, "text/plain"), "text content type")
	testing.expect_value(t, app.state.hits, 1)
	res = raw_request(rs.port, "GET /items/12?scale=3&flag=yes HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 200, "item request failed")
	item_body := string(res.body[:res.body_len])
	testing.expect(t, contains_sub(item_body, "\"id\":12"), item_body)
	testing.expect(t, contains_sub(item_body, "\"scale\":3"), item_body)
	testing.expect(t, contains_sub(item_body, "\"fallback\":7"), item_body)
	testing.expect(t, contains_sub(item_body, "\"flag\":\"yes\""), item_body)
	res = raw_request(rs.port, "GET /items/bad?scale=3 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 400, "invalid integer param")
	res = raw_request(rs.port, "GET /u/42?tag=hello%20world HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "hello world")
	res = raw_request(rs.port, "GET /u/42 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 400, "missing query status")
	res = raw_request(rs.port, "GET /hdr HTTP/1.1\r\nHost: x\r\nX-Test: custom\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "custom")
	res = raw_request(rs.port, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 10\r\nConnection: close\r\n\r\nhello-body")
	expect_ok(t, &res, 200, "hello-body")
	chunked := "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n" +
		"5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"
	res = raw_request(rs.port, chunked)
	expect_ok(t, &res, 200, "hello world")
	res = raw_request(rs.port, "POST /empty-post HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "empty-ok")

	res = raw_request(rs.port, "PUT /put/1 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "PUT")
	res = raw_request(rs.port, "DELETE /del/1 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "DELETE")

	req := "POST /bind HTTP/1.1\r\nHost: x\r\nContent-Length: 25\r\nConnection: close\r\n\r\n{\"name\":\"odin\",\"count\":9}"
	res = raw_request(rs.port, req)
	expect_ok(t, &res, 200, "odin")

	bad_bind := "POST /bind HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nConnection: close\r\n\r\n{bad}"
	res = raw_request(rs.port, bad_bind)
	testing.expectf(t, res.ok && res.status == 400, "bad bind status")
}
@(test)
test_e2e_zero_leaks_tracking_allocator :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)

	app := app_init(Test_State, Test_State{name = "leak"}, allocator = alloc)
	use(&app, middleware.timing)
	get(&app, "/p/:id", item_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		app_destroy(&app)
		return
	}
	res := raw_request(rs.port, "GET /p/3?scale=4 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 200, "request failed")
	stop(&rs)
	app_destroy(&app)

	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}
