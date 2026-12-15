package server

import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

posted :: proc (srv: ^Server, req: ^Request) { fixed_text(srv, req, "posted") }
wildcard_hit :: proc (srv: ^Server, req: ^Request) { fixed_text(srv, req, "wild") }

@(private)
router_expect_body :: proc (t: ^testing.T, c: ^Test_Client, request, expected: string) {
	body: [256]u8
	testing.expect(t, client_send_str(c, request))
	status, n, ok := client_read_response(c, body[:])
	testing.expectf(t, ok && status == 200 && string(body[:n]) == expected,
		"request %q -> ok=%v status=%d body=%q", request, ok, status, string(body[:n]))
}

@(test)
test_router_exact_wildcard_404_405 :: proc (t: ^testing.T) {
	router: Router
	router_init(&router)
	defer router_destroy(&router)
	_ = router_add(&router, "GET", "/exact", Handler{on_request = fixed_handler_exact})
	_ = router_add(&router, "POST", "/only-post", Handler{on_request = posted})
	_ = router_add(&router, "GET", "/files/*", Handler{on_request = wildcard_hit})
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
	router_expect_body(t, &c, "GET /exact HTTP/1.1\r\nHost: x\r\n\r\n", "exact")
	router_expect_body(t, &c, "GET /files/a HTTP/1.1\r\nHost: x\r\n\r\n", "wild")
	router_expect_body(t, &c, "GET /files/a/b HTTP/1.1\r\nHost: x\r\n\r\n", "wild")
	router_expect_body(t, &c, "GET /files/ HTTP/1.1\r\nHost: x\r\n\r\n", "wild")
	body: [128]u8
	testing.expect(t, client_send_str(&c, "GET /missing HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, _, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 404)

	testing.expect(t, client_send_str(&c, "POST /exact HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n"))
	head_buf: [1024]u8
	info, hlen, hok := client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 405)
	if hok {
		allow, has := head_header(head_buf[:hlen], "Allow")
		testing.expect(t, has && has_ci_token(allow, "GET") && has_ci_token(allow, "HEAD"))
	}
	_ = client_read_exact(&c, body[:info.content_length])

	testing.expect(t, client_send_str(&c, "GET /only-post HTTP/1.1\r\nHost: x\r\n\r\n"))
	info, hlen, hok = client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 405)
	if hok {
		allow, has := head_header(head_buf[:hlen], "Allow")
		testing.expect(t, has && has_ci_token(allow, "POST"))
	}
	_ = client_read_exact(&c, body[:info.content_length])
}

fixed_handler_exact :: proc (srv: ^Server, req: ^Request) { fixed_text(srv, req, "exact") }

LARGE_TOTAL :: 512 * 1024
LARGE_CHUNK :: 16 * 1024

Large_State :: struct {
	written: int,
	buf:     [LARGE_CHUNK]u8,
}

large_pump :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Large_State)req.user_data
	for st.written < LARGE_TOTAL {
		remaining := LARGE_TOTAL - st.written
		take := min(remaining, LARGE_CHUNK)
		n, err := response_write(req.resp, st.buf[:take])
		st.written += n
		if err == .Backpressure {
			return
		}
		if err != .None {
			return
		}
	}
	_ = response_end(req.resp)
}

large_on_request :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Large_State)req.user_data
	st.written = 0
	if !response_status(req.resp, 200) {
		return
	}
	if req.path != "/large-chunked" {
		if !response_header(req.resp, "Content-Length", "524288") {
			return
		}
	}
	large_pump(srv, req)
}

large_on_writable :: proc (srv: ^Server, req: ^Request) {
	large_pump(srv, req)
}

@(test)
test_large_streamed_response_backpressure :: proc (t: ^testing.T) {
	state: Large_State
	for &b in state.buf {
		b = 'x'
	}
	router: Router
	router_init(&router)
	defer router_destroy(&router)
	handler := Handler{
		user_data = &state,
		on_request = large_on_request,
		on_writable = large_on_writable,
	}
	_ = router_add(&router, "GET", "/large", handler)
	_ = router_add(&router, "GET", "/large-chunked", handler)
	ts: Test_Server
	opts := Server_Options{
		router = &router,
		max_backpressure = 8192,
		max_pending_bytes = 8192,
	}
	if !start_server(t, &ts, opts) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	body, merr := make([]u8, LARGE_TOTAL, context.allocator)
	if merr != nil {
		testing.expectf(t, merr == nil, "allocation failed")
		return
	}
	defer delete(body)
	testing.expect(t, client_send_str(&c, "GET /large HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok := client_read_response(&c, body)
	testing.expect(t, rok && status == 200 && n == LARGE_TOTAL)
	all_x := true
	for b in body[:n] {
		if b != 'x' {
			all_x = false
			break
		}
	}
	testing.expect(t, all_x)
	testing.expect(t, client_send_str(&c, "GET /large-chunked HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok = client_read_response(&c, body)
	all_x = true
	for b in body[:n] {
		if b != 'x' {
			all_x = false
			break
		}
	}
	testing.expectf(t, rok && status == 200 && n == LARGE_TOTAL && all_x, "chunked large: rok=%v status=%d n=%d all_x=%v", rok, status, n, all_x)
}

Upgrade_State :: struct {
	upgraded: int,
	closed:   int,
}

upgrade_take :: proc (srv: ^Server, sock: loop.Socket, req: ^Request, user_data: rawptr) -> bool {
	st := cast(^Upgrade_State)user_data
	if req.path != "/ws" || !req.upgrade {
		return false
	}
	// Seq_cst flag publish checked by the test thread after join/poll.
	sync.atomic_store(&st.upgraded, 1)
	reply := "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n"
	_, _ = loop.write(server_loop(srv), sock, transmute([]u8)string(reply))
	return true
}

upgrade_data :: proc (srv: ^Server, sock: loop.Socket, data: []u8, user_data: rawptr) {
	_, _ = loop.write(server_loop(srv), sock, data)
}

upgrade_closed :: proc (srv: ^Server, sock: loop.Socket, user_data: rawptr) {
	st := cast(^Upgrade_State)user_data
	sync.atomic_store(&st.closed, 1)
}

@(test)
test_upgrade_hook :: proc (t: ^testing.T) {
	state: Upgrade_State
	router: Router
	router_init(&router)
	defer router_destroy(&router)
	_ = router_add(&router, "GET", "/ws", Handler{on_request = hello_root})
	ts: Test_Server
	opts := Server_Options{
		router = &router,
		upgrade = Upgrade_Hooks{
			user_data = &state,
			on_upgrade = upgrade_take,
			on_data = upgrade_data,
			on_close = upgrade_closed,
		},
	}
	if !start_server(t, &ts, opts) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	testing.expect(t, client_send_str(&c,
		"GET /ws HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n"))
	head_buf: [1024]u8
	info, _, hok := client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 101)
	testing.expect(t, client_send_str(&c, "ping"))
	echo: [4]u8
	testing.expect(t, client_read_exact(&c, echo[:]))
	testing.expect_value(t, string(echo[:]), "ping")
	client_close(&c)
	start := time.tick_now()
	for sync.atomic_load(&state.closed) == 0 {
		if time.tick_diff(start, time.tick_now()) > 2 * time.Second {
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&state.upgraded), 1)
	testing.expect_value(t, sync.atomic_load(&state.closed), 1)
}

@(test)
test_pipelined_after_chunked_body :: proc (t: ^testing.T) {
	router: Router
	echo: Echo_State
	make_test_router(&router, &echo)
	defer router_destroy(&router)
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
	_ = client_send_str(&c,
		"POST /chunked HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n" +
		"5\r\nhello\r\n0\r\n\r\n" +
		"GET /a HTTP/1.1\r\nHost: x\r\n\r\n")
	body: [128]u8
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 5 && string(body[:n]) == "hello")
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 1 && string(body[:n]) == "A")
}
