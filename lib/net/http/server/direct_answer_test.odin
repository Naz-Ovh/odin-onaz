package server

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"

@(private)
Direct_State :: struct {
	mode: int, // Atomic: 0 direct, 1 general, 2 direct with own Date, 3 general with own Date.
	body: []u8,
	ct:   string,
	date: string,
}

@(private)
direct_test_handler :: proc (srv: ^Server, req: ^Request) {
	_ = srv
	st := cast(^Direct_State)req.user_data
	if st == nil {
		return
	}
	code := 200
	prefix :: "/direct/"
	if len(req.path) > len(prefix) && req.path[:len(prefix)] == prefix {
		if n, ok := strconv.parse_int(req.path[len(prefix):]); ok {
			code = n
		}
	}
	body := st.body
	ct := st.ct
	if code == 204 || code == 304 {
		body = nil
		ct = ""
	}
	h := req.resp
	switch sync.atomic_load(&st.mode) {
	case 2:
		_ = response_header(h, "Date", st.date)
		_ = response_send(h, code, body, ct)
	case 1, 3:
		if !response_status(h, code) {
			return
		}
		len_buf: [24]u8 = ---
		len_str := fmt.bprintf(len_buf[:], "%d", len(body))
		_ = response_header(h, "Content-Length", len_str)
		if sync.atomic_load(&st.mode) == 3 {
			_ = response_header(h, "Date", st.date)
		}
		if len(ct) > 0 {
			_ = response_header(h, "Content-Type", ct)
		}
		_, _ = response_write(h, body)
		_ = response_end(h)
	case:
		_ = response_send(h, code, body, ct)
	}
}

// read_direct_response reads one head and its Content-Length body.
@(private)
read_direct_response :: proc (c: ^Test_Client, head_out, body_out: []u8) -> (head_len, body_len: int, ok: bool) {
	head_len, ok = client_read_head(c, head_out)
	if !ok {
		return 0, 0, false
	}
	info, hok := parse_test_head(head_out[:head_len])
	if !hok || info.content_length < 0 || info.content_length > len(body_out) {
		return head_len, 0, false
	}
	if info.content_length > 0 && !client_read_exact(c, body_out[:info.content_length]) {
		return head_len, 0, false
	}
	return head_len, info.content_length, true
}

// direct_roundtrip sends one request in the given mode and reads the raw
// head and body. The date value bytes are replaced with 'X', so two answers
// from different seconds still compare byte for byte.
@(private)
direct_roundtrip :: proc (t: ^testing.T, c: ^Test_Client, st: ^Direct_State, mode: int, method, path, extra: string, head_out, body_out: []u8) -> (head_len, body_len: int, ok: bool) {
	sync.atomic_store(&st.mode, mode)
	req_buf: [256]u8 = ---
	req := fmt.bprintf(req_buf[:], "%s %s HTTP/1.1\r\nHost: x\r\n%s\r\n", method, path, extra)
	if !client_send_str(c, req) {
		testing.expect(t, false, "send failed")
		return 0, 0, false
	}
	head_len, body_len, ok = read_direct_response(c, head_out, body_out)
	testing.expect(t, ok, "read response")
	if mode < 2 {
		normalize_head_date(head_out[:head_len])
	}
	return head_len, body_len, ok
}

@(private)
normalize_head_date :: proc (head: []u8) {
	for i := 0; i + 6 <= len(head); i += 1 {
		if string(head[i:i + 6]) == "Date: " {
			for j := i + 6; j < len(head) && head[j] != '\r'; j += 1 {
				head[j] = 'X'
			}
			return
		}
	}
}

@(test)
test_direct_answer_matches_general :: proc (t: ^testing.T) {
	big_body := make([]u8, 16265)
	defer delete(big_body)
	for &b in big_body {
		b = 'x'
	}
	small := Direct_State{
		body = transmute([]u8)string("hello"),
		ct   = "text/plain; charset=utf-8",
		date = "Wed, 01 Jan 2025 00:00:00 GMT",
	}
	bigfit := Direct_State{body = big_body[:16264], ct = "text/plain; charset=utf-8"}
	bigover := Direct_State{body = big_body[:16265], ct = "text/plain; charset=utf-8"}
	router: Router
	router_init(&router)
	defer router_destroy(&router)
	_ = router_add(&router, "GET", "/direct", Handler{user_data = &small, on_request = direct_test_handler})
	_ = router_add(&router, "GET", "/direct/*", Handler{user_data = &small, on_request = direct_test_handler})
	_ = router_add(&router, "HEAD", "/direct", Handler{user_data = &small, on_request = direct_test_handler})
	_ = router_add(&router, "GET", "/bigfit", Handler{user_data = &bigfit, on_request = direct_test_handler})
	_ = router_add(&router, "GET", "/bigover", Handler{user_data = &bigover, on_request = direct_test_handler})
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{router = &router}) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	head_a: [2048]u8
	head_b: [2048]u8
	body_a := make([]u8, 16384)
	defer delete(body_a)
	body_b := make([]u8, 16384)
	defer delete(body_b)
	ha, hb, na, nb: int
	oka, okb: bool

	// The cases where direct and general must agree byte for byte (the
	// auto Date line normalized aside). The HEAD case is separate below.
	cases := [5]string{"/direct", "/direct/404", "/direct/500", "/direct/204", "/direct/304"}
	for path in cases {
		ha, na, oka = direct_roundtrip(t, &c, &small, 0, "GET", path, "", head_a[:], body_a)
		hb, nb, okb = direct_roundtrip(t, &c, &small, 1, "GET", path, "", head_b[:], body_b)
		testing.expect(t, oka && okb, path)
		testing.expect_value(t, string(head_a[:ha]), string(head_b[:hb]))
		testing.expect_value(t, na, nb)
		testing.expect_value(t, string(body_a[:na]), string(body_b[:nb]))
	}
	// HEAD: same head in both modes, no body bytes, and the next answer on
	// the connection is intact (nothing stray was sent).
	sync.atomic_store(&small.mode, 0)
	testing.expect(t, client_send_str(&c, "HEAD /direct HTTP/1.1\r\nHost: x\r\n\r\n"))
	ha, oka = client_read_head(&c, head_a[:])
	testing.expect(t, oka, "HEAD direct head")
	normalize_head_date(head_a[:ha])
	sync.atomic_store(&small.mode, 1)
	testing.expect(t, client_send_str(&c, "HEAD /direct HTTP/1.1\r\nHost: x\r\n\r\n"))
	hb, okb = client_read_head(&c, head_b[:])
	testing.expect(t, okb, "HEAD general head")
	normalize_head_date(head_b[:hb])
	testing.expect_value(t, string(head_a[:ha]), string(head_b[:hb]))
	hb, nb, okb = direct_roundtrip(t, &c, &small, 0, "GET", "/direct", "", head_b[:], body_b)
	testing.expect(t, okb && nb == 5 && string(body_b[:nb]) == "hello", "answer after HEAD")
	_ = hb
	// Own Date header: direct (mode 2) against general (mode 3), exact bytes.
	ha, na, oka = direct_roundtrip(t, &c, &small, 2, "GET", "/direct", "", head_a[:], body_a)
	hb, nb, okb = direct_roundtrip(t, &c, &small, 3, "GET", "/direct", "", head_b[:], body_b)
	testing.expect(t, oka && okb, "own Date")
	testing.expect_value(t, string(head_a[:ha]), string(head_b[:hb]))
	testing.expect_value(t, string(body_a[:na]), string(body_b[:nb]))
	date_value, date_ok := head_header(head_a[:ha], "Date")
	testing.expect(t, date_ok, "own Date present")
	testing.expect_value(t, date_value, small.date)
	// Just fits: head plus 16264 body bytes is exactly the largest direct
	// answer (16383 bytes beside the cork capacity), direct against general.
	ha, na, oka = direct_roundtrip(t, &c, &bigfit, 0, "GET", "/bigfit", "", head_a[:], body_a)
	hb, nb, okb = direct_roundtrip(t, &c, &bigfit, 1, "GET", "/bigfit", "", head_b[:], body_b)
	testing.expect(t, oka && okb && na == 16264 && nb == 16264, "bigfit")
	testing.expect_value(t, string(head_a[:ha]), string(head_b[:hb]))
	testing.expect_value(t, string(body_a[:na]), string(body_b[:nb]))
	// Just over: one byte more takes the general path inside response_send.
	// The answer must keep the general head order, checked against the
	// template (with the normalized 29-byte Date).
	xs: [29]u8
	for &b in xs {
		b = 'X'
	}
	hb, nb, okb = direct_roundtrip(t, &c, &bigover, 0, "GET", "/bigover", "", head_b[:], body_b)
	testing.expect(t, okb && nb == 16265, "bigover")
	tmpl_buf: [512]u8 = ---
	tmpl := fmt.bprintf(tmpl_buf[:], "HTTP/1.1 200 OK\r\nDate: %s\r\nContent-Length: 16265\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n", string(xs[:]))
	testing.expect_value(t, string(head_b[:hb]), tmpl)
	for b in body_b[:nb] {
		testing.expect_value(t, b, u8('x'))
	}
	// Connection: close, direct and general-over, against the same template
	// order (Connection line after Content-Length).
	c2, ok2 := client_dial(t, ts.port)
	if ok2 {
		defer client_close(&c2)
		ha, na, oka = direct_roundtrip(t, &c2, &small, 0, "GET", "/direct", "Connection: close\r\n", head_a[:], body_a)
		testing.expect(t, oka && na == 5, "direct close")
		tmpl = fmt.bprintf(tmpl_buf[:], "HTTP/1.1 200 OK\r\nDate: %s\r\nContent-Length: 5\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n", string(xs[:]))
		testing.expect_value(t, string(head_a[:ha]), tmpl)
	}
	c3, ok3 := client_dial(t, ts.port)
	if ok3 {
		defer client_close(&c3)
		hb, nb, okb = direct_roundtrip(t, &c3, &bigover, 0, "GET", "/bigover", "Connection: close\r\n", head_b[:], body_b)
		testing.expect(t, okb && nb == 16265, "general close")
		tmpl = fmt.bprintf(tmpl_buf[:], "HTTP/1.1 200 OK\r\nDate: %s\r\nContent-Length: 16265\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n", string(xs[:]))
		testing.expect_value(t, string(head_b[:hb]), tmpl)
	}
}

// Every ready status line is the line that the general path would build.
@(test)
test_ready_status_lines_match_reasons :: proc(t: ^testing.T) {
	for code in 0 ..< 700 {
		reason := reason_for_status(code)
		out: [128]u8
		want_buf: [128]u8
		found := copy_ready_status_line(out[:], code)
		testing.expectf(t, found == (len(reason) > 0), "code %d: ready line %v, reason %q", code, found, reason)
		if found {
			want := fmt.bprintf(want_buf[:], "HTTP/1.1 %d %s\r\n", code, reason)
			testing.expect_value(t, strings.truncate_to_byte(string(out[:]), 0), want)
		}
	}
}
