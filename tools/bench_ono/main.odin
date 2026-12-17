package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"

Row :: struct {
	workload:     string,
	loops:        int,
	req_s:        f64,
	ns_req:       f64,
	overhead_pct: f64,
	peak_kib:     int,
}

print_table :: proc(rows: []Row) {
	fmt.println("onaz:ono vs raw onaz:net/http/server (release, keep-alive pipelined loopback)")
	fmt.printfln("%-38s %5s %11s %10s %11s %11s",
		"Workload", "Loops", "Req/s", "ns/req", "Overhead %", "VmHWM KiB")
	fmt.println("-------------------------------------- ----- ----------- ---------- ----------- -----------")
	for r in rows {
		fmt.printfln("%-38s %5d %11.0f %10.1f %10.2f%% %11d",
			r.workload, r.loops, r.req_s, r.ns_req, r.overhead_pct, r.peak_kib)
	}
	fmt.println("Overhead % = (raw Req/s - ono Req/s) / raw Req/s * 100; raw baseline rows are 0.00%.")
}

@(private)
tcp_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if n > 0 {
			sent += n
		}
		if err != nil || n <= 0 {
			return false
		}
	}
	return true
}

@(private)
find_bytes :: proc(haystack: []u8, needle: string) -> int {
	if len(needle) == 0 {
		return 0
	}
	if len(haystack) < len(needle) {
		return -1
	}
	for i in 0 ..= len(haystack) - len(needle) {
		match := true
		for j in 0 ..< len(needle) {
			if haystack[i + j] != needle[j] {
				match = false
				break
			}
		}
		if match {
			return i
		}
	}
	return -1
}

@(private)
find_header_end :: proc(buf: []u8) -> int {
	if len(buf) < 4 {
		return -1
	}
	for i in 0 ..= len(buf) - 4 {
		if buf[i] == '\r' && buf[i + 1] == '\n' && buf[i + 2] == '\r' && buf[i + 3] == '\n' {
			return i + 4
		}
	}
	return -1
}

@(private)
parse_content_length :: proc(head: []u8) -> (int, bool) {
	prefix := "Content-Length: "
	idx := find_bytes(head, prefix)
	if idx < 0 {
		return 0, false
	}
	i := idx + len(prefix)
	value := 0
	digits := 0
	for i < len(head) && head[i] >= '0' && head[i] <= '9' {
		value = value * 10 + int(head[i] - '0')
		digits += 1
		i += 1
	}
	if digits == 0 {
		return 0, false
	}
	return value, true
}

@(require_results)
probe_response :: proc(port: int, request, expected_body: string) -> bool {
	ep := net.Endpoint{address = net.IP4_Loopback, port = port}
	sock, derr := net.dial_tcp(ep)
	if derr != nil {
		return false
	}
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 3 * time.Second)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	if !tcp_send_all(sock, transmute([]u8)request) {
		return false
	}
	buf: [4096]u8
	received := 0
	head_end := -1
	for head_end < 0 {
		if received >= len(buf) {
			return false
		}
		n, rerr := net.recv_tcp(sock, buf[received:])
		if n > 0 {
			received += n
		}
		if rerr != nil || n <= 0 {
			return false
		}
		head_end = find_header_end(buf[:received])
	}
	if find_bytes(buf[:head_end], "HTTP/1.1 200") != 0 {
		return false
	}
	content_len, cok := parse_content_length(buf[:head_end])
	if !cok {
		return false
	}
	total := head_end + content_len
	if total > len(buf) {
		return false
	}
	for received < total {
		n, rerr := net.recv_tcp(sock, buf[received:total])
		if n > 0 {
			received += n
		}
		if rerr != nil || n <= 0 {
			return false
		}
	}
	body := buf[head_end:total]
	if len(body) != len(expected_body) {
		return false
	}
	for i in 0 ..< len(expected_body) {
		if body[i] != expected_body[i] {
			return false
		}
	}
	return true
}

Load_Shared :: struct {
	ep:       net.Endpoint,
	request:  string,
	marker:   string,
	depth:    int,
	duration: time.Duration,
	start:    time.Tick,
	go:       int,
}

Load_Client :: struct {
	shared:    ^Load_Shared,
	ready:     int,
	ok:        bool,
	completed: int,
}

load_client_worker :: proc(data: rawptr) {
	c := cast(^Load_Client)data
	c.ok = false
	c.completed = 0
	shared := c.shared
	sock, derr := net.dial_tcp(shared.ep)
	if derr != nil {
		// Seq_cst release: main observes c.ready == 1 and records failure.
		sync.atomic_store(&c.ready, 1)
		return
	}
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 5 * time.Second)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	req_len := len(shared.request)
	batch_len := req_len * shared.depth
	batch, berr := make([]u8, batch_len, context.allocator)
	if berr != nil {
		sync.atomic_store(&c.ready, 1)
		return
	}
	defer delete(batch, context.allocator)
	req_bytes := transmute([]u8)shared.request
	for i in 0 ..< shared.depth {
		off := i * req_len
		copy(batch[off:off + req_len], req_bytes)
	}
	recv_buf: [4096]u8
	// Seq_cst release: batch is built before c.ready == 1 is published.
	sync.atomic_store(&c.ready, 1)
	for sync.atomic_load(&shared.go) == 0 {
		time.sleep(100 * time.Microsecond)
	}
	if sync.atomic_load(&shared.go) != 1 {
		return
	}
	marker := shared.marker
	marker_len := len(marker)
	matched := 0
	completed := 0
	ok := true
	for time.tick_diff(shared.start, time.tick_now()) < shared.duration {
		if !tcp_send_all(sock, batch) {
			ok = false
			break
		}
		target := completed + shared.depth
		for completed < target {
			n, rerr := net.recv_tcp(sock, recv_buf[:])
			if n > 0 {
				for b in recv_buf[:n] {
					if b == marker[matched] {
						matched += 1
						if matched == marker_len {
							matched = 0
							completed += 1
						}
					} else {
						matched = 0
						if b == marker[0] {
							matched = 1
						}
					}
				}
			}
			if rerr != nil || n <= 0 {
				ok = false
				break
			}
		}
		if !ok {
			break
		}
	}
	c.completed = completed
	c.ok = ok
}

@(require_results)
measure_load :: proc(
	name: string,
	port: int,
	request, expected_body: string,
	loops: int,
	base_rate: f64,
	has_base: bool,
) -> (row: Row, ok: bool) {
	if !probe_response(port, request, expected_body) {
		fmt.eprintln("probe failed:", name)
		return row, false
	}
	shared := Load_Shared{
		ep = net.Endpoint{address = net.IP4_Loopback, port = port},
		request = request,
		marker = expected_body,
		depth = PIPELINE_DEPTH,
		duration = BENCH_DURATION,
	}
	clients: [CLIENT_THREADS]Load_Client
	threads: [CLIENT_THREADS]^thread.Thread
	for i in 0 ..< CLIENT_THREADS {
		clients[i].shared = &shared
	}
	reset_peak_rss()
	started := 0
	for i in 0 ..< CLIENT_THREADS {
		th := thread.create_and_start_with_data(cast(rawptr)&clients[i], load_client_worker)
		if th == nil {
			fmt.eprintln("client thread failed:", name)
			sync.atomic_store(&shared.go, -1)
			for j in 0 ..< started {
				thread.join(threads[j])
				thread.destroy(threads[j])
			}
			return row, false
		}
		threads[i] = th
		started += 1
	}
	wait_start := time.tick_now()
	all_ready := true
	for i in 0 ..< started {
		for sync.atomic_load(&clients[i].ready) == 0 {
			if time.tick_diff(wait_start, time.tick_now()) > 5 * time.Second {
				all_ready = false
				break
			}
			time.sleep(time.Millisecond)
		}
		if sync.atomic_load(&clients[i].ready) == 0 {
			all_ready = false
		}
	}
	if !all_ready {
		fmt.eprintln("client connect timeout:", name)
		sync.atomic_store(&shared.go, -1)
		for i in 0 ..< started {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
		return row, false
	}
	shared.start = time.tick_now()
	// Seq_cst release: shared.start is visible once go == 1.
	sync.atomic_store(&shared.go, 1)
	for i in 0 ..< started {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
	elapsed := time.duration_seconds(time.tick_diff(shared.start, time.tick_now()))
	peak := current_peak_rss_kb()
	total := 0
	ok = true
	for i in 0 ..< started {
		if !clients[i].ok {
			fmt.eprintln("client failed during load:", name, "thread", i, "completed", clients[i].completed)
			ok = false
		}
		total += clients[i].completed
	}
	if elapsed <= 0 || total <= 0 {
		return row, false
	}
	rate := f64(total) / elapsed
	overhead := 0.0
	if has_base && base_rate > 0 {
		overhead = (base_rate - rate) / base_rate * 100.0
	}
	row = Row{
		workload = name,
		loops = loops,
		req_s = rate,
		ns_req = 1.0e9 / rate,
		overhead_pct = overhead,
		peak_kib = peak,
	}
	return row, ok
}

main :: proc() {
	rows: [dynamic]Row
	defer delete(rows)
	ok := run_http_benchmarks(&rows)
	print_table(rows[:])
	fmt.println("")
	if !run_router_micro() {
		ok = false
	}
	if !ok {
		os.exit(1)
	}
}
