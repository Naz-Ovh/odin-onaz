package http

import "base:runtime"
import deflate "core:compress/deflate"
import "core:strings"
import "core:testing"

plain_fixture :: proc(count: int, allocator: runtime.Allocator) -> []u8 {
	out := make([]u8, count, allocator)
	for i in 0 ..< count {
		out[i] = byte('a' + i % 26)
	}
	return out
}

encoded_response :: proc(t: ^testing.T, encoding: string, compressed: []u8, allocator: runtime.Allocator) -> string {
	head, herr := strings.concatenate([]string{"HTTP/1.1 200 OK\r\nContent-Encoding: ", encoding, "\r\nContent-Length: ", u64_text(u64(len(compressed))), "\r\n\r\n"}, allocator)
	testing.expect(t, herr == nil, "encoded head concat failed")
	full, ferr := strings.concatenate([]string{head, transmute(string)compressed}, allocator)
	testing.expect(t, ferr == nil, "encoded response concat failed")
	runtime.delete(head, allocator)
	return full
}

u64_text :: proc(value: u64) -> string {
	digits: [20]byte
	n := 0
	v := value
	for {
		digits[n] = byte('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	out := make([]u8, n, context.temp_allocator)
	for i in 0 ..< n {
		out[i] = digits[n - 1 - i]
	}
	return transmute(string)out
}

collect_body :: proc(conn: ^Conn, allocator: runtime.Allocator) -> (body: [dynamic]u8, err: Error) {
	body = make([dynamic]u8, 0, allocator)
	buf := make([]u8, 64, allocator)
	defer runtime.delete(buf, allocator)
	for _ in 0 ..< 100000 {
		count, done, berr := read_body(conn, buf)
		if berr != nil {
			return body, berr
		}
		for i in 0 ..< count {
			if _, aerr := append(&body, buf[i]); aerr != nil {
				return body, aerr
			}
		}
		if done {
			return body, nil
		}
	}
	return body, Http_Error.Bad_State
}

count_substring :: proc(haystack: string, needle: string) -> int {
	total := 0
	start := 0
	for start < len(haystack) {
		rel := strings.index(haystack[start:], needle)
		if rel < 0 {
			break
		}
		total += 1
		start += rel + max(len(needle), 1)
	}
	return total
}

@(test)
test_gzip_body_decodes_when_opted_in :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(5000, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_gzip(&compressed, plain) == nil, "gzip fixture compress failed")
	response := encoded_response(t, "gzip", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a, decode_content_encoding = true}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	testing.expect_value(t, resp.content_encoding, Content_Encoding.Gzip)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect(t, berr == nil, "decoded read_body failed")
	testing.expect_value(t, len(body), len(plain))
	testing.expect(t, string(body[:]) == string(plain), "decoded bytes differ from plain")
	captured, cap_err := strings.clone(string(server.requests[:]), allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(captured, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "Accept-Encoding: gzip, deflate\r\n"), "request missing Accept-Encoding")
}

@(test)
test_deflate_zlib_body_decodes :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(3000, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_zlib(&compressed, plain) == nil, "zlib fixture compress failed")
	response := encoded_response(t, "deflate", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a, decode_content_encoding = true}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	testing.expect_value(t, resp.content_encoding, Content_Encoding.Deflate)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect(t, berr == nil, "decoded read_body failed")
	testing.expect(t, string(body[:]) == string(plain), "decoded bytes differ from plain")
	stop_test_server(t, server, th)
}

@(test)
test_deflate_raw_body_decodes :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(3000, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_raw(&compressed, plain) == nil, "raw fixture compress failed")
	response := encoded_response(t, "deflate", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a, decode_content_encoding = true}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect(t, berr == nil, "decoded read_body failed")
	testing.expect(t, string(body[:]) == string(plain), "decoded bytes differ from plain")
	stop_test_server(t, server, th)
}

@(test)
test_encoding_off_leaves_bytes_untouched :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(2000, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_gzip(&compressed, plain) == nil, "gzip fixture compress failed")
	response := encoded_response(t, "gzip", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect(t, berr == nil, "read_body failed")
	testing.expect(t, string(body[:]) == string(compressed[:]), "encoding-off bytes were modified")
	captured, cap_err := strings.clone(string(server.requests[:]), allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(captured, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, !strings.contains(captured, "Accept-Encoding"), "encoding-off request advertised encodings")
}

@(test)
test_decode_opt_in_with_range_stays_byte_exact :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(500, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_gzip(&compressed, plain) == nil, "gzip fixture compress failed")
	response := encoded_response(t, "gzip", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	req := Request{method = .GET, url = url_a, range = Byte_Range{start = 0, end = 4}, decode_content_encoding = true}
	testing.expect(t, send(&conn, req) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect(t, berr == nil, "read_body failed")
	testing.expect(t, string(body[:]) == string(compressed[:]), "ranged bytes were decoded")
	captured, cap_err := strings.clone(string(server.requests[:]), allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(captured, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, !strings.contains(captured, "Accept-Encoding"), "ranged request advertised encodings")
}

@(test)
test_unsupported_encoding_errors_when_opted_in :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := encoded_response(t, "br", transmute([]u8)string("raw-bytes"), allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a, decode_content_encoding = true}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	testing.expect_value(t, resp.content_encoding, Content_Encoding.Unsupported)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect_value(t, berr, Error(Http_Error.Unsupported_Content_Encoding))
	stop_test_server(t, server, th)
}

@(test)
test_corrupt_gzip_errors :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := encoded_response(t, "gzip", transmute([]u8)string("not a gzip stream at all.....1999"), allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a, decode_content_encoding = true}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect(t, berr != nil, "corrupt gzip must fail")
	stop_test_server(t, server, th)
}

@(test)
test_decoded_cap_errors :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(5000, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_gzip(&compressed, plain) == nil, "gzip fixture compress failed")
	response := encoded_response(t, "gzip", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	url_a := make_url(t, base_url, "/data")
	defer runtime.delete(url_a, allocator)
	req := Request{method = .GET, url = url_a, decode_content_encoding = true, max_decoded_bytes = 100}
	testing.expect(t, send(&conn, req) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp, allocator)
	body, berr := collect_body(&conn, allocator)
	defer runtime.delete(body)
	testing.expect_value(t, berr, Error(Http_Error.Decoded_Body_Too_Large))
	stop_test_server(t, server, th)
}
