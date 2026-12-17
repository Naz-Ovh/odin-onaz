package http

import "base:runtime"
import "core:testing"

HTTP_LIVE_TESTS :: #config(HTTP_LIVE_TESTS, false)

@(test)
test_live_https_example :: proc(t: ^testing.T) {
	when !HTTP_LIVE_TESTS {
		return
	}
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, "https://example.com/") == nil, "live dial failed")
	testing.expect(t, send(&conn, Request{method = .GET, url = "https://example.com/"}) == nil, "live send failed")
	resp, err := read_head(&conn)
	if !testing.expect(t, err == nil, "live read_head failed") {
		return
	}
	defer free_response(resp)
	testing.expect_value(t, int(resp.status), 200)
	buf := make([]byte, 4096, context.allocator)
	defer runtime.delete(buf)
	for {
		_, done, berr := read_body(&conn, buf)
		if berr != nil || done {
			break
		}
	}
}

@(test)
test_live_tls12_fallback :: proc(t: ^testing.T) {
	when !HTTP_LIVE_TESTS {
		return
	}
	conn: Conn
	defer close(&conn)
	url := "https://tls-v1-2.badssl.com:1012/"
	if !testing.expect(t, dial(&conn, url) == nil, "tls12 fallback dial failed") {
		return
	}
	testing.expect(t, send(&conn, Request{method = .GET, url = url}) == nil, "tls12 fallback send failed")
	resp, err := read_head(&conn)
	if !testing.expect(t, err == nil, "tls12 fallback read_head failed") {
		return
	}
	defer free_response(resp)
	testing.expect_value(t, int(resp.status), 200)
	buf := make([]byte, 4096, context.allocator)
	defer runtime.delete(buf)
	total := 0
	for {
		n, done, berr := read_body(&conn, buf)
		total += n
		if berr != nil || done {
			break
		}
	}
	testing.expect(t, total > 0, "tls12 fallback body empty")
}