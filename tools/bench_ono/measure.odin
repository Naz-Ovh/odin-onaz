package main

import "core:fmt"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:thread"
import "core:time"

// CLIENT_BOUND_BUSY marks a sample whose client threads had little idle time.
CLIENT_BOUND_BUSY :: 0.85

// Timing is the length of one sample.
Timing :: struct {
	warmup:   time.Duration,
	duration: time.Duration,
}

// Sample is the outcome of one server process under load.
Sample :: struct {
	req_s:        f64,
	p50_us:       f64,
	p95_us:       f64,
	p99_us:       f64,
	max_us:       f64,
	// cpu_us is server CPU time per request; negative when unavailable.
	cpu_us:       f64,
	peak_kib:     int,
	wrong:        u64,
	missing:      u64,
	timeouts:     u64,
	// client_busy is the share of their possible CPU time that the client threads used.
	client_busy:  f64,
	client_bound: bool,
	// saturated means client and server together left the machine little idle CPU.
	saturated:    bool,
	ok:           bool,
}

// connections_for gives multi-loop servers enough connections to spread over their loops.
connections_for :: proc(c: Case) -> int {
	return 4 * c.loops
}

// run_sample starts `exe` as the server of the case, loads it and stops it.
run_sample :: proc(exe: string, c: Case, depth: int, timing: Timing) -> (s: Sample) {
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != .None {
		fmt.eprintln("arena failed:", err)
		return
	}
	defer virtual.arena_destroy(&arena)
	allocator := virtual.arena_allocator(&arena)

	data := new(Case_Data, allocator)
	case_data_init(data, c.kind, allocator)
	sp: Server_Process
	if !server_start(&sp, exe, c.name) {
		return
	}
	load := Load{data = data, depth = depth}
	clients := make([]Client, connections_for(c), allocator)
	connected := learn_wire(&load, sp.port, allocator)
	for &client in clients {
		if !connected {
			break
		}
		client.load = &load
		client.reader.buf = make([]u8, READ_BUFFER, allocator)
		client.reader.sock, connected = connect(sp.port)
		if connected && data.kind == .Ws_Echo {
			connected = ws_client_handshake(client.reader.sock)
		}
	}
	if connected {
		s = drive(&sp, &load, clients, timing, allocator)
	}
	for &client in clients {
		if client.reader.sock != {} {
			net.close(client.reader.sock)
		}
	}
	if !server_stop(&sp) {
		s.ok = false
	}
	return s
}

@(private)
drive :: proc(
	sp: ^Server_Process,
	load: ^Load,
	clients: []Client,
	timing: Timing,
	allocator := context.allocator,
) -> (s: Sample) {
	start := time.tick_now()
	load.measure = time.tick_add(start, timing.warmup)
	load.stop = time.tick_add(load.measure, timing.duration)
	started := true
	for &client in clients {
		client.worker = thread.create_and_start_with_data(&client, client_run)
		started &&= client.worker != nil
	}
	time.sleep(timing.warmup)
	cpu0, _, ok0 := server_stats(sp)
	at0 := time.tick_now()
	time.sleep(time.tick_diff(at0, load.stop))
	cpu1, peak, ok1 := server_stats(sp)
	window := time.duration_seconds(time.tick_since(at0))
	for &client in clients {
		if client.worker != nil {
			thread.join(client.worker)
			thread.destroy(client.worker)
		}
	}
	hist := new(Histogram, allocator)
	client_cpu, client_span: f64
	for &client in clients {
		hist_merge(hist, &client.hist)
		s.wrong += client.wrong
		s.missing += client.missing
		s.timeouts += client.timeouts
		if client.span_s > 0 {
			s.req_s += f64(client.answers) / client.span_s
			client_cpu += client.cpu_s
			client_span = max(client_span, client.span_s)
		}
	}
	s.p50_us = hist_percentile(hist, 50) / 1000
	s.p95_us = hist_percentile(hist, 95) / 1000
	s.p99_us = hist_percentile(hist, 99) / 1000
	s.max_us = f64(hist.max_ns) / 1000
	s.peak_kib = peak
	s.cpu_us = -1
	if ok0 && ok1 && cpu0 >= 0 && cpu1 >= 0 && s.req_s > 0 && window > 0 {
		s.cpu_us = f64(cpu1 - cpu0) / 1000 / (s.req_s * window)
	}
	machine := os.get_processor_core_count()
	cores := min(len(clients), machine)
	if client_span > 0 && cores > 0 {
		s.client_busy = client_cpu / (client_span * f64(cores))
		s.client_bound = s.client_busy >= CLIENT_BOUND_BUSY
		if s.cpu_us >= 0 {
			used := client_cpu / client_span + s.cpu_us * s.req_s / 1.0e6
			s.saturated = used >= CLIENT_BOUND_BUSY * f64(machine)
		}
	}
	s.ok = started && ok0 && ok1 && s.req_s > 0 && s.wrong == 0 && s.missing == 0 && s.timeouts == 0
	return s
}
