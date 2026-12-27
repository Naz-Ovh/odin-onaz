package server

import "core:fmt"
import "core:testing"

PREPARED_COUNT :: 24 // More bytes than HEADER_INLINE, and few enough for the 32 headers the test parser reads.

Prepared_State :: struct {
	headers: [PREPARED_COUNT]Prepared_Header,
}

prepared_on_request :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Prepared_State)req.user_data
	for h in st.headers {
		if !response_header_prepared(req.resp, h) {
			_ = response_send(req.resp, 500, transmute([]u8)string("refused"))
			return
		}
	}
	_ = response_send(req.resp, 200, transmute([]u8)string("ok"))
}

@(test)
test_prepared_header_make_checks_once :: proc (t: ^testing.T) {
	p, ok := prepared_header_make("X-Fixed", "a b")
	testing.expect(t, ok)
	defer delete(p.line)
	testing.expect_value(t, p.line, "X-Fixed: a b\r\n")
	testing.expect_value(t, prepared_header_name(p), "X-Fixed")
	testing.expect_value(t, prepared_header_value(p), "a b")

	refused := [?][2]string{
		{"", "x"},
		{"Bad Name", "x"},
		{"X-A", "line\r\nbreak"},
		{"X-A", "nul\x00byte"},
		{"Content-Length", "5"},
		{"transfer-encoding", "chunked"},
		{"CONNECTION", "close"},
		{"Date", "now"},
	}
	for pair in refused {
		q, qok := prepared_header_make(pair[0], pair[1])
		testing.expectf(t, !qok, "%q: %q must be refused", pair[0], pair[1])
		if qok {
			delete(q.line)
		}
	}
}

@(test)
test_prepared_headers_reach_the_client :: proc (t: ^testing.T) {
	state: Prepared_State
	for &h, i in state.headers {
		buf: [32]u8
		name := fmt.bprintf(buf[:], "X-Prepared-%d", i)
		made, ok := prepared_header_make(name, "value")
		testing.expect(t, ok)
		h = made
	}
	defer for h in state.headers {
		delete(h.line)
	}
	router: Router
	router_init(&router)
	defer router_destroy(&router)
	_ = router_add(&router, "GET", "/p", Handler{user_data = &state, on_request = prepared_on_request})
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{router = &router}) {
		return
	}
	defer stop_server(&ts)
	c, dok := client_dial(t, ts.port)
	if !dok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, "GET /p HTTP/1.1\r\nHost: x\r\n\r\n"))
	head: [4096]u8
	info, hlen, hok := client_read_head_info(&c, head[:])
	testing.expect(t, hok && info.status == 200)
	if !hok {
		return
	}
	for i in 0 ..< PREPARED_COUNT {
		buf: [32]u8
		value, has := head_header(head[:hlen], fmt.bprintf(buf[:], "X-Prepared-%d", i))
		testing.expectf(t, has && value == "value", "header %d: %q %v", i, value, has)
	}
	body: [8]u8
	_ = client_read_exact(&c, body[:info.content_length])
	testing.expect_value(t, string(body[:info.content_length]), "ok")
}
