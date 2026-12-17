package parse

import "core:mem"
import "core:strings"
import "core:testing"

@(private)
parse_req_str :: proc(s: string, headers: []Header, last_len := 0) -> (line: Request_Line, consumed: int, status: Status) {
	line, consumed, status = {}, 0, .Invalid
	consumed, status = parse_request(transmute([]byte)s, &line, headers, last_len)
	return
}

@(private)
parse_resp_str :: proc(s: string, headers: []Header, last_len := 0) -> (line: Response_Line, consumed: int, status: Status) {
	line, consumed, status = {}, 0, .Invalid
	consumed, status = parse_response(transmute([]byte)s, &line, headers, last_len)
	return
}

@(test)
test_parse_request_pico :: proc(t: ^testing.T) {
	headers: [4]Header
	line, consumed, st := parse_req_str("GET / HTTP/1.0\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, consumed, len("GET / HTTP/1.0\r\n\r\n"))
	testing.expect_value(t, line.header_count, 0)
	testing.expect_value(t, line.method, "GET")
	testing.expect_value(t, line.target, "/")
	testing.expect_value(t, line.minor_version, 0)

	_, _, st = parse_req_str("GET / HTTP/1.0\r\n\r", headers[:])
	testing.expect_value(t, st, Status.Incomplete)

	line, _, st = parse_req_str("GET /hoge HTTP/1.1\r\nHost: example.com\r\nCookie: \r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.header_count, 2)
	testing.expect_value(t, line.method, "GET")
	testing.expect_value(t, line.target, "/hoge")
	testing.expect_value(t, line.minor_version, 1)
	testing.expect_value(t, headers[0].name, "Host")
	testing.expect_value(t, headers[0].value, "example.com")
	testing.expect_value(t, headers[1].name, "Cookie")
	testing.expect_value(t, headers[1].value, "")

	line, _, st = parse_req_str("GET /hoge HTTP/1.1\r\nHost: example.com\r\nUser-Agent: \343\201\262\343/1.0\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.header_count, 2)
	testing.expect_value(t, headers[1].name, "User-Agent")
	testing.expect_value(t, headers[1].value, "\343\201\262\343/1.0")

	_, _, st = parse_req_str("GET / HTTP/1.0\r\nfoo: \r\nfoo: b\r\n  \tc\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)

	_, _, st = parse_req_str("GET / HTTP/1.0\r\nfoo : ab\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)

}

@(test)
test_parse_request_incomplete_and_errors :: proc(t: ^testing.T) {
	headers: [4]Header
	line: Request_Line
	st: Status
	line, _, st = parse_req_str("GET", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.method, "")
	line, _, st = parse_req_str("GET ", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.method, "GET")
	line, _, st = parse_req_str("GET /", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.target, "")
	line, _, st = parse_req_str("GET / ", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.target, "/")
	_, _, st = parse_req_str("GET / H", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	_, _, st = parse_req_str("GET / HTTP/1.", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	line, _, st = parse_req_str("GET / HTTP/1.0", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.minor_version, -1)
	line, _, st = parse_req_str("GET / HTTP/1.0\r", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.minor_version, 0)

	slow := "GET /hoge HTTP/1.0\r\n\r"
	_, _, st = parse_req_str(slow[:len(slow) - 1], headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	_, _, st = parse_req_str(slow, headers[:], len(slow) - 1)
	testing.expect_value(t, st, Status.Incomplete)
	slow_ok := "GET /hoge HTTP/1.0\r\n\r\n"
	_, _, st = parse_req_str(slow_ok, headers[:], len(slow_ok) - 1)
	testing.expect_value(t, st, Status.Complete)

	_, _, st = parse_req_str(" / HTTP/1.0\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)
	_, _, st = parse_req_str("GET  HTTP/1.0\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)
	_, _, st = parse_req_str("GET / HTTP/1.0\r\n:a\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)
	_, _, st = parse_req_str("GET / HTTP/1.0\r\n :a\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)

	bad := []string{
		"G\x00T / HTTP/1.0\r\n\r\n",
		"G\tT / HTTP/1.0\r\n\r\n",
		":GET / HTTP/1.0\r\n\r\n",
		"GET /\x7fhello HTTP/1.0\r\n\r\n",
		"GET / HTTP/1.0\r\na\x00b: c\r\n\r\n",
		"GET / HTTP/1.0\r\nab: c\x00d\r\n\r\n",
		"GET / HTTP/1.0\r\na\x1bb: c\r\n\r\n",
		"GET / HTTP/1.0\r\nab: c\x1b\r\n\r\n",
		"GET / HTTP/1.0\r\n/: 1\r\n\r\n",
		"GET / HTTP/1.0\r\n\x7b: 1\r\n\r\n",
	}
	for s in bad {
		_, _, bst := parse_req_str(s, headers[:])
		testing.expect_value(t, bst, Status.Invalid)
	}

	line, _, st = parse_req_str("GET /\xa0 HTTP/1.0\r\nh: c\xa2y\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.target, "/\xa0")
	testing.expect_value(t, headers[0].value, "c\xa2y")

	_, _, st = parse_req_str("GET / HTTP/1.0\r\n\x7c\x7e: 1\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, headers[0].name, "|~")

	_, _, st = parse_req_str("GET / HTTP/1.0\r\nfoo: a \t \r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, headers[0].value, "a")

	_, _, st = parse_req_str("GET   /   HTTP/1.0\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
}

@(test)
test_parse_response_pico :: proc(t: ^testing.T) {
	headers: [4]Header
	line, consumed, st := parse_resp_str("HTTP/1.0 200 OK\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, consumed, len("HTTP/1.0 200 OK\r\n\r\n"))
	testing.expect_value(t, line.header_count, 0)
	testing.expect_value(t, line.status, u16(200))
	testing.expect_value(t, line.minor_version, 0)
	testing.expect_value(t, line.reason, "OK")

	_, _, st = parse_resp_str("HTTP/1.0 200 OK\r\n\r", headers[:])
	testing.expect_value(t, st, Status.Incomplete)

	line, _, st = parse_resp_str("HTTP/1.1 200 OK\r\nHost: example.com\r\nCookie: \r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.header_count, 2)
	testing.expect_value(t, line.minor_version, 1)
	testing.expect_value(t, line.status, u16(200))
	testing.expect_value(t, line.reason, "OK")
	testing.expect_value(t, headers[0].name, "Host")
	testing.expect_value(t, headers[0].value, "example.com")
	testing.expect_value(t, headers[1].name, "Cookie")
	testing.expect_value(t, headers[1].value, "")

	_, _, st = parse_resp_str("HTTP/1.0 200 OK\r\nfoo: \r\nfoo: b\r\n  \tc\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)

	line, _, st = parse_resp_str("HTTP/1.0 500 Internal Server Error\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.status, u16(500))
	testing.expect_value(t, line.reason, "Internal Server Error")

}

@(test)
test_parse_response_incomplete :: proc(t: ^testing.T) {
	headers: [4]Header
	line: Response_Line
	st: Status
	_, _, st = parse_resp_str("H", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	_, _, st = parse_resp_str("HTTP/1.", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	line, _, st = parse_resp_str("HTTP/1.1", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.minor_version, -1)
	line, _, st = parse_resp_str("HTTP/1.1 ", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.minor_version, 1)
	line, _, st = parse_resp_str("HTTP/1.1 2", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	line, _, st = parse_resp_str("HTTP/1.1 200", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.status, u16(0))
	line, _, st = parse_resp_str("HTTP/1.1 200 ", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.status, u16(200))
	_, _, st = parse_resp_str("HTTP/1.1 200 O", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	line, _, st = parse_resp_str("HTTP/1.1 200 OK\r", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.reason, "")
	line, _, st = parse_resp_str("HTTP/1.1 200 OK\r\n", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.reason, "OK")
	line, _, st = parse_resp_str("HTTP/1.1 200 OK\n", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.reason, "OK")

	line, _, st = parse_resp_str("HTTP/1.1 200 OK\r\nA: 1\r", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.header_count, 0)
	line, _, st = parse_resp_str("HTTP/1.1 200 OK\r\nA: 1\r\n", headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	testing.expect_value(t, line.header_count, 1)
	testing.expect_value(t, headers[0].name, "A")
	testing.expect_value(t, headers[0].value, "1")

	slow := "HTTP/1.0 200 OK\r\n\r"
	_, _, st = parse_resp_str(slow[:len(slow) - 1], headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	_, _, st = parse_resp_str(slow, headers[:], len(slow) - 1)
	testing.expect_value(t, st, Status.Incomplete)
	slow_ok := "HTTP/1.0 200 OK\r\n\r\n"
	_, _, st = parse_resp_str(slow_ok, headers[:], len(slow_ok) - 1)
	testing.expect_value(t, st, Status.Complete)

}

@(test)
test_parse_response_errors :: proc(t: ^testing.T) {
	headers: [4]Header
	line: Response_Line
	st: Status
	bad := []string{
		"HTTP/1. 200 OK\r\n\r\n",
		"HTTP/1.2z 200 OK\r\n\r\n",
		"HTTP/1.1  OK\r\n\r\n",
		"HTTP/1.1 099 OK\r\n\r\n",
		"HTTP/1.1 600 OK\r\n\r\n",
		"HTTP/1.1 200X\r\n\r\n",
		"HTTP/1.1 200X \r\n\r\n",
		"HTTP/1.1 200X OK\r\n\r\n",
	}
	for s in bad {
		_, _, bst := parse_resp_str(s, headers[:])
		testing.expect_value(t, bst, Status.Invalid)
	}
	line, _, st = parse_resp_str("HTTP/1.1 200\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.reason, "")
	line, _, st = parse_resp_str("HTTP/1.1 599 OK\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.status, u16(599))
	_, _, st = parse_resp_str("HTTP/1.1 200 OK\r\nbar: \t b\t \t\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, headers[0].value, "b")
	line, _, st = parse_resp_str("HTTP/1.1   200   OK\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.reason, "OK")
}

@(test)
test_parse_headers_pico :: proc(t: ^testing.T) {
	headers: [4]Header
	s := "Host: example.com\r\nCookie: \r\n\r\n"
	c, st := parse_headers(transmute([]byte)s, headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, c, len(s))
	testing.expect_value(t, headers_count(headers[:]), 2)
	testing.expect_value(t, headers[0].name, "Host")
	testing.expect_value(t, headers[0].value, "example.com")
	testing.expect_value(t, headers[1].name, "Cookie")
	testing.expect_value(t, headers[1].value, "")

	c, st = parse_headers(transmute([]byte)s, headers[:], 1)
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, c, len(s))
	testing.expect_value(t, headers_count(headers[:]), 2)

	s = "Host: example.com\r\nCookie: \r\n\r"
	_, st = parse_headers(transmute([]byte)s, headers[:])
	testing.expect_value(t, st, Status.Incomplete)

	s = "Host: e\x7fample.com\r\nCookie: \r\n\r"
	_, st = parse_headers(transmute([]byte)s, headers[:])
	testing.expect_value(t, st, Status.Invalid)
}

@(test)
test_strict_rules_and_limits :: proc(t: ^testing.T) {
	headers: [4]Header
	// Bare LF line endings are accepted.
	line, _, st := parse_req_str("GET / HTTP/1.1\nHost: x\n\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, line.target, "/")
	testing.expect_value(t, headers[0].value, "x")
	// A bare CR is invalid.
	_, _, st = parse_req_str("GET / HTTP/1.1\rHost: x\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)
	// Obsolete line folding is rejected.
	_, _, st = parse_req_str("GET / HTTP/1.1\r\nHost: x\r\n folded\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)
	// Header value CTL (except HTAB) and DEL are rejected; HTAB is kept.
	_, _, st = parse_req_str("GET / HTTP/1.1\r\nX: a\x01b\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)
	_, _, st = parse_req_str("GET / HTTP/1.1\r\nX: a\x7fb\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Invalid)
	_, _, st = parse_req_str("GET / HTTP/1.1\r\nX: a\tb\r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, headers[0].value, "a\tb")
	// Trailing OWS trimmed.
	_, _, st = parse_req_str("GET / HTTP/1.1\r\nX: \t value \t \r\n\r\n", headers[:])
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, headers[0].value, "value")
	// Too many headers.
	small: [5]Header
	_, _, st = parse_req_str("GET / HTTP/1.1\r\nHost: a\r\nA: b\r\nB: c\r\nC: d\r\nD: e\r\n\r\n", small[:])
	testing.expect_value(t, st, Status.Complete)
	_, _, st = parse_req_str("GET / HTTP/1.1\r\nHost: a\r\nA: b\r\nB: c\r\nC: d\r\nD: e\r\nE: f\r\n\r\n", small[:])
	testing.expect_value(t, st, Status.Too_Many_Headers)
	// Head size limit.
	buf := make([]byte, 128)
	defer delete(buf)
	copy(buf, "HTTP/1.1 200 OK\r\nX: ")
	// truncated/incomplete within limit
	_, st = parse_response(buf[:20], &Response_Line{}, headers[:])
	testing.expect_value(t, st, Status.Incomplete)
	_, st = parse_response(buf[:20], &Response_Line{}, headers[:], 0, 21)
	testing.expect_value(t, st, Status.Incomplete)
	repeat := strings.repeat("a", 30, context.temp_allocator)
	complete := strings.concatenate([]string{"HTTP/1.1 200 OK\r\nX: ", repeat, "\r\n\r\n"}, context.temp_allocator)
	_, st = parse_response(transmute([]byte)complete, &Response_Line{}, headers[:], 0, 20)
	testing.expect_value(t, st, Status.Too_Large)
	_, st = parse_response(transmute([]byte)complete, &Response_Line{}, headers[:], 0, len(complete))
	testing.expect_value(t, st, Status.Complete)
}

@(test)
test_helpers :: proc(t: ^testing.T) {
	headers := []Header{
		{name = "Content-Length", value = "5"},
		{name = "x-test", value = "Value"},
		{name = "content-length", value = "5"},
	}
	v, found := header_get(headers, "X-Test")
	testing.expect(t, found && v == "Value", "header_get failed")
	_, found = header_get(headers, "Missing")
	testing.expect(t, !found, "missing header matched")
	cl, cl_ok := parse_content_length(headers)
	testing.expect(t, cl_ok, "content-length failed")
	testing.expect_value(t, cl, Maybe(u64)(5))
	conflict := []Header{{name = "content-length", value = "5"}, {name = "Content-Length", value = "6"}}
	_, cl_ok = parse_content_length(conflict)
	testing.expect(t, !cl_ok, "conflicting content-length accepted")
	bad := []Header{{name = "Content-Length", value = "99999999999999999999999"}}
	_, cl_ok = parse_content_length(bad)
	testing.expect(t, !cl_ok, "overflow content-length accepted")

	v64, ok64 := parse_u64_decimal("18446744073709551615")
	testing.expect(t, ok64 && v64 == max(u64), "max u64 failed")
	_, ok64 = parse_u64_decimal("18446744073709551616")
	testing.expect(t, !ok64, "overflow accepted")
}

@(test)
test_every_split_point :: proc(t: ^testing.T) {
	req_head := "GET /files/archive.tar.gz?x=1 HTTP/1.1\r\nHost: example.com\r\nUser-Agent: test/1.0\r\nAccept: */*\r\n\r\n"
	resp_head := "HTTP/1.1 206 Partial Content\r\nServer: nginx\r\nContent-Length: 100\r\nContent-Range: bytes 0-99/200\r\nETag: \"abc\"\r\n\r\n"
	headers_a: [16]Header
	headers_b: [16]Header
	ref_line, ref_consumed, ref_st := parse_req_str(req_head, headers_a[:])
	testing.expect_value(t, ref_st, Status.Complete)
	for split in 0 ..< len(req_head) {
		_, _, st := parse_req_str(req_head[:split], headers_b[:])
		if split == 0 || split < len(req_head) {
			testing.expect_value(t, st, Status.Incomplete)
		}
		line, consumed, st2 := parse_req_str(req_head, headers_b[:], split)
		testing.expect_value(t, st2, Status.Complete)
		testing.expect_value(t, consumed, ref_consumed)
		testing.expect_value(t, line.method, ref_line.method)
		testing.expect_value(t, line.target, ref_line.target)
		n := line.header_count
		testing.expect_value(t, n, ref_line.header_count)
		for i in 0 ..< n {
			testing.expect_value(t, headers_b[i].name, headers_a[i].name)
			testing.expect_value(t, headers_b[i].value, headers_a[i].value)
		}
	}
	ref_resp_line, ref_resp_consumed, ref_resp_st := parse_resp_str(resp_head, headers_a[:])
	testing.expect_value(t, ref_resp_st, Status.Complete)
	for split in 0 ..< len(resp_head) {
		_, _, st := parse_resp_str(resp_head[:split], headers_b[:])
		testing.expect_value(t, st, Status.Incomplete)
		line, consumed, st2 := parse_resp_str(resp_head, headers_b[:], split)
		testing.expect_value(t, st2, Status.Complete)
		testing.expect_value(t, consumed, ref_resp_consumed)
		testing.expect_value(t, line.status, ref_resp_line.status)
		testing.expect_value(t, line.reason, ref_resp_line.reason)
		n := line.header_count
		testing.expect_value(t, n, ref_resp_line.header_count)
		for i in 0 ..< n {
			testing.expect_value(t, headers_b[i].name, headers_a[i].name)
			testing.expect_value(t, headers_b[i].value, headers_a[i].value)
		}
	}
	// Three-way splits too.
	mid := len(resp_head) / 2
	for split in 0 ..< mid {
		_, _, st := parse_resp_str(resp_head[:split], headers_b[:])
		testing.expect_value(t, st, Status.Incomplete)
		_, _, st = parse_resp_str(resp_head[:mid], headers_b[:], split)
		testing.expect_value(t, st, Status.Incomplete)
		_, _, st = parse_resp_str(resp_head, headers_b[:], mid)
		testing.expect_value(t, st, Status.Complete)
	}
}

@(test)
test_zero_allocations :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	req_head := transmute([]byte)string("GET / HTTP/1.1\r\nHost: example.com\r\nAccept: */*\r\n\r\n")
	resp_head := transmute([]byte)string("HTTP/1.1 200 OK\r\nServer: x\r\nContent-Length: 0\r\n\r\n")
	headers: [16]Header
	line: Request_Line
	_, _ = parse_request(req_head, &line, headers[:])
	rline: Response_Line
	_, _ = parse_response(resp_head, &rline, headers[:])
	_, _ = parse_headers(req_head[16:], headers[:])
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
}

@(private)
Fuzz_Rng :: struct {
	state: u64,
}

@(private)
fuzz_next :: proc(rng: ^Fuzz_Rng) -> u64 {
	x := rng.state
	x = x ~ (x << 13)
	x = x ~ (x >> 7)
	x = x ~ (x << 17)
	rng.state = x
	return x
}

@(private)
fuzz_expect_req :: proc(t: ^testing.T, al: Request_Line, ac: int, ah: []Header, bl: Request_Line, bc: int, bh: []Header) {
	testing.expect_value(t, ac, bc)
	testing.expect_value(t, al.method, bl.method)
	testing.expect_value(t, al.target, bl.target)
	testing.expect_value(t, al.minor_version, bl.minor_version)
	testing.expect_value(t, al.header_count, bl.header_count)
	n := al.header_count
	if n > len(ah) { n = len(ah) }
	if n > len(bh) { n = len(bh) }
	for i in 0 ..< n {
		testing.expect_value(t, ah[i].name, bh[i].name)
		testing.expect_value(t, ah[i].value, bh[i].value)
	}
}

@(private)
fuzz_expect_resp :: proc(t: ^testing.T, al: Response_Line, ac: int, ah: []Header, bl: Response_Line, bc: int, bh: []Header) {
	testing.expect_value(t, ac, bc)
	testing.expect_value(t, al.status, bl.status)
	testing.expect_value(t, al.reason, bl.reason)
	testing.expect_value(t, al.minor_version, bl.minor_version)
	testing.expect_value(t, al.header_count, bl.header_count)
	n := al.header_count
	if n > len(ah) { n = len(ah) }
	if n > len(bh) { n = len(bh) }
	for i in 0 ..< n {
		testing.expect_value(t, ah[i].name, bh[i].name)
		testing.expect_value(t, ah[i].value, bh[i].value)
	}
}

@(private)
fuzz_expect_headers :: proc(t: ^testing.T, ac: int, ah: []Header, bc: int, bh: []Header) {
	testing.expect_value(t, ac, bc)
	na := headers_count(ah)
	nb := headers_count(bh)
	testing.expect_value(t, na, nb)
	n := na
	if n > len(ah) { n = len(ah) }
	if n > len(bh) { n = len(bh) }
	for i in 0 ..< n {
		testing.expect_value(t, ah[i].name, bh[i].name)
		testing.expect_value(t, ah[i].value, bh[i].value)
	}
}

@(private)
fuzz_check_request :: proc(t: ^testing.T, rng: ^Fuzz_Rng, data: []byte) {
	hr, hi, ht: [16]Header
	rl, il, tl: Request_Line
	rc, rs := parse_request(data, &rl, hr[:])
	if len(data) == 0 {
		ic, is := parse_request(data, &il, hi[:])
		testing.expect_value(t, is, rs)
		testing.expect_value(t, ic, rc)
		return
	}
	prev := 0
	for {
		step := 1 + int(fuzz_next(rng) % 9)
		next := prev + step
		if next > len(data) { next = len(data) }
		pref := data[:next]
		ic, is := parse_request(pref, &il, hi[:], prev)
		tc, ts := parse_request(pref, &tl, ht[:])
		if is != .Incomplete || ts == .Complete {
			if ts == .Complete {
				testing.expect_value(t, is, Status.Complete)
			} else if is == .Complete {
				testing.expect_value(t, ts, Status.Complete)
			}
			if ts == .Complete {
				fuzz_expect_req(t, tl, tc, ht[:], il, ic, hi[:])
			}
			if is == .Complete && rs == .Complete {
				fuzz_expect_req(t, rl, rc, hr[:], il, ic, hi[:])
			}
			break
		}
		if next == len(data) {
			if rs == .Complete {
				testing.expect_value(t, is, Status.Complete)
				fuzz_expect_req(t, rl, rc, hr[:], il, ic, hi[:])
			} else if is != .Incomplete {
				testing.expect_value(t, is, rs)
			}
			break
		}
		prev = next
	}
}

@(private)
fuzz_check_response :: proc(t: ^testing.T, rng: ^Fuzz_Rng, data: []byte) {
	hr, hi, ht: [16]Header
	rl, il, tl: Response_Line
	rc, rs := parse_response(data, &rl, hr[:])
	if len(data) == 0 {
		ic, is := parse_response(data, &il, hi[:])
		testing.expect_value(t, is, rs)
		testing.expect_value(t, ic, rc)
		return
	}
	prev := 0
	for {
		step := 1 + int(fuzz_next(rng) % 9)
		next := prev + step
		if next > len(data) { next = len(data) }
		pref := data[:next]
		ic, is := parse_response(pref, &il, hi[:], prev)
		tc, ts := parse_response(pref, &tl, ht[:])
		if is != .Incomplete || ts == .Complete {
			if ts == .Complete {
				testing.expect_value(t, is, Status.Complete)
			} else if is == .Complete {
				testing.expect_value(t, ts, Status.Complete)
			}
			if ts == .Complete {
				fuzz_expect_resp(t, tl, tc, ht[:], il, ic, hi[:])
			}
			if is == .Complete && rs == .Complete {
				fuzz_expect_resp(t, rl, rc, hr[:], il, ic, hi[:])
			}
			break
		}
		if next == len(data) {
			if rs == .Complete {
				testing.expect_value(t, is, Status.Complete)
				fuzz_expect_resp(t, rl, rc, hr[:], il, ic, hi[:])
			} else if is != .Incomplete {
				testing.expect_value(t, is, rs)
			}
			break
		}
		prev = next
	}
}

@(private)
fuzz_check_headers :: proc(t: ^testing.T, rng: ^Fuzz_Rng, data: []byte) {
	hr, hi, ht: [16]Header
	rc, rs := parse_headers(data, hr[:])
	if len(data) == 0 {
		ic, is := parse_headers(data, hi[:])
		testing.expect_value(t, is, rs)
		testing.expect_value(t, ic, rc)
		return
	}
	prev := 0
	for {
		step := 1 + int(fuzz_next(rng) % 9)
		next := prev + step
		if next > len(data) { next = len(data) }
		pref := data[:next]
		ic, is := parse_headers(pref, hi[:], prev)
		tc, ts := parse_headers(pref, ht[:])
		if is != .Incomplete || ts == .Complete {
			if ts == .Complete {
				testing.expect_value(t, is, Status.Complete)
			} else if is == .Complete {
				testing.expect_value(t, ts, Status.Complete)
			}
			if ts == .Complete {
				fuzz_expect_headers(t, tc, ht[:], ic, hi[:])
			}
			if is == .Complete && rs == .Complete {
				fuzz_expect_headers(t, rc, hr[:], ic, hi[:])
			}
			break
		}
		if next == len(data) {
			if rs == .Complete {
				testing.expect_value(t, is, Status.Complete)
				fuzz_expect_headers(t, rc, hr[:], ic, hi[:])
			} else if is != .Incomplete {
				testing.expect_value(t, is, rs)
			}
			break
		}
		prev = next
	}
}

@(test)
test_fuzz_parse_incremental_vs_oneshot :: proc(t: ^testing.T) {
	rng := Fuzz_Rng{state = 0x9E37_79B9_7F4A_7C15}
	alphabet := "abcXYZ019-: \t\r\n\x00\x7f;/&%._\xff"
	templates := []struct {
		kind: int,
		data: string,
	}{
		{0, "GET / HTTP/1.1\r\n\r\n"},
		{0, "POST /a/b?c=1 HTTP/1.0\r\nHost: example.com\r\nContent-Length: 0\r\n\r\n"},
		{0, "PATCH /x HTTP/1.1\nX-Digit-1: a\tb \n\n"},
		{0, "GET /q HTTP/1.1\r\nA: 1\r\nB: two\t\r\nC: 3\r\n\r\n"},
		{1, "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n"},
		{1, "HTTP/1.0 404 Not Found\r\nServer: x\r\n\r\n"},
		{1, "HTTP/1.1 599 Oops\r\nA: b\r\nC: d\r\n\r\n"},
		{1, "HTTP/1.1 204 \r\n\r\n"},
		{2, "Host: example.com\r\n\r\n"},
		{2, "A: 1\r\nB: two\t\r\nX-1: v\r\n\r\n"},
		{2, "X: a\tb \t\r\n\r\n"},
	}
	buf: [256]byte
	for _ in 0 ..< 220 {
		tc := templates[int(fuzz_next(&rng) % u64(len(templates)))]
		n := len(tc.data)
		copy(buf[:n], tc.data)
		if n > 1 && fuzz_next(&rng) % 3 == 0 {
			n = int(fuzz_next(&rng) % u64(n + 1))
		}
		if n > 0 && fuzz_next(&rng) % 4 == 0 {
			buf[int(fuzz_next(&rng) % u64(n))] = alphabet[int(fuzz_next(&rng) % u64(len(alphabet)))]
		}
		data := buf[:n]
		switch tc.kind {
		case 0:
			fuzz_check_request(t, &rng, data)
		case 1:
			fuzz_check_response(t, &rng, data)
		case 2:
			fuzz_check_headers(t, &rng, data)
		}
	}
	for _ in 0 ..< 450 {
		n := int(fuzz_next(&rng) % 150)
		for i in 0 ..< n {
			buf[i] = alphabet[int(fuzz_next(&rng) % u64(len(alphabet)))]
		}
		if n >= 4 && fuzz_next(&rng) % 2 == 0 {
			p := int(fuzz_next(&rng) % u64(n - 3))
			buf[p] = '\r'
			buf[p + 1] = '\n'
			buf[p + 2] = '\r'
			buf[p + 3] = '\n'
		}
		kind := int(fuzz_next(&rng) % 3)
		data := buf[:n]
		switch kind {
		case 0:
			fuzz_check_request(t, &rng, data)
		case 1:
			fuzz_check_response(t, &rng, data)
		case 2:
			fuzz_check_headers(t, &rng, data)
		}
	}
	// Valid heads at every truncation point: truncated prefix is Incomplete,
	// and the full head with last_len=truncated matches one-shot parsing.
	for tc in templates {
		n := len(tc.data)
		copy(buf[:n], tc.data)
		full := buf[:n]
		h1, h2: [16]Header
		switch tc.kind {
		case 0:
			rl: Request_Line
			rc, rs := parse_request(full, &rl, h1[:])
			testing.expect_value(t, rs, Status.Complete)
			for p in 0 ..< n {
				il: Request_Line
				_, is := parse_request(full[:p], &il, h2[:])
				testing.expect_value(t, is, Status.Incomplete)
				fl: Request_Line
				fc, fs := parse_request(full, &fl, h2[:], p)
				testing.expect_value(t, fs, Status.Complete)
				fuzz_expect_req(t, rl, rc, h1[:], fl, fc, h2[:])
			}
		case 1:
			rl: Response_Line
			rc, rs := parse_response(full, &rl, h1[:])
			testing.expect_value(t, rs, Status.Complete)
			for p in 0 ..< n {
				il: Response_Line
				_, is := parse_response(full[:p], &il, h2[:])
				testing.expect_value(t, is, Status.Incomplete)
				fl: Response_Line
				fc, fs := parse_response(full, &fl, h2[:], p)
				testing.expect_value(t, fs, Status.Complete)
				fuzz_expect_resp(t, rl, rc, h1[:], fl, fc, h2[:])
			}
		case 2:
			rc, rs := parse_headers(full, h1[:])
			testing.expect_value(t, rs, Status.Complete)
			for p in 0 ..< n {
				_, is := parse_headers(full[:p], h2[:])
				testing.expect_value(t, is, Status.Incomplete)
				fc, fs := parse_headers(full, h2[:], p)
				testing.expect_value(t, fs, Status.Complete)
				fuzz_expect_headers(t, rc, h1[:], fc, h2[:])
			}
		}
	}
}
