package http

import "base:runtime"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

Test_Server :: struct {
	listen:    net.TCP_Socket,
	allocator: runtime.Allocator,
	responses: []string,
	requests:  [dynamic]byte,
	failed:    bool,
	stall_after: bool,
}

write_server_response :: proc(client: net.TCP_Socket, response: string) -> bool {
	data := transmute([]byte)response
	step := 3
	if len(data) > 4096 {
		step = 8192
	}
	sent := 0
	for sent < len(data) {
		piece := min(step, len(data) - sent)
		n, err := net.send_tcp(client, data[sent:sent + piece])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

request_body_length :: proc(head: string) -> int {
	start := 0
	for start <= len(head) {
		rel := strings.index(head[start:], "\r\n")
		line_end := len(head)
		if rel >= 0 {
			line_end = start + rel
		}
		line := head[start:line_end]
		if len(line) > 15 && eq_ignore_case(line[:15], "Content-Length:") {
			value, ok := parse_u64_decimal(trim_ows(line[15:]))
			if ok && value <= 65536 {
				return int(value)
			}
			return 0
		}
		if rel < 0 {
			break
		}
		start = line_end + 2
	}
	return 0
}

read_server_request :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	start := len(server.requests)
	buf: [1024]byte
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n == 0 {
			return false
		}
		for i in 0 ..< n {
			append(&server.requests, buf[i])
		}
		captured := string(server.requests[start:])
		if head_end := strings.index(captured, "\r\n\r\n"); head_end >= 0 {
			need := head_end + 4 + request_body_length(captured[:head_end])
			if len(server.requests) - start >= need {
				return true
			}
		}
		if len(server.requests) - start > 65536 {
			return false
		}
	}
}

test_server_thread :: proc(data: rawptr) {
	server := (^Test_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	for response in server.responses {
		if !read_server_request(server, client) {
			server.failed = true
			return
		}
		if !write_server_response(client, response) {
			server.failed = true
			return
		}
	}
	if server.stall_after {
		buf: [64]byte
		for {
			n, rerr := net.recv_tcp(client, buf[:])
			if rerr != nil || n == 0 {
				return
			}
		}
	}
}

url_for_port :: proc(port: int, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "http://127.0.0.1:")
	write_u64_to_builder(&b, u64(port))
	return strings.to_string(b)
}

start_test_server :: proc(t: ^testing.T, responses: []string) -> (server: ^Test_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Test_Server, allocator)
	server.allocator = allocator
	server.responses = responses
	server.requests = make([dynamic]byte, 0, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "listen failed") {
		testing.fail_now(t, "listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "bound_endpoint failed") {
		testing.fail_now(t, "bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), test_server_thread)
	base_url = url_for_port(ep.port, allocator)
	return server, base_url, th
}

stop_test_server :: proc(t: ^testing.T, server: ^Test_Server, th: ^thread.Thread, expect_failure := false) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	if !expect_failure {
		testing.expect(t, !server.failed, "test server thread failed")
	}
	runtime.delete(server.requests)
	free(server, server.allocator)
}

exchange :: proc(t: ^testing.T, conn: ^Conn, req: Request) -> (Response, [dynamic]byte) {
	serr := send(conn, req)
	if !testing.expect(t, serr == nil, "send failed") {
		testing.fail_now(t, "send failed")
	}
	resp, rerr := read_head(conn)
	if !testing.expect(t, rerr == nil, "read_head failed") {
		testing.fail_now(t, "read_head failed")
	}
	body := make([dynamic]byte, 0, context.allocator)
	buf := make([]byte, 64, context.allocator)
	defer runtime.delete(buf)
	for {
		n, done, berr := read_body(conn, buf[:])
		if !testing.expect(t, berr == nil, "read_body failed") {
			testing.fail_now(t, "read_body failed")
		}
		for i in 0 ..< n {
			append(&body, buf[i])
		}
		if done {
			break
		}
	}
	return resp, body
}

make_url :: proc(t: ^testing.T, base_url, path: string) -> string {
	url, err := strings.concatenate([]string{base_url, path}, context.allocator)
	if !testing.expect(t, err == nil, "url concat failed") {
		testing.fail_now(t, "url concat failed")
	}
	return url
}

@(test)
test_content_length_keep_alive :: proc(t: ^testing.T) {
	responses := []string{
		"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello",
		"HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nworld!",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/a")
	defer runtime.delete(url_a)
	resp_a, body_a := exchange(t, &conn, Request{method = .GET, url = url_a})
	defer free_response(resp_a)
	defer runtime.delete(body_a)
	testing.expect_value(t, int(resp_a.status), 200)
	testing.expect_value(t, string(body_a[:]), "hello")
	testing.expect(t, resp_a.keep_alive, "expected keep-alive")
	testing.expect(t, reusable(&conn), "expected reusable conn")
	url_b := make_url(t, base_url, "/b")
	defer runtime.delete(url_b)
	resp_b, body_b := exchange(t, &conn, Request{method = .GET, url = url_b})
	defer free_response(resp_b)
	defer runtime.delete(body_b)
	testing.expect_value(t, string(body_b[:]), "world!")
	captured, cap_err := strings.clone(string(server.requests[:]), context.allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(captured)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "GET /a HTTP/1.1\r\n"), "first request not captured")
	testing.expect(t, strings.contains(captured, "GET /b HTTP/1.1\r\n"), "second request not captured")
}

@(test)
test_chunked_trailers_and_reuse :: proc(t: ^testing.T) {
	responses := []string{
		"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\nX-Trailer: yes\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/chunked")
	defer runtime.delete(url_a)
	resp_a, body_a := exchange(t, &conn, Request{method = .GET, url = url_a})
	defer free_response(resp_a)
	defer runtime.delete(body_a)
	testing.expect(t, resp_a.chunked, "expected chunked")
	testing.expect_value(t, string(body_a[:]), "hello world")
	testing.expect(t, reusable(&conn), "expected reusable after chunked trailers")
	url_b := make_url(t, base_url, "/again")
	defer runtime.delete(url_b)
	resp_b, body_b := exchange(t, &conn, Request{method = .GET, url = url_b})
	defer free_response(resp_b)
	defer runtime.delete(body_b)
	testing.expect_value(t, string(body_b[:]), "ok")
	stop_test_server(t, server, th)
}

@(test)
test_until_close_http10 :: proc(t: ^testing.T) {
	responses := []string{"HTTP/1.0 200 OK\r\n\r\nabc"}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/stream")
	defer runtime.delete(url_a)
	resp, body := exchange(t, &conn, Request{method = .GET, url = url_a})
	defer free_response(resp)
	defer runtime.delete(body)
	testing.expect_value(t, string(body[:]), "abc")
	testing.expect(t, !resp.keep_alive, "HTTP/1.0 without keep-alive must not be keep-alive")
	testing.expect(t, !reusable(&conn), "until-close conn must not be reusable")
	stop_test_server(t, server, th)
}

@(test)
test_head_and_204_have_no_body :: proc(t: ^testing.T) {
	responses := []string{
		"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n",
		"HTTP/1.1 204 No Content\r\nContent-Length: 5\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/head")
	defer runtime.delete(url_a)
	resp_a, body_a := exchange(t, &conn, Request{method = .HEAD, url = url_a})
	defer free_response(resp_a)
	defer runtime.delete(body_a)
	testing.expect_value(t, len(body_a), 0)
	testing.expect(t, reusable(&conn), "expected reusable after HEAD")
	resp_b, body_b := exchange(t, &conn, Request{method = .GET, url = url_a})
	defer free_response(resp_b)
	defer runtime.delete(body_b)
	testing.expect_value(t, int(resp_b.status), 204)
	testing.expect_value(t, len(body_b), 0)
	resp_c, body_c := exchange(t, &conn, Request{method = .GET, url = url_a})
	defer free_response(resp_c)
	defer runtime.delete(body_c)
	testing.expect_value(t, string(body_c[:]), "ok")
	stop_test_server(t, server, th)
}

@(test)
test_range_request_and_content_range :: proc(t: ^testing.T) {
	responses := []string{
		"HTTP/1.1 206 Partial Content\r\nContent-Length: 4\r\nContent-Range: bytes 2-5/10\r\n\r\ncdef",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/file")
	defer runtime.delete(url_a)
	req := Request{method = .GET, url = url_a, range = Byte_Range{start = 2, end = 5}}
	resp, body := exchange(t, &conn, req)
	defer free_response(resp)
	defer runtime.delete(body)
	testing.expect_value(t, int(resp.status), 206)
	testing.expect_value(t, string(body[:]), "cdef")
	if cr, ok := resp.content_range.(Content_Range); ok {
		testing.expect_value(t, cr.start, Maybe(u64)(2))
		testing.expect_value(t, cr.end, Maybe(u64)(5))
		testing.expect_value(t, cr.total, Maybe(u64)(10))
	} else {
		testing.expect(t, false, "missing Content-Range")
	}
	captured, cap_err := strings.clone(string(server.requests[:]), context.allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(captured)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "Range: bytes=2-5\r\n"), "Range header not captured")
}

@(test)
test_oversized_head_rejected :: proc(t: ^testing.T) {
	big := strings.repeat("x", 300000, context.allocator)
	defer runtime.delete(big)
	response, cerr := strings.concatenate([]string{"HTTP/1.1 200 OK\r\nX-Big: ", big, "\r\n\r\n"}, context.allocator)
	testing.expect(t, cerr == nil, "concat failed")
	defer runtime.delete(response)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/big")
	defer runtime.delete(url_a)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	_, err := read_head(&conn)
	testing.expect(t, err == Http_Error.Head_Too_Large, "expected Head_Too_Large")
	close(&conn)
	stop_test_server(t, server, th, true)
}

@(test)
test_bad_chunk_size_rejected :: proc(t: ^testing.T) {
	responses := []string{
		"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nfffffffffffffffff\r\n",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/badchunk")
	defer runtime.delete(url_a)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp)
	buf := make([]byte, 16, context.allocator)
	defer runtime.delete(buf)
	_, _, berr := read_body(&conn, buf)
	testing.expect(t, berr == Http_Error.Bad_Chunk_Size, "expected Bad_Chunk_Size")
	stop_test_server(t, server, th)
}

@(test)
test_bad_status_line_rejected :: proc(t: ^testing.T) {
	responses := []string{"GARBAGE\r\n\r\n"}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/garbage")
	defer runtime.delete(url_a)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	_, err := read_head(&conn)
	testing.expect(t, err == Http_Error.Bad_Status_Line, "expected Bad_Status_Line")
	stop_test_server(t, server, th)
}

@(test)
test_chunked_trailer_flood_rejected :: proc(t: ^testing.T) {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n0\r\n")
	for _ in 0 ..< 200 {
		strings.write_string(&b, "X-Trailer: y\r\n")
	}
	strings.write_string(&b, "\r\n")
	responses := []string{strings.to_string(b)}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/trailer-flood")
	defer runtime.delete(url_a)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp)
	buf := make([]byte, 64, context.allocator)
	defer runtime.delete(buf)
	err_seen := false
	for _ in 0 ..< 8 {
		_, done, berr := read_body(&conn, buf)
		if berr != nil {
			err_seen = true
			break
		}
		if done {
			break
		}
	}
	testing.expect(t, err_seen, "trailer flood must be rejected")
	stop_test_server(t, server, th)
}

@(test)
test_read_timeout_maps_to_timed_out :: proc(t: ^testing.T) {
	responses := []string{"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nabc"}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	server.stall_after = true
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	testing.expect(t, set_read_timeout(&conn, 150 * time.Millisecond) == nil, "set_read_timeout failed")
	url_a := make_url(t, base_url, "/stall")
	defer runtime.delete(url_a)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp)
	buf := make([]byte, 64, context.allocator)
	defer runtime.delete(buf)
	started := time.tick_now()
	berr: Error
	for _ in 0 ..< 8 {
		_, _, berr = read_body(&conn, buf)
		if berr != nil {
			break
		}
	}
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect(t, berr == Http_Error.Timed_Out, "silent body must time out as Timed_Out")
	testing.expect(t, elapsed < 5 * time.Second, "read timeout took too long")
	close(&conn)
	stop_test_server(t, server, th)
}

@(test)
test_dial_timeout_to_silent_peer :: proc(t: ^testing.T) {
	conn: Conn
	defer close(&conn)
	started := time.tick_now()
	err := dial_with_timeout(&conn, "http://192.0.2.1:81/", 200 * time.Millisecond)
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect(t, err != nil, "dial to a silent peer must fail")
	testing.expect(t, elapsed < 10 * time.Second, "dial timeout took too long")
}
