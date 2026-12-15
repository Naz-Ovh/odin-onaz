#+build linux
package main

// Benchmarks for onaz:net/ws/server on Linux loopback:
//   echo msgs/s at 64 B and 4 KiB with 1, 100 and 1000 connections
//   pub/sub fan-out msgs/s with 1000 subscribers
//   RSS per idle WebSocket connection (1000 pairs held open)
// Run: odin run tools/bench_ws_server -collection:onaz=. -o:speed

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:time"
import loop "onaz:net/loop"
import wsx "onaz:net/ws/server"

MAX_CONNS :: 1000
TOTAL_MSGS :: 20000
PUB_ROUNDS :: 1024
PUB_BURST :: 64

Bench_Client :: struct {
	st:       ^Bench_State,
	idx:      int,
	received: int,
}

Bench_State :: struct {
	l:           ^loop.Loop,
	srv:         ^wsx.Server,
	clients:     [MAX_CONNS]^wsx.Conn,
	client_st:   [MAX_CONNS]Bench_Client,
	n_open:      int,
	payload:     []u8,
	target_each: int,
	received:    int,
	done:        bool,
}

@(require_results)
raise_limit :: proc() -> bool {
	lim: linux.RLimit
	if linux.getrlimit(.NOFILE, &lim) != .NONE || lim.max < 20100 {
		return false
	}
	if lim.cur < 20100 {
		lim.cur = 20100
		return linux.setrlimit(.NOFILE, &lim) == .NONE
	}
	return true
}

@(require_results)
rss_bytes :: proc() -> (int, bool) {
	data, err := os.read_entire_file("/proc/self/smaps_rollup", context.allocator)
	if err != nil {
		return 0, false
	}
	defer delete(data)
	lines := string(data)
	for line in strings.split_lines_iterator(&lines) {
		if strings.has_prefix(line, "Rss:") {
			fields, e := strings.fields(line)
			if e != nil {
				return 0, false
			}
			defer delete(fields)
			if len(fields) != 3 || fields[2] != "kB" {
				return 0, false
			}
			kb, ok := strconv.parse_int(fields[1], 10)
			if !ok || kb < 0 || kb > max(int) / 1024 {
				return 0, false
			}
			return kb * 1024, true
		}
	}
	return 0, false
}

median_rss :: proc() -> int {
	values: [5]int
	good := 0
	for _ in 0 ..< 5 {
		if v, ok := rss_bytes(); ok {
			values[good] = v
			good += 1
		}
	}
	if good == 0 {
		return 0
	}
	for i in 0 ..< good {
		for j in i + 1 ..< good {
			if values[j] < values[i] {
				values[i], values[j] = values[j], values[i]
			}
		}
	}
	return values[good / 2]
}

srv_echo :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	_ = ud
	_ = kind
	_, _ = wsx.send_binary(c, data)
}

cli_echo_open :: proc(ud: rawptr, c: ^wsx.Conn) {
	cs := cast(^Bench_Client)ud
	st := cs.st
	if cs.idx >= 0 && cs.idx < MAX_CONNS {
		st.clients[cs.idx] = c
	}
	st.n_open += 1
	_, _ = wsx.send_binary(c, st.payload)
}

cli_echo_msg :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	cs := cast(^Bench_Client)ud
	st := cs.st
	_ = kind
	_ = data
	cs.received += 1
	st.received += 1
	if cs.received < st.target_each {
		_, _ = wsx.send_binary(c, st.payload)
	}
	if st.received >= TOTAL_MSGS {
		st.done = true
	}
}

pub_cli_msg :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	st := cast(^Bench_State)ud
	_ = c
	_ = kind
	_ = data
	st.received += 1
}

pub_srv_open :: proc(ud: rawptr, c: ^wsx.Conn) {
	st := cast(^Bench_State)ud
	_ = wsx.subscribe(c, "bench")
	st.n_open += 1
}

teardown :: proc(st: ^Bench_State, l: ^loop.Loop) {
	for i in 0 ..< st.n_open {
		wsx.terminate(st.clients[i])
	}
	for _ in 0 ..< 4 {
		_ = loop.loop_run_once(l, 1)
	}
	wsx.server_destroy(st.srv)
	loop.loop_destroy(l)
	free(l)
}

setup :: proc(st: ^Bench_State, n_conns: int, payload_size: int, echo: bool) -> bool {
	l, _ := new(loop.Loop)
	st.l = l
	if loop.loop_init(l, 4096, size_of(rawptr)) != .None {
		return false
	}
	st.payload = make([]u8, payload_size)
	for i in 0 ..< payload_size {
		st.payload[i] = u8(i % 251)
	}
	srv_handlers := wsx.Handlers{on_message = srv_echo, user_data = st}
	if !echo {
		srv_handlers = wsx.Handlers{on_open = pub_srv_open, user_data = st}
	}
	bp := 4096
	if payload_size == 0 {
		// Idle measurement: no queue reserve per socket.
		bp = -1
	} else if !echo && payload_size >= 64 {
		// Pub/sub fan-out: queue reserve must cover a burst cork.
		bp = 65536
	}
	srv, serr := wsx.listen(l, net.Endpoint{address = net.IP4_Loopback}, wsx.Server_Options{
		max_backpressure = bp,
		handlers = srv_handlers,
	})
	if serr != .None {
		return false
	}
	st.srv = srv
	port, _ := wsx.server_local_port(srv)
	cli_handlers := wsx.Handlers{on_open = cli_echo_open, on_message = cli_echo_msg, user_data = st}
	if !echo {
		cli_handlers = wsx.Handlers{on_message = pub_cli_msg, user_data = st}
	}
	cli_opts := wsx.Client_Options{max_backpressure = bp, handlers = cli_handlers}
	ep := net.Endpoint{address = net.IP4_Loopback, port = port}
	for i in 0 ..< n_conns {
		if echo {
			st.client_st[i] = Bench_Client{st = st, idx = i}
			cli_opts.handlers.user_data = &st.client_st[i]
		}
		if _, cerr := wsx.connect(l, ep, "127.0.0.1", "/bench", cli_opts); cerr != .None {
			return false
		}
	}
	return true
}

run_echo :: proc(st: ^Bench_State, n_conns: int, size: int) {
	st.target_each = TOTAL_MSGS / n_conns
	if st.target_each < 1 {
		st.target_each = 1
	}
	start := time.now()
	for _ in 0 ..< 200000 {
		if st.done {
			break
		}
		_ = loop.loop_run_once(st.l, 2)
		if time.since(start) > 30 * time.Second {
			break
		}
	}
	elapsed := time.since(start)
	secs := f64(time.duration_nanoseconds(elapsed)) / 1e9
	rate := f64(st.received) / secs
	fmt.printfln("echo conns=%d size=%dB msgs=%d elapsed_ms=%d msgs_s=%.0f", n_conns, size, st.received, int(time.duration_milliseconds(elapsed)), rate)
}

run_pubsub :: proc(st: ^Bench_State) {
	for _ in 0 ..< 20000 {
		if st.n_open >= MAX_CONNS {
			break
		}
		_ = loop.loop_run_once(st.l, 2)
	}
	fmt.printfln("pubsub subscribers=%d", st.n_open)
	msg := make([]u8, 64)
	defer delete(msg)
	for &b in msg {
		b = 'b'
	}
	// Publish in bursts of PUB_BURST, then drive the loop with a
	// zero timeout until every subscriber has received every
	// message of the burst. Each zero-timeout iteration is one
	// loop iteration; the server post hook drains each
	// subscriber's backlog as a single corked batch, so a batch
	// of PUB_BURST messages costs one cork flush per subscriber.
	start := time.now()
	iterations := 0
	published := 0
	for published < PUB_ROUNDS {
		for _ in 0 ..< PUB_BURST {
			_ = wsx.server_publish_binary(st.srv, "bench", msg)
			published += 1
		}
		target := published * MAX_CONNS
		for st.received < target {
			_ = loop.loop_run_once(st.l, 0)
			iterations += 1
			if iterations > 1000000 || time.since(start) > 60 * time.Second {
				break
			}
		}
	}
	elapsed := time.since(start)
	secs := f64(time.duration_nanoseconds(elapsed)) / 1e9
	fmt.printfln("pubsub rounds=%d burst=%d deliveries=%d elapsed_ms=%d publishes_s=%.0f deliveries_s=%.0f iterations=%d sends_per_sub_per_iteration=1", published, PUB_BURST, st.received, int(time.duration_milliseconds(elapsed)), f64(published) / secs, f64(st.received) / secs, iterations)
}

run_idle_rss :: proc() {
	before := median_rss()
	st: Bench_State
	ok := setup(&st, MAX_CONNS, 0, false)
	if !ok {
		fmt.println("idle setup failed")
		return
	}
	for _ in 0 ..< 200000 {
		if st.n_open >= MAX_CONNS {
			break
		}
		_ = loop.loop_run_once(st.l, 2)
	}
	// Let the accepted sockets settle through a few iterations.
	for _ in 0 ..< 4 {
		_ = loop.loop_run_once(st.l, 1)
	}
	during := median_rss()
	delta := during - before
	fmt.printfln("idle_rss conns=%d before=%d during=%d delta=%d per_conn_bytes=%d", st.n_open, before, during, delta, delta / max(1, st.n_open))
	teardown(&st, st.l)
	delete(st.payload)
}

main :: proc() {
	if !raise_limit() {
		fmt.println("warning: could not raise NOFILE limit to 20100")
	}
	// Idle RSS last, on a warm heap (same methodology as
	// bench_loop): the delta is the new pages 1000 idle pairs fault in.
	for size in ([2]int{64, 4096}) {
		for n_conns in ([3]int{1, 100, 1000}) {
			st: Bench_State
			if !setup(&st, n_conns, size, true) {
				fmt.printfln("echo setup failed conns=%d size=%d", n_conns, size)
				continue
			}
			run_echo(&st, n_conns, size)
			teardown(&st, st.l)
			delete(st.payload)
		}
	}
	{
		st: Bench_State
		if setup(&st, MAX_CONNS, 64, false) {
			run_pubsub(&st)
			teardown(&st, st.l)
			delete(st.payload)
		} else {
			fmt.println("pubsub setup failed")
		}
	}
	run_idle_rss()
	fmt.println("bench done")
}