#+build linux
package main

import "core:c/libc"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:time"
import io "onaz:net/loop"

State :: struct {
	clients: [1000]io.Socket,
	opened, accepted, completed, rounds: int,
	message: []u8,
	failed, local: bool,
}

transport :: proc(st: ^State) -> string {
	if st.local {
		return "AF_UNIX socketpair (TCP denied)"
	}
	return "TCP loopback"
}

Progress :: struct {
	offset, sent: int,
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

// Use rollup RSS to avoid the kernel's approximate per-process page counter.
@(require_results)
rss :: proc() -> (int, bool) {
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

@(require_results)
median_rss :: proc() -> (int, bool) {
	values: [5]int
	for &value in values {
		n, ok := rss()
		if !ok {
			return 0, false
		}
		value = n
	}
	slice.sort(values[:])
	return values[2], true
}

accepted :: proc(l: ^io.Loop, s: io.Socket) {
	state := cast(^State)l.user_data
	state.accepted += 1
}

opened :: proc(l: ^io.Loop, s: io.Socket) {
	state := cast(^State)l.user_data
	if len(state.message) > 0 {
		state.clients[state.opened] = s
	}
	state.opened += 1
}

failed :: proc(l: ^io.Loop, s: io.Socket) {
	state := cast(^State)l.user_data
	state.failed = true
}

send :: proc(l: ^io.Loop, s: io.Socket, data: []u8) {
	if n, err := io.write(l, s, data); err != .None || n != len(data) {
		failed(l, s)
	}
}

receive :: proc(l: ^io.Loop, s: io.Socket, data: []u8) {
	st := cast(^State)l.user_data
	p := cast(^Progress)io.socket_ext(l, s)
	at := 0
	for at < len(data) {
		take := min(len(data) - at, len(st.message) - p.offset)
		if libc.memcmp(raw_data(data[at:]), raw_data(st.message[p.offset:]),
		               uint(take)) != 0 {
			st.failed = true
			return
		}
		p.offset += take
		at += take
		if p.offset == len(st.message) {
			p.offset = 0
			st.completed += 1
			if p.sent < st.rounds {
				send(l, s, st.message)
				p.sent += 1
			}
		}
	}
}

@(require_results)
establish :: proc(l: ^io.Loop, st: ^State, count: int, server, client: ^io.Context) -> (err: io.Error) {
	l.user_data = st
	ep := net.Endpoint{address = net.IP4_Loopback}
	listener, listen_err := io.listen(l, server, ep)
	local := listen_err == .Permission_Denied && !#config(LOOP_REQUIRE_TCP, false)
	if !local {
		if listen_err != .None {
			return listen_err
		}
		ep.port = io.local_port(l, listener) or_return
	}
	st.local = local
	start := time.tick_now()
	// Keep the pending handshake count below the kernel's listen backlog.
	for issued := 0; issued < count; {
		target := min(count, issued + 256)
		for issued < target {
			if local {
				_, _ = io.socket_pair(l, client, server) or_return
			} else {
				_ = io.connect(l, client, ep) or_return
			}
			issued += 1
		}
		for st.opened < target || st.accepted < target {
			if st.failed || time.tick_diff(start, time.tick_now()) > 60 * time.Second {
				return .System
			}
			if e := io.loop_run_once(l, 1000); e != .None {
				return e
			}
		}
	}
	return .None
}

@(require_results)
idle :: proc() -> io.Error {
	count :: 10000
	st: State
	server := io.Context{on_open = accepted, on_close = failed}
	client := io.Context{on_open = opened, on_close = failed}
	l: io.Loop
	before, ok := median_rss()
	if !ok {
		return .System
	}
	if err := io.loop_init(&l, 2 * count + 1, 0); err != .None {
		return err
	}
	defer io.loop_destroy(&l)
	if err := establish(&l, &st, count, &server, &client); err != .None {
		return err
	}
	after, measured := median_rss()
	if !measured || st.failed || after < before {
		return .System
	}
	header, stride, total := io.storage_bytes(&l)
	fmt.printf("%s, 10000 idle connections, RSS %d -> %d B, %.2f B/pair, %.2f B/endpoint\n",
		transport(&st), before, after, f64(after - before) / count, f64(after - before) / (2 * count))
	fmt.printf("slot %d B, stride %d B, loop total %d B, %.2f B/endpoint including loop\n",
		header, stride, total, f64(total) / (2 * count))
	return .None
}

@(private = "file", require_results)
storage_check :: proc() -> bool {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	l: io.Loop
	if e := io.loop_init(&l, 2, 0, allocator); e != .None {
		fmt.println("storage check loop_init failed", e)
		return false
	}
	_, stride, base := io.storage_bytes(&l)
	if base != u64(size_of(io.Loop) + 2 * stride) {
		fmt.println("storage check reserved buffers before first use")
		io.loop_destroy(&l)
		return false
	}
	ctx := io.Context{max_backpressure = 1024}
	a, b, se := io.socket_pair(&l, &ctx, &ctx)
	if se != .None {
		fmt.println("storage check socket_pair failed", se)
		io.loop_destroy(&l)
		return false
	}
	for _ in 0 ..< 10 {
		if e := io.loop_run_once(&l, 10); e != .None {
			fmt.println("storage check pair setup failed", e)
			io.loop_destroy(&l)
			return false
		}
	}
	if e := io.cork(&l, a); e != .None {
		fmt.println("storage check cork failed", e)
		io.loop_destroy(&l)
		return false
	}
	msg := []u8{'h', 'e', 'l', 'l', 'o'}
	n, we := io.write(&l, a, msg)
	if we != .None || n != len(msg) || io.uncork(&l, a) != .None {
		fmt.println("storage check corked write failed", we)
		io.loop_destroy(&l)
		return false
	}
	cork_total :: 16384
	receive_total :: 512 * 1024 + 64
	_, _, after_cork := io.storage_bytes(&l)
	if after_cork != base + cork_total {
		fmt.println("storage check cork allocation size", after_cork - base)
		io.loop_destroy(&l)
		return false
	}
	for _ in 0 ..< 10 {
		if e := io.loop_run_once(&l, 10); e != .None {
			fmt.println("storage check loop_run_once failed", e)
			io.loop_destroy(&l)
			return false
		}
	}
	_, _, after_both := io.storage_bytes(&l)
	if after_both != base + cork_total + receive_total {
		fmt.println("storage check receive allocation size", after_both - base)
		io.loop_destroy(&l)
		return false
	}
	io.close(&l, a)
	io.close(&l, b)
	io.loop_destroy(&l)
	if len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 ||
	   track.current_memory_allocated != 0 {
		fmt.println("storage check leaked allocations", track.current_memory_allocated,
			len(track.allocation_map), len(track.bad_free_array))
		return false
	}
	fmt.printf("capacity 2: stride %d B, base %d B, cork +%d B, receive +%d B, all freed\n",
		stride, base, cork_total, receive_total)
	return true
}

@(require_results)
throughput :: proc(count, size, inflight, repeats: int) -> io.Error {
	l: io.Loop
	if e := io.loop_init(&l, 2 * count + 1, size_of(Progress)); e != .None {
		return e
	}
	defer io.loop_destroy(&l)
	payload: [4096]u8
	for &b, i in payload {
		b = u8(i % 251)
	}
	st := State{message = payload[:size], rounds = 20000 / count}
	queue := size * inflight
	server := io.Context{on_open = accepted, on_data = send, on_close = failed, max_backpressure = queue}
	client := io.Context{
		on_open = opened, on_data = receive, on_close = failed,
		ext_size = size_of(Progress), max_backpressure = queue,
	}
	if e := establish(&l, &st, count, &server, &client); e != .None {
		return e
	}
	rates: [5]f64
	for i in 0 ..< repeats {
		st.completed = 0
		for s in st.clients[:count] {
			p := cast(^Progress)io.socket_ext(&l, s)
			p^ = {}
		}
		start := time.tick_now()
		for s in st.clients[:count] {
			p := cast(^Progress)io.socket_ext(&l, s)
			for _ in 0 ..< min(inflight, st.rounds) {
				send(&l, s, st.message)
				p.sent += 1
			}
		}
		iterations := 0
		for st.completed < count * st.rounds {
			iterations += 1
			if st.failed ||
			   (iterations & 63 == 0 && time.tick_diff(start, time.tick_now()) > 60 * time.Second) {
				return .System
			}
			if e := io.loop_run_once(&l, 1000); e != .None {
				return e
			}
		}
		elapsed := time.duration_seconds(time.tick_diff(start, time.tick_now()))
		if st.failed || elapsed <= 0 {
			return .System
		}
		rates[i] = f64(st.completed) / elapsed
	}
	slice.sort(rates[:repeats])
	result := rates[repeats / 2]
	label := "(median of 5)"
	if repeats == 1 {
		label = "(single run)"
	}
	fmt.printf("%s, %d B, %d connections, inflight %d, %.0f messages/s %s\n",
		transport(&st), size, count, inflight, result, label)
	return .None
}

@(require_results)
number_arg :: proc(text: string) -> (int, bool) {
	n, ok := strconv.parse_int(text, 10)
	return n, ok && n >= 0
}

main :: proc() {
	if !raise_limit() {
		fmt.println("Need RLIMIT_NOFILE >= 20100")
		os.exit(1)
	}
	if len(os.args) > 1 {
		switch os.args[1] {
		case "idle":
			if err := idle(); err != .None {
				fmt.println("idle benchmark failed", err)
				os.exit(1)
			}
		case "storage":
			if !storage_check() {
				os.exit(1)
			}
		case "single":
			if len(os.args) != 5 {
				fmt.println("usage: bench_loop single <size> <connections> <inflight>")
				os.exit(1)
			}
			size, ok_size := number_arg(os.args[2])
			count, ok_count := number_arg(os.args[3])
			inflight, ok_inflight := number_arg(os.args[4])
			if !ok_size || !ok_count || !ok_inflight || size < 1 || size > 4096 ||
			   count < 1 || count > 1000 || inflight < 1 || inflight > 64 {
				fmt.println("invalid single benchmark arguments")
				os.exit(1)
			}
			if err := throughput(count, size, inflight, 1); err != .None {
				fmt.println("echo benchmark failed", size, count, inflight, err)
				os.exit(1)
			}
		case:
			fmt.println("usage: bench_loop [idle | storage | single <size> <connections> <inflight>]")
			os.exit(1)
		}
		return
	}
	if err := idle(); err != .None {
		fmt.println("idle benchmark failed", err)
		os.exit(1)
	}
	for inflight in ([2]int{1, 16}) {
		for size in ([2]int{64, 4096}) {
			for count in ([3]int{1, 100, 1000}) {
				if err := throughput(count, size, inflight, 5); err != .None {
					fmt.println("echo benchmark failed", size, count, inflight, err)
					os.exit(1)
				}
			}
		}
	}
}
