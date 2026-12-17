package server

import "core:mem"
import "core:net"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

Echo_State :: struct {
	buf:      [1024]u8,
	len:      int,
	overflow: bool,
}

fixed_text :: proc (srv: ^Server, req: ^Request, text: string) {
	body := transmute([]u8)text
	_ = response_send(req.resp, 200, body)
}

hello_a :: proc (srv: ^Server, req: ^Request) { fixed_text(srv, req, "A") }
hello_b :: proc (srv: ^Server, req: ^Request) { fixed_text(srv, req, "B") }
hello_root :: proc (srv: ^Server, req: ^Request) { fixed_text(srv, req, "hello") }
hello_split :: proc (srv: ^Server, req: ^Request) { fixed_text(srv, req, "split-ok") }

chunked_reply :: proc (srv: ^Server, req: ^Request) {
	h := req.resp
	if !response_status(h, 200) {
		return
	}
	body := transmute([]u8)string("chunk-ok")
	_, _ = response_write(h, body)
	_ = response_end(h)
}

echo_reset :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Echo_State)req.user_data
	st.len = 0
	st.overflow = false
}

echo_body :: proc (srv: ^Server, req: ^Request, data: []u8, last: bool) {
	st := cast(^Echo_State)req.user_data
	if len(data) > len(st.buf) - st.len {
		st.overflow = true
	} else {
		copy(st.buf[st.len:], data)
		st.len += len(data)
	}
	if !last {
		return
	}
	if st.overflow {
		_ = response_send(req.resp, 413, nil)
		return
	}
	_ = response_send(req.resp, 200, st.buf[:st.len])
}

make_test_router :: proc (router: ^Router, echo: ^Echo_State) {
	router_init(router)
	_ = router_add(router, "GET", "/", Handler{on_request = hello_root})
	_ = router_add(router, "GET", "/a", Handler{on_request = hello_a})
	_ = router_add(router, "GET", "/b", Handler{on_request = hello_b})
	_ = router_add(router, "GET", "/split", Handler{on_request = hello_split})
	_ = router_add(router, "GET", "/chunked", Handler{on_request = chunked_reply})
	echo_handler := Handler{
		user_data = echo,
		on_request = echo_reset,
		on_body = echo_body,
	}
	_ = router_add(router, "POST", "/echo", echo_handler)
	_ = router_add(router, "POST", "/chunked", echo_handler)
}

@(test)
test_get_head_post :: proc (t: ^testing.T) {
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
	body: [1024]u8

	testing.expect(t, client_send_str(&c, "GET / HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 5 && string(body[:n]) == "hello")

	testing.expect(t, client_send_str(&c, "HEAD / HTTP/1.1\r\nHost: x\r\n\r\n"))
	head_buf: [2048]u8
	info, _, hok := client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 200 && info.content_length == 5)

	testing.expect(t, client_send_str(&c, "GET /b HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 1 && string(body[:n]) == "B")

	testing.expect(t, client_send_str(&c, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 11\r\n\r\n"))
	testing.expect(t, client_send_str(&c, "hello "))
	testing.expect(t, client_send_str(&c, "world"))
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 11 && string(body[:n]) == "hello world")

	testing.expect(t, client_send_str(&c, "POST /chunked HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"))
	testing.expect(t, client_send_str(&c, "5\r\nhello\r\n"))
	testing.expect(t, client_send_str(&c, "6\r\n world\r\n0\r\n\r\n"))
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 11 && string(body[:n]) == "hello world")

	testing.expect(t, client_send_str(&c, "GET /chunked HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 8 && string(body[:n]) == "chunk-ok")
}

@(test)
test_pipelining_and_keepalive :: proc (t: ^testing.T) {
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
	body: [256]u8
	testing.expect(t, client_send_str(&c,
		"GET /a HTTP/1.1\r\nHost: x\r\n\r\n" +
		"GET /b HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 1 && string(body[:n]) == "A")
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 1 && string(body[:n]) == "B")
	testing.expect(t, client_send_str(&c, "GET /a HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 1 && string(body[:n]) == "A")
	testing.expect(t, client_send_str(&c, "GET /a HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"))
	status, n, rok = client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 1 && string(body[:n]) == "A")
	_, after_head := client_read_byte(&c)
	testing.expect(t, !after_head)
}

@(test)
test_split_head_byte_by_byte :: proc (t: ^testing.T) {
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
	request := "GET /split HTTP/1.1\r\nHost: x\r\n\r\n"
	for i in 0 ..< len(request) {
		one := [1]u8{request[i]}
		testing.expect(t, client_send(&c, one[:]))
		time.sleep(500 * time.Microsecond)
	}
	body: [64]u8
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 8 && string(body[:n]) == "split-ok")
}

@(test)
test_oversized_head :: proc (t: ^testing.T) {
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{max_head_bytes = 128}) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	req: [512]u8
	prefix := "GET / HTTP/1.1\r\nX-Big: "
	suffix := "\r\n\r\n"
	pos := 0
	copy(req[pos:], prefix)
	pos += len(prefix)
	for i in 0 ..< 200 {
		req[pos + i] = 'a'
	}
	pos += 200
	copy(req[pos:], suffix)
	pos += len(suffix)
	testing.expect(t, client_send(&c, req[:pos]))
	body: [64]u8
	status, _, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && (status == 431 || status == 400))
}

@(test)
test_oversized_body :: proc (t: ^testing.T) {
	router: Router
	echo: Echo_State
	make_test_router(&router, &echo)
	defer router_destroy(&router)
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{router = &router, max_body_bytes = 32}) {
		return
	}
	defer stop_server(&ts)
	body: [64]u8
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	testing.expect(t, client_send_str(&c, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 64\r\n\r\n"))
	status, _, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 413)
	client_close(&c)

	c2, ok2 := client_dial(t, ts.port)
	if !ok2 {
		return
	}
	defer client_close(&c2)
	testing.expect(t, client_send_str(&c2, "POST /chunked HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"))
	testing.expect(t, client_send_str(&c2, "20\r\n"))
	chunk: [32]u8
	for &b in chunk {
		b = 'a'
	}
	testing.expect(t, client_send(&c2, chunk[:]))
	testing.expect(t, client_send_str(&c2, "\r\n1\r\nb\r\n0\r\n\r\n"))
	status, _, rok = client_read_response(&c2, body[:])
	testing.expect(t, rok && status == 413)
}

@(test)
test_expect_100_continue :: proc (t: ^testing.T) {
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
	testing.expect(t, client_send_str(&c,
		"POST /echo HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n"))
	head_buf: [512]u8
	info, _, hok := client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 100)
	testing.expect(t, client_send_str(&c, "hello"))
	body: [64]u8
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 5 && string(body[:n]) == "hello")
}

Async_State :: struct {
	handle: Response_Handle,
}

async_job :: proc (l: ^loop.Loop, data: rawptr) {
	st := cast(^Async_State)data
	_ = response_send(st.handle, 200, transmute([]u8)string("async-ok"))
}

async_handler :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Async_State)req.user_data
	st.handle = req.resp
	_ = loop.loop_defer(server_loop(srv), async_job, st)
}

@(test)
test_async_response :: proc (t: ^testing.T) {
	state: Async_State
	router: Router
	router_init(&router)
	defer router_destroy(&router)
	_ = router_add(&router, "GET", "/async", Handler{user_data = &state, on_request = async_handler})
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
	testing.expect(t, client_send_str(&c, "GET /async HTTP/1.1\r\nHost: x\r\n\r\n"))
	body: [128]u8
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 8 && string(body[:n]) == "async-ok")
}

Abort_State :: struct {
	handle:  Response_Handle,
	aborted: int,
	poke:    [16384]u8,
}

abort_on_request :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Abort_State)req.user_data
	st.handle = req.resp
	_ = response_status(st.handle, 200)
	_ = response_header(st.handle, "Content-Length", "1000000")
	_, _ = response_write(st.handle, st.poke[:4096])
}

abort_on_aborted :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Abort_State)req.user_data
	// Seq_cst publish: the test thread polls this flag.
	sync.atomic_store(&st.aborted, 1)
}

abort_poke_job :: proc (l: ^loop.Loop, data: rawptr) {
	st := cast(^Abort_State)data
	_, _ = response_write(st.handle, st.poke[:])
}

@(test)
test_abort_mid_response :: proc (t: ^testing.T) {
	state: Abort_State
	router: Router
	router_init(&router)
	defer router_destroy(&router)
	handler := Handler{
		user_data = &state,
		on_request = abort_on_request,
		on_aborted = abort_on_aborted,
	}
	_ = router_add(&router, "GET", "/abort", handler)
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{router = &router}) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	testing.expect(t, client_send_str(&c, "GET /abort HTTP/1.1\r\nHost: x\r\n\r\n"))
	head_buf: [1024]u8
	info, _, hok := client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 200 && info.content_length == 1000000)
	partial: [64]u8
	_ = client_read_exact(&c, partial[:])
	client_close(&c)
	time.sleep(50 * time.Millisecond)
	_ = loop.loop_defer(server_loop(&ts.srv), abort_poke_job, &state)
	start := time.tick_now()
	for sync.atomic_load(&state.aborted) == 0 {
		if time.tick_diff(start, time.tick_now()) > 3 * time.Second {
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&state.aborted), 1)
}

@(test)
test_thousand_connections :: proc (t: ^testing.T) {
	router: Router
	echo: Echo_State
	make_test_router(&router, &echo)
	defer router_destroy(&router)
	ts: Test_Server
	opts := Server_Options{
		capacity = 1200,
		max_backpressure = 4096,
		max_pending_bytes = 4096,
		router = &router,
	}
	if !start_server(t, &ts, opts) {
		return
	}
	defer stop_server(&ts)
	COUNT :: 1000
	sockets: [COUNT]net.TCP_Socket
	opened := 0
	defer for i in 0 ..< opened {
		net.close(sockets[i])
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = ts.port}
	for i in 0 ..< COUNT {
		sock, err := net.dial_tcp(ep)
		if err != nil {
			testing.expectf(t, err == nil, "dial %d failed: %v", i, err)
			return
		}
		sockets[i] = sock
		opened += 1
		_ = net.set_option(sock, .Receive_Timeout, 5 * time.Second)
		request_text := "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
		request := transmute([]u8)string(request_text)
		sent := 0
		for sent < len(request) {
			n, serr := net.send_tcp(sock, request[sent:])
			if serr != nil || n <= 0 {
				testing.expectf(t, false, "send %d failed: %v", i, serr)
				return
			}
			sent += n
		}
	}
	for i in 0 ..< COUNT {
		buf: [128]u8
		got := 0
		for got < len(buf) {
			n, err := net.recv_tcp(sockets[i], buf[got:])
			if err != nil || n <= 0 {
				testing.expectf(t, false, "recv %d failed: %v", i, err)
				return
			}
			got += n
			ok := false
			if got >= 5 && string(buf[:5]) == "HTTP/" {
				text := string(buf[:got])
				if len(text) >= 17 && text[:12] == "HTTP/1.1 200" &&
				   len(text) >= 5 && text[got - 5:got] == "hello" {
					ok = true
				}
			}
			if ok {
				break
			}
		}
	}
	testing.expect_value(t, opened, COUNT)
}

@(test)
test_server_allocator_no_leaks :: proc (t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	router: Router
	router_init(&router, allocator)
	_ = router_add(&router, "GET", "/chunked", Handler{on_request = chunked_reply})
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{router = &router}, allocator) {
		router_destroy(&router)
		return
	}
	c, ok := client_dial(t, ts.port)
	if ok {
		_ = client_send_str(&c, "GET /chunked HTTP/1.1\r\nHost: x\r\n")
		time.sleep(10 * time.Millisecond)
		_ = client_send_str(&c, "\r\n")
		body: [64]u8
		status, n, rok := client_read_response(&c, body[:])
		testing.expect(t, rok && status == 200 && n == 8)
		client_close(&c)
	}
	stop_server(&ts)
	router_destroy(&router)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.total_allocation_count, track.total_free_count)
}
