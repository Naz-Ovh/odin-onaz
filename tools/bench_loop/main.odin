#+build linux
package main

import "core:bytes"
import "core:fmt"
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
	offset, rounds: int,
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
	if len(data) > len(st.message) - p.offset ||
	   !bytes.equal(data, st.message[p.offset:p.offset + len(data)]) {
		st.failed = true
		return
	}
	p.offset += len(data)
	if p.offset == len(st.message) {
		p.offset = 0
		p.rounds += 1
		st.completed += 1
		if p.rounds < st.rounds {
			send(l, s, st.message)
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

@(require_results)
throughput :: proc(count, size: int) -> io.Error {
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
	server := io.Context{on_open = accepted, on_data = send, on_close = failed, max_backpressure = size}
	client := io.Context{
		on_open = opened, on_data = receive, on_close = failed,
		ext_size = size_of(Progress), max_backpressure = size,
	}
	if e := establish(&l, &st, count, &server, &client); e != .None {
		return e
	}
	rates: [5]f64
	for &rate in rates {
		st.completed = 0
		for s in st.clients[:count] {
			p := cast(^Progress)io.socket_ext(&l, s)
			p^ = {}
		}
		start := time.tick_now()
		for s in st.clients[:count] {
			send(&l, s, st.message)
		}
		for st.completed < count * st.rounds {
			if st.failed || time.tick_diff(start, time.tick_now()) > 60 * time.Second {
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
		rate = f64(st.completed) / elapsed
	}
	slice.sort(rates[:])
	fmt.printf("%s, %d B, %d connections, %.0f messages/s (median of 5)\n",
		transport(&st), size, count, rates[2])
	return .None
}

main :: proc() {
	if !raise_limit() {
		fmt.println("Need RLIMIT_NOFILE >= 20100")
		os.exit(1)
	}
	if err := idle(); err != .None {
		fmt.println("idle benchmark failed", err)
		os.exit(1)
	}
	for size in ([2]int{64, 4096}) {
		for count in ([3]int{1, 100, 1000}) {
			if err := throughput(count, size); err != .None {
				fmt.println("echo benchmark failed", size, count, err)
				os.exit(1)
			}
		}
	}
}
