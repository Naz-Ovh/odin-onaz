package main

// Benchmark for onaz:net/http/server using the package's own net/loop
// client sockets as the load generator. Run on Linux:
//   odin run tools/bench_http_server -collection:onaz=. -o:speed
// It reports "hello" GET throughput with keep-alive at 1, 100 and 1000
// connections, each with pipeline depth 1 and 16, plus RSS per idle
// keep-alive connection.

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:net/loop"
import server "onaz:net/http/server"

REQUEST :: "GET / HTTP/1.1\r\nHost: bench\r\n\r\n"
BODY :: "hello"
IDLE_CONNECTIONS :: 1000
DURATION :: 2 * time.Second

Bench_Server :: struct {
	srv:   server.Server,
	opts:  server.Server_Options,
	port:  int,
	ready: int,
	err:   loop.Error,
}

bench_hello :: proc (srv: ^server.Server, req: ^server.Request) {
	body := transmute([]u8)string(BODY)
	_ = server.response_send(req.resp, 200, body)
}

server_worker :: proc (data: rawptr) {
	bs := cast(^Bench_Server)data
	bs.err = server.server_init(&bs.srv, bs.opts, context.allocator)
	if bs.err == .None {
		ep := server.Endpoint{address = net.IP4_Loopback, port = 0}
		bs.err = server.server_listen(&bs.srv, ep, false)
	}
	if bs.err == .None {
		port, perr := server.server_local_port(&bs.srv)
		if perr != .None {
			bs.err = perr
		} else {
			bs.port = port
		}
	}
	// Seq_cst ready publish: bs.port and bs.err are visible to main
	// after it observes ready == 1.
	sync.atomic_store(&bs.ready, 1)
	if bs.err == .None {
		bs.err = server.server_run(&bs.srv)
	}
	server.server_destroy(&bs.srv)
}

Run :: struct {
	initial_requests: int,
	pipeline:         bool,
	send_next:        bool,
	duration:         time.Duration,
	start:            time.Tick,
	completed:        int,
	opened:           int,
	failed:           bool,
}

Client_State :: struct {
	matched:  int,
	to_send:  int,
	send_off: int,
}

pump_send :: proc (l: ^loop.Loop, s: loop.Socket, st: ^Client_State, run: ^Run) {
	req := transmute([]u8)string(REQUEST)
	for st.to_send > 0 {
		n, err := loop.write(l, s, req[st.send_off:])
		if n > 0 {
			st.send_off += n
			if st.send_off == len(req) {
				st.send_off = 0
				st.to_send -= 1
			}
		}
		if err == .Backpressure {
			return
		}
		if err != .None || n <= 0 {
			return
		}
	}
}

client_open :: proc (l: ^loop.Loop, s: loop.Socket) {
	run := cast(^Run)l.user_data
	st := cast(^Client_State)loop.socket_ext(l, s)
	if run == nil || st == nil {
		return
	}
	run.opened += 1
	st.to_send = run.initial_requests
	pump_send(l, s, st, run)
}

client_data :: proc (l: ^loop.Loop, s: loop.Socket, data: []u8) {
	run := cast(^Run)l.user_data
	st := cast(^Client_State)loop.socket_ext(l, s)
	if run == nil || st == nil {
		return
	}
	body := transmute([]u8)string(BODY)
	for b in data {
		if b == body[st.matched] {
			st.matched += 1
			if st.matched == len(body) {
				st.matched = 0
				run.completed += 1
				if run.send_next {
					st.to_send += 1
					pump_send(l, s, st, run)
				}
			}
		} else if b == body[0] {
			st.matched = 1
		} else {
			st.matched = 0
		}
	}
}

client_writable :: proc (l: ^loop.Loop, s: loop.Socket) {
	run := cast(^Run)l.user_data
	st := cast(^Client_State)loop.socket_ext(l, s)
	if run != nil && st != nil {
		pump_send(l, s, st, run)
	}
}

bench_pre :: proc (l: ^loop.Loop, data: rawptr) {
	run := cast(^Run)data
	if run == nil {
		return
	}
	if run.duration > 0 && time.tick_diff(run.start, time.tick_now()) >= run.duration {
		loop.loop_stop(l)
	}
}

open_clients :: proc (l: ^loop.Loop, run: ^Run, ctx: ^loop.Context, ep: net.Endpoint, count: int) -> bool {
	l.user_data = run
	for _ in 0 ..< count {
		if _, err := loop.connect(l, ctx, ep); err != .None {
			return false
		}
	}
	start := time.tick_now()
	for run.opened < count {
		if run.failed || time.tick_diff(start, time.tick_now()) > 10 * time.Second {
			return false
		}
		if err := loop.loop_run_once(l, 1); err != .None {
			return false
		}
	}
	return true
}

@(require_results)
run_throughput :: proc (ep: net.Endpoint, conns, depth: int) -> (rate: f64, ok: bool) {
	run := Run{
		initial_requests = depth,
		pipeline = depth > 1,
		send_next = true,
		duration = DURATION,
	}
	ctx := loop.Context{
		ext_size = size_of(Client_State),
		max_backpressure = 4096,
		on_open = client_open,
		on_data = client_data,
		on_writable = client_writable,
	}
	l: loop.Loop
	if err := loop.loop_init(&l, conns + 1, size_of(Client_State), context.allocator); err != .None {
		fmt.eprintln("client loop init failed:", err)
		return 0, false
	}
	defer loop.loop_destroy(&l)
	if !open_clients(&l, &run, &ctx, ep, conns) {
		fmt.eprintln("client connect failed for", conns, "connections")
		return 0, false
	}
	run.completed = 0
	run.start = time.tick_now()
	l.pre = bench_pre
	if err := loop.loop_run(&l); err != .None {
		fmt.eprintln("client loop failed:", err)
		return 0, false
	}
	elapsed := time.duration_seconds(time.tick_diff(run.start, time.tick_now()))
	if run.failed || elapsed <= 0 {
		return 0, false
	}
	rate = f64(run.completed) / elapsed
	fmt.printfln("TCP loopback: conns=%4d pipeline=%2d requests/s=%.0f responses=%d elapsed=%.2fs",
		conns, depth, rate, run.completed, elapsed)
	return rate, true
}

@(require_results)
@(private)
rss_bytes :: proc () -> (int, bool) {
	data, err := os.read_entire_file("/proc/self/smaps_rollup", context.allocator)
	if err != nil {
		return 0, false
	}
	defer delete(data)
	lines := string(data)
	for line in strings.split_lines_iterator(&lines) {
		if strings.has_prefix(line, "Rss:") {
			fields, ferr := strings.fields(line)
			if ferr != nil {
				return 0, false
			}
			defer delete(fields)
			if len(fields) != 3 || fields[2] != "kB" {
				return 0, false
			}
			kb, pok := strconv.parse_int(fields[1], 10)
			if !pok || kb < 0 || kb > max(int) / 1024 {
				return 0, false
			}
			return kb * 1024, true
		}
	}
	return 0, false
}

@(require_results)
@(private)
median_rss :: proc () -> (int, bool) {
	values: [5]int
	for &v in values {
		n, ok := rss_bytes()
		if !ok {
			return 0, false
		}
		v = n
	}
	// small insertion sort for five values
	for i in 1 ..< len(values) {
		j := i
		for j > 0 && values[j - 1] > values[j] {
			values[j - 1], values[j] = values[j], values[j - 1]
			j -= 1
		}
	}
	return values[2], true
}

@(require_results)
measure_idle :: proc (ep: net.Endpoint) -> (ok: bool) {
	before, bok := median_rss()
	if !bok {
		return false
	}
	run := Run{initial_requests = 1, send_next = false}
	ctx := loop.Context{
		ext_size = size_of(Client_State),
		max_backpressure = 1024,
		on_open = client_open,
		on_data = client_data,
		on_writable = client_writable,
	}
	l: loop.Loop
	if err := loop.loop_init(&l, IDLE_CONNECTIONS + 1, size_of(Client_State), context.allocator); err != .None {
		return false
	}
	defer loop.loop_destroy(&l)
	if !open_clients(&l, &run, &ctx, ep, IDLE_CONNECTIONS) {
		return false
	}
	start := time.tick_now()
	for run.completed < IDLE_CONNECTIONS {
		if time.tick_diff(start, time.tick_now()) > 10 * time.Second {
			return false
		}
		if err := loop.loop_run_once(&l, 1); err != .None {
			return false
		}
	}
	after, aok := median_rss()
	if !aok || after < before {
		return false
	}
	per_conn := f64(after - before) / f64(IDLE_CONNECTIONS)
	fmt.printfln("Idle keep-alive RSS: %d -> %d B for %d connections, %.2f B/conn (server+client endpoints in this process)",
		before, after, IDLE_CONNECTIONS, per_conn)
	// Close clients and let the server reap the FINs before load runs.
	loop.loop_destroy(&l)
	time.sleep(200 * time.Millisecond)
	return true
}

main :: proc () {
	router: server.Router
	server.router_init(&router)
	defer server.router_destroy(&router)
	if !server.router_add(&router, "GET", "/", server.Handler{on_request = bench_hello}) {
		fmt.eprintln("router setup failed")
		return
	}
	bs: Bench_Server
	bs.opts = server.Server_Options{
		capacity = 2500,
		router = &router,
	}
	th := thread.create_and_start_with_data(cast(rawptr)&bs, server_worker)
	if th == nil {
		fmt.eprintln("server thread failed")
		return
	}
	start := time.tick_now()
	for sync.atomic_load(&bs.ready) == 0 {
		if time.tick_diff(start, time.tick_now()) > 5 * time.Second {
			fmt.eprintln("server did not start")
			thread.join(th)
			thread.destroy(th)
			return
		}
		time.sleep(time.Millisecond)
	}
	if bs.err != .None {
		fmt.eprintln("server failed:", bs.err)
		thread.join(th)
		thread.destroy(th)
		return
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = bs.port}
	failed := false
	if !measure_idle(ep) {
		fmt.eprintln("idle RSS measurement failed")
		failed = true
	}
	conn_counts := [3]int{1, 100, 1000}
	depths := [2]int{1, 16}
	for depth in depths {
		for conns in conn_counts {
			if _, ok := run_throughput(ep, conns, depth); !ok {
				failed = true
			}
			time.sleep(100 * time.Millisecond)
		}
	}
	_ = server.server_stop(&bs.srv)
	thread.join(th)
	thread.destroy(th)
	if bs.err != .None {
		fmt.eprintln("server run failed:", bs.err)
		failed = true
	}
	if !run_scaling(&router) {
		failed = true
	}
	if failed {
		os.exit(1)
	}
}
