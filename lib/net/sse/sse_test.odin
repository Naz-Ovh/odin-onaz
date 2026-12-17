package sse

import "base:runtime"
import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "onaz:net/http"

Expected_Event :: struct {
	event:  string,
	data:   string,
	id:     string,
	has_id: bool,
}

expect_event :: proc(t: ^testing.T, ev: Event, want: Expected_Event) {
	testing.expect_value(t, ev.event, want.event)
	testing.expect_value(t, ev.data, want.data)
	testing.expect_value(t, ev.id, want.id)
	testing.expect_value(t, ev.has_id, want.has_id)
}

feed_text :: proc(p: ^Parser, text: string) -> Error {
	return parser_feed(p, transmute([]u8)text)
}

next_event :: proc(t: ^testing.T, p: ^Parser) -> (Event, bool) {
	ev: Event
	ok, err := parser_next(p, &ev)
	if !testing.expect(t, ok && err == .None, "expected an event") {
		return {}, false
	}
	return ev, true
}

expect_no_event :: proc(t: ^testing.T, p: ^Parser) {
	ev: Event
	ok, err := parser_next(p, &ev)
	testing.expect(t, !ok && err == .None, "expected no event")
}

@(test)
test_parser_line_endings_and_bom :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	input := "\xEF\xBB\xBFdata: crlf\r\ndata: more\r\n\r\ndata: lf\n\ndata: cr\r\r"
	testing.expect_value(t, parser_feed(&p, transmute([]u8)input), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "crlf\nmore"})
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "lf"})
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "cr"})
	}
	expect_no_event(t, &p)
}

@(test)
test_parser_bom_and_crlf_split_chunks :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	testing.expect_value(t, parser_feed(&p, []u8{0xEF}), Error.None)
	testing.expect_value(t, parser_feed(&p, []u8{0xBB}), Error.None)
	testing.expect_value(t, parser_feed(&p, []u8{0xBF}), Error.None)
	testing.expect_value(t, feed_text(&p, "data: split"), Error.None)
	expect_no_event(t, &p)
	testing.expect_value(t, feed_text(&p, "\r"), Error.None)
	expect_no_event(t, &p)
	testing.expect_value(t, feed_text(&p, "\n\r"), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "split"})
	}
	expect_no_event(t, &p)
	testing.expect_value(t, feed_text(&p, "\n"), Error.None)
	expect_no_event(t, &p)
}

@(test)
test_parser_fields_and_dispatch_rules :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	input := ":comment\n: another\nevent: update\ndata: first line\ndata:second: line\nunknown: ignored\ndata\n\n" +
		"data:  two spaces\n\ndata:\n\nevent: foo\ndata: a\n\ndata: b\n\n"
	testing.expect_value(t, parser_feed(&p, transmute([]u8)input), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "update", data = "first line\nsecond: line\n"})
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = " two spaces"})
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = ""})
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "foo", data = "a"})
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "b"})
	}
	expect_no_event(t, &p)
}

@(test)
test_parser_id_retry_and_persistence :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	testing.expect_value(t, feed_text(&p, "id: 7\nretry: 3000\ndata: a\n\n"), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "a", id = "7", has_id = true})
		testing.expect_value(t, ev.retry_ms, i64(3000))
		testing.expect_value(t, ev.has_retry, true)
	}
	testing.expect_value(t, parser_last_event_id(&p), "7")
	retry, has_retry := parser_retry_ms(&p)
	testing.expect_value(t, retry, i64(3000))
	testing.expect_value(t, has_retry, true)
	testing.expect_value(t, feed_text(&p, "data: b\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "b"})
		testing.expect_value(t, ev.has_retry, false)
	}
	testing.expect_value(t, parser_last_event_id(&p), "7")
	testing.expect_value(t, feed_text(&p, "id:\ndata: c\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "c", id = "", has_id = true})
	}
	testing.expect_value(t, parser_last_event_id(&p), "")
	testing.expect_value(t, feed_text(&p, "id: bad\x00id\ndata: d\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "d"})
	}
	testing.expect_value(t, parser_last_event_id(&p), "")
	testing.expect_value(t, feed_text(&p, "retry: 12x\nretry: -1\nretry: 999999999999999999999999\nretry: 1500\ndata: e\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "e"})
		testing.expect_value(t, ev.retry_ms, i64(1500))
		testing.expect_value(t, ev.has_retry, true)
	}
	expect_no_event(t, &p)
	testing.expect_value(t, feed_text(&p, "id: 9\n\n"), Error.None)
	expect_no_event(t, &p)
	testing.expect_value(t, parser_last_event_id(&p), "9")
	retry, has_retry = parser_retry_ms(&p)
	testing.expect_value(t, retry, i64(1500))
	testing.expect_value(t, has_retry, true)
}
@(test)
test_parser_limits :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p, Limits{max_line_bytes = 8, max_event_bytes = 100})
	defer parser_destroy(&p)
	testing.expect_value(t, feed_text(&p, "data: ab\r\n\r\n"), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "ab"})
	}
	testing.expect_value(t, feed_text(&p, "data: abc"), Error.Line_Too_Long)
	ev_after: Event
	ok_line, err_line := parser_next(&p, &ev_after)
	testing.expect(t, !ok_line && err_line == .Line_Too_Long, "line too long must fail parser_next")
	q: Parser
	parser_init(&q, Limits{max_line_bytes = 64, max_event_bytes = 5})
	defer parser_destroy(&q)
	testing.expect_value(t, feed_text(&q, "data: abcd\n\n"), Error.None)
	ev2, ok2 := next_event(t, &q)
	if ok2 {
		expect_event(t, ev2, Expected_Event{event = "message", data = "abcd"})
	}
	testing.expect_value(t, feed_text(&q, "data: abcde\n\n"), Error.Event_Too_Large)
	ev3: Event
	ok3, err3 := parser_next(&q, &ev3)
	testing.expect(t, !ok3 && err3 == .Event_Too_Large, "event too large must fail parser_next")
	r: Parser
	parser_init(&r, Limits{max_line_bytes = 64, max_event_bytes = 5})
	defer parser_destroy(&r)
	testing.expect_value(t, feed_text(&r, "data: ab\ndata: cd\n\n"), Error.Event_Too_Large)
}

@(test)
test_parser_finish_reset_and_zero_init :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	testing.expect_value(t, feed_text(&p, "data: done\n\ndata: pending\n"), Error.None)
	testing.expect_value(t, parser_finish(&p), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "done"})
	}
	ev_eof: Event
	ok_eof, err_eof := parser_next(&p, &ev_eof)
	testing.expect(t, !ok_eof && err_eof == .Eof, "finish must end with Eof")
	testing.expect_value(t, feed_text(&p, "data: x\n\n"), Error.Closed)
	parser_reset(&p)
	testing.expect_value(t, parser_last_event_id(&p), "")
	_, has_retry := parser_retry_ms(&p)
	testing.expect_value(t, has_retry, false)
	testing.expect_value(t, feed_text(&p, "id: 22\ndata: again\n\n"), Error.None)
	ev2, ok2 := next_event(t, &p)
	if ok2 {
		expect_event(t, ev2, Expected_Event{event = "message", data = "again", id = "22", has_id = true})
	}
	testing.expect_value(t, parser_last_event_id(&p), "22")
	zero: Parser
	testing.expect_value(t, feed_text(&zero, "data: zero\n\n"), Error.None)
	zev, zok := next_event(t, &zero)
	if zok {
		expect_event(t, zev, Expected_Event{event = "message", data = "zero"})
	}
	parser_destroy(&zero)
}

@(test)
test_parser_one_byte_chunk_torture :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	stream := "\xEF\xBB\xBF:comment\r\nevent: greet\r\nid: 1\r\nretry: 250\ndata: hello\r\ndata: world\r\n\r\n" +
		"data: second\n\nid: bad\x00id\ndata: third\r\r" +
		"retry: nope\ndata: \r\n\r\n"
	bytes := transmute([]u8)stream
	expected := []Expected_Event{
		{event = "greet", data = "hello\nworld", id = "1", has_id = true},
		{event = "message", data = "second"},
		{event = "message", data = "third"},
		{event = "message", data = ""},
	}
	next := 0
	for b in bytes {
		testing.expect_value(t, parser_feed(&p, []u8{b}), Error.None)
		for {
			ev: Event
			ok, err := parser_next(&p, &ev)
			if !ok {
				testing.expect_value(t, err, Error.None)
				break
			}
			if testing.expect(t, next < len(expected), "unexpected extra event") {
				expect_event(t, ev, expected[next])
				if next == 0 {
					testing.expect_value(t, ev.retry_ms, i64(250))
					testing.expect_value(t, ev.has_retry, true)
				}
			}
			next += 1
		}
	}
	testing.expect_value(t, next, len(expected))
	testing.expect_value(t, parser_finish(&p), Error.None)
	ev_end: Event
	ok_end, err_end := parser_next(&p, &ev_end)
	testing.expect(t, !ok_end && err_end == .Eof, "torture stream must end with Eof")
	testing.expect_value(t, parser_last_event_id(&p), "1")
	retry, has_retry := parser_retry_ms(&p)
	testing.expect_value(t, retry, i64(250))
	testing.expect_value(t, has_retry, true)
}

@(test)
test_event_clone_destroy :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	src := Event{event = "greet", data = "line1\nline2", id = "9", has_id = true, retry_ms = 42, has_retry = true}
	cloned, err := event_clone(src, alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, cloned.event, "greet")
	testing.expect_value(t, cloned.data, "line1\nline2")
	testing.expect_value(t, cloned.id, "9")
	testing.expect_value(t, cloned.has_id, true)
	testing.expect_value(t, cloned.retry_ms, i64(42))
	testing.expect_value(t, cloned.has_retry, true)
	event_destroy(&cloned, alloc)
	testing.expect_value(t, cloned.event, "")
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
}

@(test)
test_encoder_round_trip_and_helpers :: proc(t: ^testing.T) {
	buf := make([dynamic]u8, context.allocator)
	defer delete(buf)
	testing.expect_value(t, write_event(&buf, Event{event = "greet", data = "hello\nworld", id = "7", has_id = true, retry_ms = 1500, has_retry = true}), Error.None)
	testing.expect_value(t, write_event(&buf, Event{data = ""}), Error.None)
	testing.expect_value(t, write_event(&buf, Event{data = "\n", id = "", has_id = true, retry_ms = 9, has_retry = true}), Error.None)
	want := "event: greet\nid: 7\nretry: 1500\ndata: hello\ndata: world\n\ndata: \n\nid: \nretry: 9\ndata: \ndata: \n\n"
	testing.expect_value(t, string(buf[:]), want)
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	testing.expect_value(t, parser_feed(&p, buf[:]), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "greet", data = "hello\nworld", id = "7", has_id = true})
		testing.expect_value(t, ev.retry_ms, i64(1500))
		testing.expect_value(t, ev.has_retry, true)
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = ""})
		testing.expect_value(t, ev.has_retry, false)
	}
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "\n", id = "", has_id = true})
		testing.expect_value(t, ev.retry_ms, i64(9))
		testing.expect_value(t, ev.has_retry, true)
	}
	expect_no_event(t, &p)
	small := make([dynamic]u8, context.allocator)
	defer delete(small)
	testing.expect_value(t, write_comment(&small, "keep-alive"), Error.None)
	testing.expect_value(t, write_comment(&small, ""), Error.None)
	testing.expect_value(t, write_retry(&small, 250), Error.None)
	testing.expect_value(t, string(small[:]), ": keep-alive\n:\nretry: 250\n")
}

@(test)
test_encoder_rejects_invalid_arguments :: proc(t: ^testing.T) {
	buf := make([dynamic]u8, context.allocator)
	defer delete(buf)
	bad_events := []Event{
		{event = "bad\nevent", data = "x"},
		{event = "bad\revent", data = "x"},
		{id = "bad\nid", has_id = true, data = "x"},
		{id = "bad\rid", has_id = true, data = "x"},
		{id = "bad\x00id", has_id = true, data = "x"},
		{data = "bad\rdata"},
		{data = "x", retry_ms = -1, has_retry = true},
	}
	for bad in bad_events {
		testing.expect_value(t, write_event(&buf, bad), Error.Invalid_Argument)
		testing.expect_value(t, len(buf), 0)
	}
	testing.expect_value(t, write_event(nil, Event{data = "x"}), Error.Invalid_Argument)
	testing.expect_value(t, write_comment(nil, "x"), Error.Invalid_Argument)
	testing.expect_value(t, write_comment(&buf, "bad\ntext"), Error.Invalid_Argument)
	testing.expect_value(t, write_comment(&buf, "bad\rtext"), Error.Invalid_Argument)
	testing.expect_value(t, write_retry(nil, 1), Error.Invalid_Argument)
	testing.expect_value(t, write_retry(&buf, -1), Error.Invalid_Argument)
	testing.expect_value(t, len(buf), 0)
}

Test_Server :: struct {
	listen:    net.TCP_Socket,
	allocator: runtime.Allocator,
	response:  string,
	requests:  [dynamic]u8,
	failed:    bool,
}

ascii_eq_ignore_case :: proc(a, b: string) -> bool {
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

header_content_length :: proc(head: string) -> int {
	start := 0
	for start <= len(head) {
		rel := strings.index(head[start:], "\r\n")
		line_end := len(head)
		if rel >= 0 {
			line_end = start + rel
		}
		line := head[start:line_end]
		if len(line) >= 15 && ascii_eq_ignore_case(line[:15], "Content-Length:") {
			value := 0
			seen := false
			for i in 15 ..< len(line) {
				c := line[i]
				if c == ' ' || c == '\t' {
					if seen {
						break
					}
					continue
				}
				if c < '0' || c > '9' {
					return 0
				}
				seen = true
				value = value * 10 + int(c - '0')
				if value > 65536 {
					return 0
				}
			}
			return value
		}
		if rel < 0 {
			break
		}
		start = line_end + 2
	}
	return 0
}

server_write_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

server_read_request :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	buf: [4096]u8
	start := len(server.requests)
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n <= 0 {
			return false
		}
		if _, aerr := append(&server.requests, ..buf[:n]); aerr != nil {
			return false
		}
		text := string(server.requests[start:])
		head_end := strings.index(text, "\r\n\r\n")
		if head_end < 0 {
			if len(server.requests) - start > 65536 {
				return false
			}
			continue
		}
		need := head_end + 4 + header_content_length(text[:head_end])
		if len(server.requests) - start >= need {
			return true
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
	if !server_read_request(server, client) {
		server.failed = true
		return
	}
	if !server_write_all(client, transmute([]u8)server.response) {
		server.failed = true
	}
}

url_for_port :: proc(port: int) -> string {
	digits: [20]u8
	n := 0
	v := port
	if v == 0 {
		digits[0] = '0'
		n = 1
	}
	for v > 0 {
		digits[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	rev := digits[:n]
	port_buf: [20]u8
	for i in 0 ..< n {
		port_buf[i] = rev[n - 1 - i]
	}
	port_text := string(port_buf[:n])
	url, cerr := strings.concatenate([]string{"http://127.0.0.1:", port_text}, context.allocator)
	if cerr != nil {
		return ""
	}
	return url
}

make_url :: proc(t: ^testing.T, base_url, path: string) -> string {
	url, cerr := strings.concatenate([]string{base_url, path}, context.allocator)
	if !testing.expect(t, cerr == nil, "url concat failed") {
		testing.fail_now(t, "url concat failed")
	}
	return url
}

start_test_server :: proc(t: ^testing.T, response: string) -> (server: ^Test_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Test_Server, allocator)
	server.allocator = allocator
	server.response = response
	server.requests = make([dynamic]u8, 0, allocator)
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
	base_url = url_for_port(ep.port)
	return server, base_url, th
}

stop_test_server :: proc(t: ^testing.T, server: ^Test_Server, th: ^thread.Thread) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "test server failed")
	delete(server.requests)
	free(server, server.allocator)
}

append_http_chunk :: proc(b: ^strings.Builder, chunk: string) {
	digits := "0123456789abcdef"
	rev: [16]u8
	n := 0
	v := len(chunk)
	if v == 0 {
		rev[0] = '0'
		n = 1
	}
	for v > 0 {
		rev[n] = digits[v % 16]
		n += 1
		v /= 16
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, rev[i])
	}
	strings.write_string(b, "\r\n")
	strings.write_string(b, chunk)
	strings.write_string(b, "\r\n")
}

count_substring :: proc(haystack, needle: string) -> int {
	count := 0
	start := 0
	for {
		rel := strings.index(haystack[start:], needle)
		if rel < 0 {
			return count
		}
		count += 1
		start += rel + len(needle)
	}
}

@(test)
test_client_get_chunked_sse_and_last_event_id :: proc(t: ^testing.T) {
	body := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&body)
	strings.write_string(&body, "HTTP/1.1 200 OK\r\nContent-Type: Text/Event-Stream; charset=utf-8\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
	append_http_chunk(&body, "retry: 1500\nid: 1\ndata: hello\n\n")
	append_http_chunk(&body, "id: 2\ndata: world\n\n")
	strings.write_string(&body, "0\r\n\r\n")
	server, base_url, th := start_test_server(t, strings.to_string(body))
	events_url := make_url(t, base_url, "/events")
	defer runtime.delete(events_url, context.allocator)
	defer runtime.delete(base_url, context.allocator)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	s, cerr := connect(events_url, Client_Options{last_event_id = "99"}, alloc)
	testing.expect_value(t, cerr, Error.None)
	if cerr == .None {
		testing.expect_value(t, s.status, u16(200))
		testing.expect_value(t, stream_last_event_id(&s), "99")
		ev1: Event
		ok1, err1 := stream_next(&s, &ev1)
		if testing.expect(t, ok1 && err1 == .None, "first stream event") {
			expect_event(t, ev1, Expected_Event{event = "message", data = "hello", id = "1", has_id = true})
			testing.expect_value(t, ev1.retry_ms, i64(1500))
			testing.expect_value(t, ev1.has_retry, true)
		}
		ev2: Event
		ok2, err2 := stream_next(&s, &ev2)
		if testing.expect(t, ok2 && err2 == .None, "second stream event") {
			expect_event(t, ev2, Expected_Event{event = "message", data = "world", id = "2", has_id = true})
		}
		testing.expect_value(t, stream_last_event_id(&s), "2")
		retry, has_retry := stream_retry_ms(&s)
		testing.expect_value(t, retry, i64(1500))
		testing.expect_value(t, has_retry, true)
		ev3: Event
		ok3, err3 := stream_next(&s, &ev3)
		testing.expect(t, !ok3 && err3 == .Eof, "stream must end with Eof")
		stream_close(&s)
		stream_close(&s)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	request, cap_err := strings.clone(string(server.requests[:]), context.allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(request, context.allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(request, "Accept: text/event-stream"), "Accept injected")
	testing.expect(t, strings.contains(request, "Cache-Control: no-cache"), "Cache-Control injected")
	testing.expect(t, strings.contains(request, "Last-Event-ID: 99"), "Last-Event-ID injected")
}

@(test)
test_client_post_json_sse :: proc(t: ^testing.T) {
	response := "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: 19\r\nConnection: close\r\n\r\ndata: {\"ok\":true}\n\n"
	server, base_url, th := start_test_server(t, response)
	events_url := make_url(t, base_url, "/v1/chat")
	defer runtime.delete(events_url, context.allocator)
	defer runtime.delete(base_url, context.allocator)
	json_body := transmute([]u8)string("{\"stream\":true}")
	headers := []http.Header{
		{name = "Content-Type", value = "application/json"},
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	s, cerr := connect(events_url, Client_Options{
		method = .POST,
		body = json_body,
		http_options = http.Options{headers = headers},
	}, alloc)
	testing.expect_value(t, cerr, Error.None)
	if cerr == .None {
		ev: Event
		ok, err := stream_next(&s, &ev)
		if testing.expect(t, ok && err == .None, "post stream event") {
			expect_event(t, ev, Expected_Event{event = "message", data = "{\"ok\":true}"})
		}
		ev2: Event
		ok2, err2 := stream_next(&s, &ev2)
		testing.expect(t, !ok2 && err2 == .Eof, "post stream must end with Eof")
		stream_close(&s)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	captured, cap_err := strings.clone(string(server.requests[:]), context.allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(captured, context.allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "POST /v1/chat HTTP/1.1"), "POST request line")
	testing.expect(t, strings.contains(captured, "Content-Type: application/json"), "JSON content type")
	testing.expect(t, strings.contains(captured, "{\"stream\":true}"), "JSON body sent")
	testing.expect(t, strings.contains(captured, "Accept: text/event-stream"), "Accept injected")
	testing.expect(t, strings.contains(captured, "Cache-Control: no-cache"), "Cache-Control injected")
	testing.expect_value(t, count_substring(captured, "Last-Event-ID:"), 0)
}

@(test)
test_client_header_injection_and_no_duplicates :: proc(t: ^testing.T) {
	response := "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: 10\r\nConnection: close\r\n\r\ndata: ok\n\n"
	server, base_url, th := start_test_server(t, response)
	defer runtime.delete(base_url, context.allocator)
	url := make_url(t, base_url, "/headers")
	defer runtime.delete(url, context.allocator)
	headers := []http.Header{
		{name = "accept", value = "text/event-stream, custom"},
		{name = "Cache-Control", value = "max-age=5"},
		{name = "Last-Event-ID", value = "user-id"},
	}
	s, cerr := connect(url, Client_Options{
		http_options = http.Options{headers = headers},
		last_event_id = "option-id",
	})
	testing.expect_value(t, cerr, Error.None)
	if cerr == .None {
		ev: Event
		ok, err := stream_next(&s, &ev)
		testing.expect(t, ok && err == .None, "header test event")
		stream_close(&s)
	}
	request, cap_err := strings.clone(string(server.requests[:]), context.allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	defer runtime.delete(request, context.allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(request, "GET /headers HTTP/1.1"), "request line")
	testing.expect(t, strings.contains(request, "text/event-stream, custom"), "user Accept preserved")
	testing.expect(t, strings.contains(request, "max-age=5"), "user Cache-Control preserved")
	testing.expect(t, strings.contains(request, "user-id"), "user Last-Event-ID preserved")
	testing.expect(t, count_substring(request, "text/event-stream, custom") == 1, "one user Accept")
	testing.expect(t, count_substring(request, "max-age=5") == 1, "one user Cache-Control")
	testing.expect(t, count_substring(request, "user-id") == 1, "one user Last-Event-ID")
	testing.expect(t, !strings.contains(request, "option-id"), "must not inject duplicate Last-Event-ID")
	testing.expect(t, !strings.contains(request, "no-cache"), "must not inject duplicate Cache-Control")
}

@(test)
test_client_status_and_content_type_errors :: proc(t: ^testing.T) {
	cases := []struct {
		response: string,
		want:     Error,
		status:   u16,
	}{
		{
			response = "HTTP/1.1 404 Not Found\r\nContent-Type: text/event-stream\r\nContent-Length: 4\r\nConnection: close\r\n\r\nnope",
			want = .Bad_Status,
			status = 404,
		},
		{
			response = "HTTP/1.1 500 Internal Server Error\r\nContent-Type: text/event-stream\r\nContent-Length: 4\r\nConnection: close\r\n\r\nfail",
			want = .Bad_Status,
			status = 500,
		},
		{
			response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\nnope",
			want = .Invalid_Content_Type,
			status = 200,
		},
		{
			response = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nnope",
			want = .Invalid_Content_Type,
			status = 200,
		},
	}
	for tc in cases {
		server, base_url, th := start_test_server(t, tc.response)
		url := make_url(t, base_url, "/err")
		s, cerr := connect(url)
		testing.expect_value(t, cerr, tc.want)
		testing.expect_value(t, s.status, tc.status)
		stream_close(&s)
		runtime.delete(url, context.allocator)
		runtime.delete(base_url, context.allocator)
		stop_test_server(t, server, th)
	}
}

@(test)
test_client_accept_any_content_type_and_invalid_url :: proc(t: ^testing.T) {
	response := "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 10\r\nConnection: close\r\n\r\ndata: ok\n\n"
	server, base_url, th := start_test_server(t, response)
	defer runtime.delete(base_url, context.allocator)
	url := make_url(t, base_url, "/any")
	defer runtime.delete(url, context.allocator)
	s, cerr := connect(url, Client_Options{accept_any_content_type = true})
	testing.expect_value(t, cerr, Error.None)
	if cerr == .None {
		ev: Event
		ok, err := stream_next(&s, &ev)
		if testing.expect(t, ok && err == .None, "any content type event") {
			expect_event(t, ev, Expected_Event{event = "message", data = "ok"})
		}
		stream_close(&s)
	}
	stop_test_server(t, server, th)
	_, err := connect("")
	testing.expect_value(t, err, Error.Invalid_Argument)
	zero_stream: Stream
	ev: Event
	ok, zerr := stream_next(&zero_stream, &ev)
	testing.expect(t, !ok && (zerr == .Eof || zerr == .None), "zero stream must be safe")
	stream_close(&zero_stream)
}
