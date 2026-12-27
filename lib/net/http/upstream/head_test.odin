package upstream

import "core:testing"
import "onaz:net/http/parse"

@(private = "file")
noop_end :: proc(x: ^Exchange, err: Error) {}

@(private = "file")
head_of :: proc(x: ^Exchange, buf: []u8) -> (text: string, err: Error) {
	size, flags := check_request(x) or_return
	x.flags = flags
	if x.has_body {
		if _, sized := x.body_bytes.(u64); !sized {
			x.req_mode = .Chunked
		} else {
			x.req_mode = .Length
		}
	}
	if size + 32 > len(buf) {
		return "", .Too_Large
	}
	n := build_head(x, "target:81", buf)
	return string(buf[:n]), .None
}

@(test)
test_head_is_written_new :: proc(t: ^testing.T) {
	buf: [2048]u8
	headers := []parse.Header {
		{"Accept", "*/*"},
		{"connection", "close, X-Secret, keep-alive"},
		{"Keep-Alive", "5"},
		{"Proxy-Connection", "keep-alive"},
		{"TE", "trailers"},
		{"Trailer", "X-T"},
		{"Transfer-Encoding", "chunked"},
		{"UPGRADE", "websocket"},
		{"Content-Length", "99"},
		{"X-Secret", "1"},
		{"x-secret", "2"},
		{"X-Kept", "yes"},
	}
	x := Exchange {
		method = "GET",
		path = "/a%20b?q=1&r=\x80",
		headers = headers,
		on_end = noop_end,
	}
	text, err := head_of(&x, buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(
		t,
		text,
		"GET /a%20b?q=1&r=\x80 HTTP/1.1\r\nHost: target:81\r\nAccept: */*\r\nX-Kept: yes\r\n\r\n",
	)
}

// A Connection header that names Host must not remove Host, with a given or a default one.
@(test)
test_connection_cannot_remove_host :: proc(t: ^testing.T) {
	buf: [2048]u8
	given := []parse.Header{{"Host", "a.example"}, {"Connection", "Host, X-Gone"}, {"X-Gone", "1"}}
	x := Exchange{method = "GET", path = "/", headers = given, on_end = noop_end}
	text, err := head_of(&x, buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, text, "GET / HTTP/1.1\r\nHost: a.example\r\n\r\n")
	named := []parse.Header{{"Connection", "host"}}
	y := Exchange{method = "GET", path = "/", headers = named, on_end = noop_end}
	text, err = head_of(&y, buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, text, "GET / HTTP/1.1\r\nHost: target:81\r\n\r\n")
}

@(test)
test_head_framing_and_host :: proc(t: ^testing.T) {
	buf: [2048]u8
	headers := []parse.Header{{"HOST", "app.example"}, {"Content-Length", "5"}}
	x := Exchange {
		method      = "POST",
		path        = "/up",
		headers     = headers,
		has_body    = true,
		body_bytes  = u64(7),
		on_end      = noop_end,
	}
	text, _ := head_of(&x, buf[:])
	testing.expect_value(t, text, "POST /up HTTP/1.1\r\nHOST: app.example\r\nContent-Length: 7\r\n\r\n")
	y := Exchange {
		method   = "PUT",
		path     = "/up",
		has_body = true,
		on_end   = noop_end,
	}
	text, _ = head_of(&y, buf[:])
	testing.expect_value(t, text, "PUT /up HTTP/1.1\r\nHost: target:81\r\nTransfer-Encoding: chunked\r\n\r\n")
	z := Exchange {
		method = "POST",
		path   = "/",
		on_end = noop_end,
	}
	text, _ = head_of(&z, buf[:])
	testing.expect_value(t, text, "POST / HTTP/1.1\r\nHost: target:81\r\nContent-Length: 0\r\n\r\n")
}

@(test)
test_bad_parts_are_refused :: proc(t: ^testing.T) {
	buf: [2048]u8
	bad_names := []string{"", "a b", "a:b", "a\r\nb", "a\x00", "a\tb", "ä"}
	for name in bad_names {
		x := Exchange {
			method  = "GET",
			path    = "/",
			headers = []parse.Header{{name, "v"}},
			on_end  = noop_end,
		}
		_, err := head_of(&x, buf[:])
		testing.expectf(t, err == .Invalid, "name %q was not refused", name)
	}
	bad_values := []string{"a\r\nX: 1", "a\nb", "a\rb", "a\x00b", "a\x7fb", "a\x01b"}
	for value in bad_values {
		x := Exchange {
			method  = "GET",
			path    = "/",
			headers = []parse.Header{{"X", value}},
			on_end  = noop_end,
		}
		_, err := head_of(&x, buf[:])
		testing.expectf(t, err == .Invalid, "value %q was not refused", value)
	}
	bad_methods := []string{"", "GE T", "GET\r\n", "G\x00T", "GET /"}
	for method in bad_methods {
		x := Exchange {
			method = method,
			path   = "/",
			on_end = noop_end,
		}
		_, err := head_of(&x, buf[:])
		testing.expectf(t, err == .Invalid, "method %q was not refused", method)
	}
	bad_paths := []string{"", "a", "/a b", "/a\r\nGET /x", "/a\x00", "/a\tb", "/a\x7f", "http://x/"}
	for path in bad_paths {
		x := Exchange {
			method = "GET",
			path   = path,
			on_end = noop_end,
		}
		_, err := head_of(&x, buf[:])
		testing.expectf(t, err == .Invalid, "path %q was not refused", path)
	}
	// Two Host headers, and no on_end.
	x := Exchange {
		method  = "GET",
		path    = "/",
		headers = []parse.Header{{"Host", "a"}, {"host", "b"}},
		on_end  = noop_end,
	}
	_, err := head_of(&x, buf[:])
	testing.expect_value(t, err, Error.Invalid)
	y := Exchange {
		method = "GET",
		path   = "/",
	}
	_, err = head_of(&y, buf[:])
	testing.expect_value(t, err, Error.Invalid)
	// The options of the client keep their meaning.
	z := Exchange {
		method = "OPTIONS",
		path   = "*",
		on_end = noop_end,
	}
	_, err = head_of(&z, buf[:])
	testing.expect_value(t, err, Error.None)
}

@(test)
test_safe_methods :: proc(t: ^testing.T) {
	for m in ([]string{"GET", "HEAD", "OPTIONS", "PUT", "DELETE"}) {
		testing.expect(t, is_safe_method(m), m)
	}
	for m in ([]string{"POST", "PATCH", "get", "CONNECT"}) {
		testing.expect(t, !is_safe_method(m), m)
	}
}
