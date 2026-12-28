package main

// Standalone example for onaz:net/http/server: N loop threads serve the
// same endpoint with SO_REUSEPORT. The first route uses the high-level
// response_send call; the second uses the low-level status/header/write/end
// writer. Run from the repository root:
//   odin run lib/net/http/server/example -collection:onaz=lib

import "core:fmt"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:net/http"
import "onaz:net/loop"
import server "onaz:net/http/server"

N :: 4
BODY :: "hello from onaz:net/http/server"

Worker :: struct {
	srv: server.Server,
	options: server.Server_Options,
	ep: net.Endpoint,
	ready: int,
	err: loop.Error,
}

hello_high :: proc(srv: ^server.Server, req: ^server.Request) {
	body := transmute([]u8)string(BODY)
	if !server.response_send(req.resp, 200, body) {
		fmt.eprintln("response_send failed")
	}
}

hello_low :: proc(srv: ^server.Server, req: ^server.Request) {
	h := req.resp
	if !server.response_status(h, 200) {
		return
	}
	if !server.response_header(h, "Content-Type", "text/plain") {
		return
	}
	body := transmute([]u8)string(BODY)
	if _, err := server.response_write(h, body); err != .None {
		return
	}
	_ = server.response_end(h)
}

worker_main :: proc(data: rawptr) {
	w := cast(^Worker)data
	w.err = server.server_init(&w.srv, w.options, context.allocator)
	if w.err == .None {
		w.err = server.server_listen(&w.srv, w.ep, true)
	}
	// Seq_cst ready publish: w.err and the initialized server are visible
	// to main after it observes ready == 1.
	sync.atomic_store(&w.ready, 1)
	if w.err == .None {
		w.err = server.server_run(&w.srv)
	}
	server.server_destroy(&w.srv)
}

fetch :: proc(port: int, path: string, out: []u8) -> (status: u16, body: string, ok: bool) {
	url := fmt.tprintf("http://127.0.0.1:%d%s", port, path)
	conn: http.Conn
	defer http.close(&conn)
	if http.dial(&conn, url) != nil {
		return 0, "", false
	}
	if http.send(&conn, http.Request{method = .GET, url = url}) != nil {
		return 0, "", false
	}
	resp, herr := http.read_head(&conn)
	if herr != nil {
		return 0, "", false
	}
	defer http.free_response(resp)
	total := 0
	for {
		n, done, berr := http.read_body(&conn, out[total:])
		if berr != nil {
			return 0, "", false
		}
		total += n
		if done {
			break
		}
		if total == len(out) {
			return 0, "", false
		}
	}
	return resp.status, string(out[:total]), true
}

main :: proc() {
	probe, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if lerr != nil {
		fmt.eprintln("could not reserve a loopback port:", lerr)
		return
	}
	bound, berr := net.bound_endpoint(probe)
	net.close(probe)
	if berr != nil {
		fmt.eprintln("bound_endpoint failed:", berr)
		return
	}

	router: server.Router
	server.router_init(&router)
	defer server.router_destroy(&router)
	_ = server.router_add(&router, "GET", "/hello", server.Handler{on_request = hello_high})
	_ = server.router_add(&router, "GET", "/hello-low", server.Handler{on_request = hello_low})

	workers: [N]Worker
	threads: [N]^thread.Thread
	for i in 0 ..< N {
		workers[i].ep = net.Endpoint{address = net.IP4_Loopback, port = bound.port}
		workers[i].options = server.Server_Options{router = &router}
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&workers[i], worker_main)
	}
	for i in 0 ..< N {
		for sync.atomic_load(&workers[i].ready) == 0 {
			// Wait briefly for the worker to initialize its listener.
			time.sleep(time.Millisecond)
		}
	}
	failed := false
	for i in 0 ..< N {
		if workers[i].err != .None {
			fmt.eprintln("worker failed:", workers[i].err)
			failed = true
		}
	}

	if !failed {
		high_buf: [512]u8
		low_buf: [512]u8
		status_high, body_high, ok_high := fetch(bound.port, "/hello", high_buf[:])
		status_low, body_low, ok_low := fetch(bound.port, "/hello-low", low_buf[:])
		fmt.printfln("%d threads on 127.0.0.1:%d with SO_REUSEPORT", N, bound.port)
		fmt.printfln("high-level /hello: status=%d body=%q ok=%v", status_high, body_high, ok_high)
		fmt.printfln("low-level /hello-low: status=%d body=%q ok=%v", status_low, body_low, ok_low)
		fmt.printfln("same result: %v", ok_high && ok_low && status_high == 200 && status_low == 200 && body_high == body_low)
	}

	for i in 0 ..< N {
		if workers[i].err == .None {
			_ = server.server_stop(&workers[i].srv)
		}
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
}
