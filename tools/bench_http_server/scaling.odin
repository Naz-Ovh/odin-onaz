package main

// Multi-core SO_REUSEPORT scaling benchmark: N server loops on N threads
// share one port, driven by N client load-generator threads.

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

SCALING_CLIENTS :: 100
SCALING_MAX_LOOPS :: 8
SCALING_DEPTHS :: [2]int{1, 16}

Scaling_Shared :: struct {
	port:       int,
	port_ready: int,
	// 0 = hold, 1 = run server_run, -1 = abort without running.
	start:      int,
}

Scaling_Worker :: struct {
	srv:    server.Server,
	opts:   server.Server_Options,
	index:  int,
	shared: ^Scaling_Shared,
	port:   int,
	ready:  int,
	err:    loop.Error,
}

Scaling_Servers :: struct {
	shared:  Scaling_Shared,
	workers: [SCALING_MAX_LOOPS]Scaling_Worker,
	threads: [SCALING_MAX_LOOPS]^thread.Thread,
	count:   int,
}

Scaling_Client :: struct {
	run:   Run,
	ep:    net.Endpoint,
	conns: int,
	depth: int,
	ready: int,
	// 0 = hold, 1 = run load, -1 = abort.
	go:    int,
	ok:    bool,
}

scaling_server_worker :: proc (data: rawptr) {
	w := cast(^Scaling_Worker)data
	w.err = server.server_init(&w.srv, w.opts, context.allocator)
	if w.err == .None {
		bind_port := 0
		if w.index > 0 {
			// Seq_cst acquire pairs with index 0's port_ready store.
			for sync.atomic_load(&w.shared.port_ready) == 0 {
				time.sleep(100 * time.Microsecond)
			}
			bind_port = w.shared.port
			if bind_port <= 0 {
				w.err = .Invalid
			}
		}
		if w.err == .None {
			ep := net.Endpoint{address = net.IP4_Loopback, port = bind_port}
			w.err = server.server_listen(&w.srv, ep, true)
		}
		if w.err == .None {
			port, perr := server.server_local_port(&w.srv)
			if perr != .None {
				w.err = perr
			} else {
				w.port = port
				if w.index == 0 {
					w.shared.port = port
					// Seq_cst release: shared.port is visible once port_ready == 1.
					sync.atomic_store(&w.shared.port_ready, 1)
				} else if port != w.shared.port {
					w.err = .Invalid
				}
			}
		}
		if w.index == 0 && w.err != .None {
			// Release peers with a sentinel so they fail instead of waiting.
			w.shared.port = -1
			sync.atomic_store(&w.shared.port_ready, 1)
		}
	}
	// Seq_cst release: w.err and w.port are visible once ready == 1.
	sync.atomic_store(&w.ready, 1)
	for sync.atomic_load(&w.shared.start) == 0 {
		time.sleep(100 * time.Microsecond)
	}
	if sync.atomic_load(&w.shared.start) == 1 && w.err == .None {
		w.err = server.server_run(&w.srv)
	}
	server.server_destroy(&w.srv)
}

join_scaling_servers :: proc (state: ^Scaling_Servers) {
	for i in 0 ..< state.count {
		if state.threads[i] != nil {
			thread.join(state.threads[i])
			thread.destroy(state.threads[i])
			state.threads[i] = nil
		}
	}
}

@(require_results)
start_scaling_servers :: proc (state: ^Scaling_Servers, router: ^server.Router, loops: int) -> bool {
	state^ = Scaling_Servers{}
	state.count = loops
	for i in 0 ..< loops {
		state.workers[i].opts = server.Server_Options{
			capacity = 2500,
			reuse_port = true,
			router = router,
		}
		state.workers[i].index = i
		state.workers[i].shared = &state.shared
		th := thread.create_and_start_with_data(cast(rawptr)&state.workers[i], scaling_server_worker)
		if th == nil {
			fmt.eprintln("scaling server thread failed")
			sync.atomic_store(&state.shared.start, -1)
			join_scaling_servers(state)
			return false
		}
		state.threads[i] = th
	}
	wait_start := time.tick_now()
	for i in 0 ..< loops {
		for sync.atomic_load(&state.workers[i].ready) == 0 {
			if time.tick_diff(wait_start, time.tick_now()) > 5 * time.Second {
				fmt.eprintln("scaling server did not start")
				sync.atomic_store(&state.shared.start, -1)
				join_scaling_servers(state)
				return false
			}
			time.sleep(time.Millisecond)
		}
	}
	ok := true
	for i in 0 ..< loops {
		if state.workers[i].err != .None {
			fmt.eprintln("scaling server", i, "failed:", state.workers[i].err)
			ok = false
		}
	}
	if !ok {
		sync.atomic_store(&state.shared.start, -1)
		join_scaling_servers(state)
		return false
	}
	// Seq_cst release: every worker observed listen success before ready.
	sync.atomic_store(&state.shared.start, 1)
	return true
}

@(require_results)
stop_scaling_servers :: proc (state: ^Scaling_Servers) -> bool {
	ok := true
	for i in 0 ..< state.count {
		if err := server.server_stop(&state.workers[i].srv); err != .None {
			fmt.eprintln("scaling server", i, "stop failed:", err)
			ok = false
		}
	}
	join_scaling_servers(state)
	for i in 0 ..< state.count {
		if state.workers[i].err != .None {
			fmt.eprintln("scaling server", i, "run failed:", state.workers[i].err)
			ok = false
		}
	}
	return ok
}

scaling_client_worker :: proc (data: rawptr) {
	c := cast(^Scaling_Client)data
	c.run = Run{
		initial_requests = c.depth,
		pipeline = c.depth > 1,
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
	if err := loop.loop_init(&l, c.conns + 1, size_of(Client_State), context.allocator); err != .None {
		fmt.eprintln("scaling client loop init failed:", err)
		// Seq_cst release: c.ok is false once ready == 1.
		sync.atomic_store(&c.ready, 1)
		return
	}
	if !open_clients(&l, &c.run, &ctx, c.ep, c.conns) {
		fmt.eprintln("scaling client connect failed for", c.conns, "connections")
		loop.loop_destroy(&l)
		sync.atomic_store(&c.ready, 1)
		return
	}
	c.ok = true
	// Seq_cst release: c.ok and opened sockets are visible once ready == 1.
	sync.atomic_store(&c.ready, 1)
	for sync.atomic_load(&c.go) == 0 {
		time.sleep(100 * time.Microsecond)
	}
	if sync.atomic_load(&c.go) == 1 {
		c.run.completed = 0
		c.run.start = time.tick_now()
		l.pre = bench_pre
		if err := loop.loop_run(&l); err != .None {
			fmt.eprintln("scaling client loop failed:", err)
			c.ok = false
		}
	}
	loop.loop_destroy(&l)
}

@(require_results)
run_scaling_throughput :: proc (ep: net.Endpoint, loops, conns, depth: int) -> (rate: f64, ok: bool) {
	client_threads := loops
	if client_threads > conns {
		client_threads = conns
	}
	if client_threads < 1 {
		client_threads = 1
	}
	clients := [SCALING_MAX_LOOPS]Scaling_Client{}
	threads := [SCALING_MAX_LOOPS]^thread.Thread{}
	started := 0
	for i in 0 ..< client_threads {
		clients[i].ep = ep
		clients[i].depth = depth
		clients[i].conns = conns / client_threads
		if i < conns % client_threads {
			clients[i].conns += 1
		}
		th := thread.create_and_start_with_data(cast(rawptr)&clients[i], scaling_client_worker)
		if th == nil {
			fmt.eprintln("scaling client thread failed")
			sync.atomic_store(&clients[0].go, -1)
			// Release already-created threads with -1 before joining.
			for j in 0 ..< started {
				sync.atomic_store(&clients[j].go, -1)
			}
			for j in 0 ..< started {
				thread.join(threads[j])
				thread.destroy(threads[j])
			}
			return 0, false
		}
		threads[i] = th
		started += 1
	}
	wait_start := time.tick_now()
	all_ok := true
	for i in 0 ..< started {
		for sync.atomic_load(&clients[i].ready) == 0 {
			if time.tick_diff(wait_start, time.tick_now()) > 10 * time.Second {
				fmt.eprintln("scaling client connect timeout")
				all_ok = false
				break
			}
			time.sleep(time.Millisecond)
		}
		if sync.atomic_load(&clients[i].ready) == 0 || !clients[i].ok {
			all_ok = false
		}
	}
	if !all_ok {
		for i in 0 ..< started {
			sync.atomic_store(&clients[i].go, -1)
		}
		for i in 0 ..< started {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
		return 0, false
	}
	wall_start := time.tick_now()
	for i in 0 ..< started {
		// Seq_cst release: every client ready == 1 before load starts.
		sync.atomic_store(&clients[i].go, 1)
	}
	for i in 0 ..< started {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
	elapsed := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	total := 0
	for i in 0 ..< started {
		if !clients[i].ok {
			all_ok = false
		}
		total += clients[i].run.completed
	}
	if !all_ok || elapsed <= 0 {
		return 0, false
	}
	return f64(total) / elapsed, true
}

scaling_loop_counts :: proc () -> (counts: [4]int, count: int) {
	candidates := [4]int{1, 2, 4, min(SCALING_MAX_LOOPS, os.get_processor_core_count())}
	for c in candidates {
		if c <= 0 {
			continue
		}
		dup := false
		for i in 0 ..< count {
			if counts[i] == c {
				dup = true
				break
			}
		}
		if !dup {
			counts[count] = c
			count += 1
		}
	}
	for i in 1 ..< count {
		j := i
		for j > 0 && counts[j - 1] > counts[j] {
			counts[j - 1], counts[j] = counts[j], counts[j - 1]
			j -= 1
		}
	}
	return counts, count
}

@(require_results)
@(private)
parse_kb_field :: proc (line: string) -> (bytes: int, ok: bool) {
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

@(require_results)
@(private)
status_rss :: proc () -> (rss: int, hwm: int, ok: bool) {
	data, err := os.read_entire_file("/proc/self/status", context.allocator)
	if err != nil {
		return 0, 0, false
	}
	defer delete(data)
	lines := string(data)
	found_rss := false
	found_hwm := false
	for line in strings.split_lines_iterator(&lines) {
		if strings.has_prefix(line, "VmRSS:") {
			rss, found_rss = parse_kb_field(line)
		} else if strings.has_prefix(line, "VmHWM:") {
			hwm, found_hwm = parse_kb_field(line)
		}
	}
	return rss, hwm, found_rss && found_hwm
}

@(require_results)
run_scaling :: proc (router: ^server.Router) -> bool {
	counts, count := scaling_loop_counts()
	depths := SCALING_DEPTHS
	fmt.println("")
	fmt.println("SO_REUSEPORT scaling (keep-alive, TCP loopback):")
	fmt.println("loops client_threads conns pipeline requests/s speedup VmRSS_kB VmHWM_kB")
	base_rates: [2]f64
	ok := true
	for li in 0 ..< count {
		loops := counts[li]
		state := new(Scaling_Servers)
		defer free(state)
		if !start_scaling_servers(state, router, loops) {
			return false
		}
		ep := net.Endpoint{address = net.IP4_Loopback, port = state.shared.port}
		client_threads := loops
		if client_threads > SCALING_CLIENTS {
			client_threads = SCALING_CLIENTS
		}
		for di in 0 ..< len(depths) {
			depth := depths[di]
			rate, rok := run_scaling_throughput(ep, loops, SCALING_CLIENTS, depth)
			if !rok {
				ok = false
			}
			speedup := 0.0
			if loops == 1 {
				base_rates[di] = rate
				speedup = 1.0 if rate > 0 else 0.0
			} else if base_rates[di] > 0 {
				speedup = rate / base_rates[di]
			}
			rss, hwm, sok := status_rss()
			if !sok {
				fmt.eprintln("status RSS read failed")
				ok = false
			}
			fmt.printfln("%5d %14d %5d %8d %10.0f %6.2fx %8d %8d",
				loops, client_threads, SCALING_CLIENTS, depth, rate, speedup, rss / 1024, hwm / 1024)
			time.sleep(100 * time.Millisecond)
		}
		if !stop_scaling_servers(state) {
			ok = false
		}
		time.sleep(100 * time.Millisecond)
	}
	return ok
}
