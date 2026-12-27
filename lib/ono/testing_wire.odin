package ono

import "core:strconv"
import "core:strings"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

// test_out_text appends text to the request buffer.
@(private)
test_out_text :: proc(t: ^Test_Client($S), text: string) -> bool {
	if _, err := append_string(&t.out, text); err != nil {
		t.write_error = .Out_Of_Memory
		return false
	}
	return true
}

// test_out_bytes appends bytes to the request buffer.
@(private)
test_out_bytes :: proc(t: ^Test_Client($S), data: []u8) -> bool {
	if len(data) == 0 {
		return true
	}
	if _, err := append(&t.out, ..data); err != nil {
		t.write_error = .Out_Of_Memory
		return false
	}
	return true
}

// test_name_ok tells whether a header name is a non-empty token without line breaks.
@(private)
test_name_ok :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for c in transmute([]u8)name {
		if c <= 0x20 || c >= 0x7f || c == ':' {
			return false
		}
	}
	return true
}

// test_value_ok tells whether a header value has no line breaks or NUL bytes.
@(private)
test_value_ok :: proc(value: string) -> bool {
	for c in transmute([]u8)value {
		if c == '\r' || c == '\n' || c == 0 {
			return false
		}
	}
	return true
}

// test_build_request writes the HTTP/1.1 request into t.out.
@(private)
test_build_request :: proc(
	t: ^Test_Client($S),
	method, target: string,
	body: []u8,
	headers: []Header_Pair,
) -> Test_Error {
	if len(method) == 0 || len(target) == 0 || !test_name_ok(method) {
		return .Bad_Request
	}
	for c in transmute([]u8)target {
		if c <= 0x20 || c == 0x7f {
			return .Bad_Request
		}
	}
	has_host, has_length, has_encoding, has_cookie := false, false, false, false
	for h in headers {
		if !test_name_ok(h.name) || !test_value_ok(h.value) {
			return .Bad_Request
		}
		if eq_ci_ascii(h.name, "Host") {
			has_host = true
		} else if eq_ci_ascii(h.name, "Content-Length") {
			has_length = true
		} else if eq_ci_ascii(h.name, "Transfer-Encoding") {
			has_encoding = true
		} else if eq_ci_ascii(h.name, "Cookie") {
			has_cookie = true
		}
	}
	clear(&t.out)
	t.out_pos = 0
	if !test_out_text(t, method) || !test_out_text(t, " ") || !test_out_text(t, target) ||
	   !test_out_text(t, " HTTP/1.1\r\n") {
		return .Out_Of_Memory
	}
	if !has_host && !test_out_text(t, "Host: localhost\r\n") {
		return .Out_Of_Memory
	}
	for h in headers {
		if !test_out_text(t, h.name) || !test_out_text(t, ": ") || !test_out_text(t, h.value) ||
		   !test_out_text(t, "\r\n") {
			return .Out_Of_Memory
		}
	}
	if body != nil && !has_length && !has_encoding {
		buf: [24]u8
		text := strconv.write_int(buf[:], i64(len(body)), 10)
		if !test_out_text(t, "Content-Length: ") || !test_out_text(t, text) ||
		   !test_out_text(t, "\r\n") {
			return .Out_Of_Memory
		}
	}
	if t.options.keep_cookies && !has_cookie && len(t.cookies) > 0 {
		if !test_out_text(t, "Cookie: ") {
			return .Out_Of_Memory
		}
		for c, i in t.cookies {
			if i > 0 && !test_out_text(t, "; ") {
				return .Out_Of_Memory
			}
			if !test_out_text(t, c.name) || !test_out_text(t, "=") || !test_out_text(t, c.value) {
				return .Out_Of_Memory
			}
		}
		if !test_out_text(t, "\r\n") {
			return .Out_Of_Memory
		}
	}
	if !test_out_text(t, "\r\n") || !test_out_bytes(t, body) {
		return .Out_Of_Memory
	}
	t.head_request = eq_ci_ascii(method, "HEAD")
	return .None
}

// test_copy_headers copies the parsed head headers into owned text and fills t.answer.headers.
@(private)
test_copy_headers :: proc(t: ^Test_Client($S), headers: []parse.Header) -> Test_Error {
	if len(headers) == 0 {
		t.answer.headers = nil
		return .None
	}
	total := 0
	for h in headers {
		total += len(h.name) + len(h.value)
	}
	if rerr := resize(&t.head_copy, total); rerr != nil {
		return .Out_Of_Memory
	}
	off := 0
	for h in headers {
		name_start := off
		copy(t.head_copy[off:], transmute([]u8)h.name)
		off += len(h.name)
		value_start := off
		copy(t.head_copy[off:], transmute([]u8)h.value)
		off += len(h.value)
		pair := Header_Pair{
			name  = string(t.head_copy[name_start:name_start + len(h.name)]),
			value = string(t.head_copy[value_start:off]),
		}
		if _, err := append(&t.headers, pair); err != nil {
			return .Out_Of_Memory
		}
	}
	t.answer.headers = t.headers[:]
	return .None
}

// test_parse_head parses the head once it has arrived and picks the body framing.
@(private)
test_parse_head :: proc(t: ^Test_Client($S)) -> (ready: bool, err: Test_Error) {
	line: parse.Response_Line
	storage: [parse.MAX_HEADERS]parse.Header
	consumed, status := parse.parse_response(t.raw[:], &line, storage[:])
	switch status {
	case .Complete:
	case .Incomplete:
		return false, .None
	case .Invalid, .Too_Many_Headers:
		return false, .Bad_Response
	case .Too_Large:
		return false, .Too_Large
	}
	t.head_done = true
	t.head_len = consumed
	t.head_status = int(line.status)
	if cerr := test_copy_headers(t, storage[:line.header_count]); cerr != .None {
		return false, cerr
	}
	t.answer.status = t.head_status
	if t.head_request || t.head_status == 204 || t.head_status == 304 ||
	   (t.head_status >= 100 && t.head_status < 200) {
		t.body_mode = .None
		return true, .None
	}
	if te, has_te := parse.header_get(storage[:line.header_count], "Transfer-Encoding"); has_te &&
	   header_list_contains(te, "chunked") {
		t.body_mode = .Chunked
		return true, .None
	}
	if cl_text, has_cl := parse.header_get(storage[:line.header_count], "Content-Length"); has_cl {
		length, parsed := parse.parse_u64_decimal(cl_text)
		if !parsed {
			return false, .Bad_Response
		}
		if length > TEST_MAX_RESPONSE_BYTES {
			return false, .Too_Large
		}
		t.body_mode = .Length
		t.content_length = length
		return true, .None
	}
	t.body_mode = .Close
	return true, .None
}

// test_update_answer parses the received bytes and returns whether the answer is complete.
@(private)
test_update_answer :: proc(t: ^Test_Client($S)) -> bool {
	a := &t.answer
	a.error = .None
	if t.parse_error != .None {
		a.error = t.parse_error
		return false
	}
	if !t.head_done {
		ready, herr := test_parse_head(t)
		if herr != .None {
			t.parse_error = herr
			a.error = herr
			return false
		}
		if !ready {
			if t.peer_ended || t.sock_closed {
				t.parse_error = .Closed
				a.error = .Closed
			}
			return false
		}
	}
	complete := false
	switch t.body_mode {
	case .None:
		a.body = nil
		complete = true
	case .Length:
		available := len(t.raw) - t.head_len
		if u64(available) >= t.content_length {
			n := int(t.content_length)
			a.body = t.raw[t.head_len:t.head_len + n]
			complete = true
		} else {
			a.body = t.raw[t.head_len:]
			if t.peer_ended || t.sock_closed {
				t.parse_error = .Closed
				a.error = .Closed
			}
		}
	case .Close:
		a.body = t.raw[t.head_len:]
		if t.peer_ended || t.sock_closed {
			complete = true
		}
	case .Chunked:
		clear(&t.decode)
		if len(t.raw) > t.head_len {
			if _, err := append(&t.decode, ..t.raw[t.head_len:]); err != nil {
				t.parse_error = .Out_Of_Memory
				a.error = .Out_Of_Memory
				return false
			}
		}
		dec := parse.Chunked_Decoder{consume_trailer = true}
		decoded, _, status := parse.decode_chunked(&dec, t.decode[:])
		switch status {
		case .Complete:
			a.body = t.decode[:decoded]
			complete = true
		case .Incomplete:
			a.body = t.decode[:decoded]
			if t.peer_ended || t.sock_closed {
				t.parse_error = .Closed
				a.error = .Closed
			}
		case .Invalid, .Too_Many_Headers, .Too_Large:
			t.parse_error = .Bad_Response
			a.error = .Bad_Response
		}
	}
	if complete {
		a.error = .None
		return true
	}
	if a.error == .None && t.write_error != .None {
		a.error = t.write_error
	}
	return false
}

// test_cookie_remove drops a cookie by name.
@(private)
test_cookie_remove :: proc(t: ^Test_Client($S), name: string) {
	for c, i in t.cookies {
		if c.name == name {
			delete(c.name, t.allocator)
			delete(c.value, t.allocator)
			unordered_remove(&t.cookies, i)
			return
		}
	}
}

// test_cookie_set adds or replaces a cookie.
@(private)
test_cookie_set :: proc(t: ^Test_Client($S), name, value: string) {
	for &c in t.cookies {
		if c.name == name {
			new_value, err := strings.clone(value, t.allocator)
			if err != nil {
				return
			}
			delete(c.value, t.allocator)
			c.value = new_value
			return
		}
	}
	name_copy, nerr := strings.clone(name, t.allocator)
	value_copy, verr := strings.clone(value, t.allocator)
	if nerr != nil || verr != nil {
		if nerr == nil {
			delete(name_copy, t.allocator)
		}
		if verr == nil {
			delete(value_copy, t.allocator)
		}
		return
	}
	if _, err := append(&t.cookies, Header_Pair{name = name_copy, value = value_copy}); err != nil {
		delete(name_copy, t.allocator)
		delete(value_copy, t.allocator)
	}
}

// test_cookie_store reads one Set-Cookie header value into the jar.
@(private)
test_cookie_store :: proc(t: ^Test_Client($S), header: string) {
	first := header
	if semi := strings.index_byte(header, ';'); semi >= 0 {
		first = header[:semi]
	}
	eq := strings.index_byte(first, '=')
	if eq <= 0 {
		return
	}
	name := strings.trim_space(first[:eq])
	value := strings.trim_space(first[eq + 1:])
	if len(name) == 0 {
		return
	}
	remove := false
	rest := header[len(first):]
	for len(rest) > 0 {
		if rest[0] == ';' {
			rest = rest[1:]
		}
		next := strings.index_byte(rest, ';')
		part := rest[:next] if next >= 0 else rest
		rest = rest[next + 1:] if next >= 0 else ""
		part = strings.trim_space(part)
		attr_eq := strings.index_byte(part, '=')
		if attr_eq < 0 {
			continue
		}
		attr_name := strings.trim_space(part[:attr_eq])
		attr_value := strings.trim_space(part[attr_eq + 1:])
		if eq_ci_ascii(attr_name, "Max-Age") {
			if seconds, ok := strconv.parse_i64_of_base(attr_value, 10); ok && seconds <= 0 {
				remove = true
			}
		}
	}
	if remove {
		test_cookie_remove(t, name)
		return
	}
	test_cookie_set(t, name, value)
}

// test_finalize_answer reads a complete answer: it saves cookies and remembers a close.
@(private)
test_finalize_answer :: proc(t: ^Test_Client($S)) {
	if t.cookies_done {
		return
	}
	t.cookies_done = true
	if t.answer.error != .None {
		return
	}
	if v, ok := test_header(&t.answer, "Connection"); ok && header_list_contains(v, "close") {
		t.last_close = true
	}
	if t.options.keep_cookies {
		for h in t.answer.headers {
			if eq_ci_ascii(h.name, "Set-Cookie") {
				test_cookie_store(t, h.value)
			}
		}
	}
}

// test_remaining_ms returns the wait left in milliseconds, or zero when the limit passed.
@(private)
test_remaining_ms :: proc(start: time.Tick, limit: time.Duration) -> i32 {
	elapsed := time.tick_since(start)
	if elapsed >= limit {
		return 0
	}
	ms := i64((limit - elapsed + time.Millisecond - 1) / time.Millisecond)
	if ms <= 0 {
		return 1
	}
	return i32(min(ms, i64(max(i32))))
}

// test_run_until runs the loop until done returns true or the time limit ends.
@(private)
test_run_until :: proc(t: ^Test_Client($S), done: proc(t: ^Test_Client(S)) -> bool) -> (ok: bool, err: Test_Error) {
	start := time.tick_now()
	l := &t.worker.server.lp
	for {
		if done(t) {
			return true, .None
		}
		if t.parse_error != .None {
			return false, t.parse_error
		}
		if t.write_error != .None {
			return false, t.write_error
		}
		if t.peer_ended || t.sock_closed {
			return false, .Closed
		}
		wait := test_remaining_ms(start, t.timeout)
		if wait == 0 {
			return false, .Timeout
		}
		if lerr := loop.loop_run_once(l, wait); lerr != .None {
			return false, test_error_from_loop(lerr)
		}
	}
}

// test_done_complete is the wait condition of test_send.
@(private)
test_done_complete :: proc(t: ^Test_Client($S)) -> bool {
	return test_update_answer(t)
}
