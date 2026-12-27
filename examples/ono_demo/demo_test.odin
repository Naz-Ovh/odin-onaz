// Loopback HTTP tests for the ono_demo REST and SSE application.
package main

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:testing"
import "core:time"
import zstd "onaz:compress/zstd"
import "onaz:net/http/parse"
import "onaz:ono"

Test_Client :: struct {
	sock: net.TCP_Socket,
	buf:  [16384]u8,
	pos:  int,
	end:  int,
	open: bool,
}

@(private)
client_dial :: proc(port: int) -> (Test_Client, bool) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return {}, false
	}
	_ = net.set_option(sock, .Receive_Timeout, 3 * time.Second)
	return Test_Client{sock = sock, open = true}, true
}

@(private)
client_close :: proc(c: ^Test_Client) {
	if c.open {
		net.close(c.sock)
		c.open = false
	}
}

@(private)
client_send_str :: proc(c: ^Test_Client, data: string) -> bool {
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
client_fill :: proc(c: ^Test_Client) -> bool {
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
client_read_byte :: proc(c: ^Test_Client) -> (u8, bool) {
	if !client_fill(c) {
		return 0, false
	}
	b := c.buf[c.pos]
	c.pos += 1
	return b, true
}

@(private)
client_read_exact :: proc(c: ^Test_Client, out: []u8) -> bool {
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
client_read_line :: proc(c: ^Test_Client, out: []u8) -> (int, bool) {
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
count_sub :: proc(haystack, needle: string) -> int {
	if len(needle) == 0 {
		return 0
	}
	count := 0
	if len(needle) > len(haystack) {
		return 0
	}
	for i in 0 ..= len(haystack) - len(needle) {
		if haystack[i:i + len(needle)] == needle {
			count += 1
		}
	}
	return count
}

Test_Response :: struct {
	head:     [4096]u8,
	head_len: int,
	body:     [16384]u8,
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
resp_body :: proc(r: ^Test_Response) -> string {
	return string(r.body[:r.body_len])
}

@(private)
expect_status :: proc(t: ^testing.T, res: ^Test_Response, want: int) -> bool {
	testing.expectf(t, res.ok, "request failed (status=%d)", res.status)
	if !res.ok {
		return false
	}
	testing.expectf(t, res.status == want, "status %d want %d body=%s", res.status, want, resp_body(res))
	return res.status == want
}

@(private)
expect_json_error :: proc(t: ^testing.T, res: ^Test_Response, status: int, message: string) -> bool {
	if !expect_status(t, res, status) {
		return false
	}
	body := resp_body(res)
	testing.expectf(t, contains_sub(body, "\"error\""), "missing error key: %s", body)
	testing.expectf(t, contains_sub(body, message), "missing error message %q in %s", message, body)
	status_buf: [64]u8
	status_frag := fmt.bprintf(status_buf[:], "\"status\":%d", status)
	testing.expectf(t, contains_sub(body, status_frag), "missing %s in %s", status_frag, body)
	return true
}

@(private)
get_req :: proc(buf: []u8, path: string, key := "") -> string {
	if len(key) > 0 {
		return fmt.bprintf(buf, "GET %s HTTP/1.1\r\nHost: x\r\nX-API-Key: %s\r\nConnection: close\r\n\r\n", path, key)
	}
	return fmt.bprintf(buf, "GET %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", path)
}

@(private)
body_req :: proc(buf: []u8, method, path, key, body: string) -> string {
	return fmt.bprintf(
		buf,
		"%s %s HTTP/1.1\r\nHost: x\r\nX-API-Key: %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
		method,
		path,
		key,
		len(body),
		body,
	)
}

@(private)
start_test_app :: proc(
	t: ^testing.T,
	app: ^ono.App(Demo_App),
	rs: ^ono.Running_Server(Demo_App),
	api_key: string,
) -> bool {
	if !init_demo_app(app, api_key) {
		testing.expect(t, false, "init_demo_app failed")
		return false
	}
	started, err := ono.start(app, "127.0.0.1", 0, 2)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		destroy_demo_app(app)
		return false
	}
	rs^ = started
	return true
}

@(test)
test_public_routes_events_timing_and_not_found :: proc(t: ^testing.T) {
	app: ono.App(Demo_App)
	rs: ono.Running_Server(Demo_App)
	if !start_test_app(t, &app, &rs, "test-key") {
		return
	}
	defer destroy_demo_app(&app)
	defer ono.stop(&rs)

	buf: [1024]u8
	res := raw_request(rs.port, get_req(buf[:], "/health"))
	if expect_status(t, &res, 200) {
		testing.expect(t, contains_sub(resp_body(&res), "\"status\":\"ok\""), resp_body(&res))
	}
	ct, has_ct := resp_header(&res, "Content-Type")
	testing.expect(t, has_ct && contains_sub(ct, "application/json"), "health content type")
	origin, has_origin := resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect(t, has_origin && origin == "*", "CORS origin header")
	timing_val, has_timing := resp_header(&res, "X-Response-Time-Us")
	testing.expect(t, has_timing, "timing header")
	if has_timing {
		us, pok := strconv.parse_i64_of_base(timing_val, 10)
		testing.expect(t, pok && us >= 0, "timing value")
	}

	res = raw_request(rs.port, get_req(buf[:], "/events"))
	if expect_status(t, &res, 200) {
		sse := resp_body(&res)
		testing.expect(t, contains_sub(sse, "event: note"), sse)
		testing.expect(t, contains_sub(sse, "event: done"), sse)
		testing.expect(t, contains_sub(sse, "\"n\":1"), sse)
		testing.expect(t, count_sub(sse, "event: note") == 2, "expected two note events")
	}
	sse_ct, has_sse_ct := resp_header(&res, "Content-Type")
	testing.expect(t, has_sse_ct && sse_ct == "text/event-stream", "SSE content type")
	cache, has_cache := resp_header(&res, "Cache-Control")
	testing.expect(t, has_cache && cache == "no-cache", "SSE cache header")

	res = raw_request(rs.port, get_req(buf[:], "/missing"))
	expect_json_error(t, &res, 404, "not found")

	preflight := "OPTIONS /api/v1/notes HTTP/1.1\r\nHost: x\r\nOrigin: https://x.example\r\nAccess-Control-Request-Method: POST\r\nConnection: close\r\n\r\n"
	res = raw_request(rs.port, preflight)
	expect_status(t, &res, 204)
	allow_methods, has_methods := resp_header(&res, "Access-Control-Allow-Methods")
	testing.expect(t, has_methods && contains_sub(allow_methods, "POST"), "CORS methods header")
}

@(test)
test_auth_and_validation_errors :: proc(t: ^testing.T) {
	app: ono.App(Demo_App)
	rs: ono.Running_Server(Demo_App)
	if !start_test_app(t, &app, &rs, "test-key") {
		return
	}
	defer destroy_demo_app(&app)
	defer ono.stop(&rs)

	buf: [2048]u8
	res := raw_request(rs.port, get_req(buf[:], "/api/v1/notes"))
	expect_json_error(t, &res, 401, "unauthorized")

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes", "wrong-key"))
	expect_json_error(t, &res, 401, "unauthorized")

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes/not-a-number", "test-key"))
	expect_json_error(t, &res, 400, "invalid integer param")

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes/999", "test-key"))
	expect_json_error(t, &res, 404, "note not found")

	empty_title := "{\"title\":\"\",\"body\":\"x\"}"
	res = raw_request(rs.port, body_req(buf[:], "POST", "/api/v1/notes", "test-key", empty_title))
	expect_json_error(t, &res, 400, "title is required")

	malformed := "{not-json}"
	res = raw_request(rs.port, body_req(buf[:], "POST", "/api/v1/notes", "test-key", malformed))
	expect_json_error(t, &res, 400, "invalid json")

	missing_body := "POST /api/v1/notes HTTP/1.1\r\nHost: x\r\nX-API-Key: test-key\r\nConnection: close\r\n\r\n"
	res = raw_request(rs.port, missing_body)
	expect_json_error(t, &res, 400, "empty json body")

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes", "test-key"))
	if expect_status(t, &res, 200) {
		testing.expect(t, resp_body(&res) == "[]", resp_body(&res))
	}
}

@(test)
test_notes_crud_and_zstd_compression :: proc(t: ^testing.T) {
	app: ono.App(Demo_App)
	rs: ono.Running_Server(Demo_App)
	if !start_test_app(t, &app, &rs, "test-key") {
		return
	}
	defer destroy_demo_app(&app)
	defer ono.stop(&rs)

	buf: [8192]u8
	first := "{\"title\":\"first\",\"body\":\"hello\"}"
	res := raw_request(rs.port, body_req(buf[:], "POST", "/api/v1/notes", "test-key", first))
	if expect_status(t, &res, 201) {
		body := resp_body(&res)
		testing.expect(t, contains_sub(body, "\"id\":1"), body)
		testing.expect(t, contains_sub(body, "\"title\":\"first\""), body)
		testing.expect(t, contains_sub(body, "\"body\":\"hello\""), body)
	}

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes/1", "test-key"))
	if expect_status(t, &res, 200) {
		testing.expect(t, contains_sub(resp_body(&res), "\"title\":\"first\""), resp_body(&res))
	}

	res = raw_request(rs.port, body_req(buf[:], "PUT", "/api/v1/notes/1", "test-key", "{\"title\":\"updated\",\"body\":\"changed\"}"))
	if expect_status(t, &res, 200) {
		body := resp_body(&res)
		testing.expect(t, contains_sub(body, "\"title\":\"updated\""), body)
		testing.expect(t, contains_sub(body, "\"body\":\"changed\""), body)
	}

	long_body := "{\"title\":\"long-note\",\"body\":\"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\"}"
	res = raw_request(rs.port, body_req(buf[:], "POST", "/api/v1/notes", "test-key", long_body))
	expect_status(t, &res, 201)

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes", "test-key"))
	if expect_status(t, &res, 200) {
		body := resp_body(&res)
		testing.expect(t, contains_sub(body, "\"title\":\"updated\""), body)
		testing.expect(t, contains_sub(body, "\"title\":\"long-note\""), body)
	}
	_, has_ce_plain := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_ce_plain, "no compression without Accept-Encoding")

	zreq := "GET /api/v1/notes HTTP/1.1\r\nHost: x\r\nX-API-Key: test-key\r\nAccept-Encoding: zstd\r\nConnection: close\r\n\r\n"
	res = raw_request(rs.port, zreq)
	if expect_status(t, &res, 200) {
		ce, has_ce := resp_header(&res, "Content-Encoding")
		testing.expect(t, has_ce && ce == "zstd", "zstd Content-Encoding")
		vary, has_vary := resp_header(&res, "Vary")
		testing.expect(t, has_vary && contains_sub(vary, "Accept-Encoding"), "zstd Vary header")
		plain, zerr := zstd.decompress(res.body[:res.body_len], context.allocator)
		if zerr != .None {
			testing.expectf(t, false, "decompress failed: %v", zerr)
		} else {
			defer delete(plain, context.allocator)
			decoded := string(plain)
			testing.expect(t, contains_sub(decoded, "\"title\":\"long-note\""), decoded)
			testing.expect(t, contains_sub(decoded, "\"title\":\"updated\""), decoded)
		}
	}

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes/1", "test-key"))
	expect_status(t, &res, 200)
	del_req := "DELETE /api/v1/notes/1 HTTP/1.1\r\nHost: x\r\nX-API-Key: test-key\r\nConnection: close\r\n\r\n"
	res = raw_request(rs.port, del_req)
	expect_status(t, &res, 204)
	testing.expect_value(t, res.body_len, 0)

	res = raw_request(rs.port, get_req(buf[:], "/api/v1/notes/1", "test-key"))
	expect_json_error(t, &res, 404, "note not found")

	res = raw_request(rs.port, del_req)
	expect_json_error(t, &res, 404, "note not found")
}
