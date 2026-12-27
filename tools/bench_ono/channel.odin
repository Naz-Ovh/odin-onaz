package main

// The channel cases: one sender thread and 1,000 or 10,000 event streams of one channel on one
// loop. Each round the sender sends some events and the client reads them from every stream. depth
// 1 is one event a round; the other depth is a burst. They do not run with --compare.

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:net/sse"
import "onaz:ono"

// Channel_Case is one size of the case.
Channel_Case :: struct {
	name:    string,
	streams: int,
}

CHANNEL_CASES :: [2]Channel_Case{{"channel-1000", 1000}, {"channel-10000", 10000}}

// CHANNEL_CAPACITY leaves room for the streams of the largest case and the control connection.
@(private = "file")
CHANNEL_CAPACITY :: 10100

@(private = "file")
CHANNEL_DATA :: "BTC-USD 64123.45 ETH-USD 3012.99" // 32 bytes.

// CHANNEL_FRAME is one event as a client reads it: an HTTP chunk.
@(private = "file")
CHANNEL_FRAME :: "28\r\ndata: " + CHANNEL_DATA + "\n\n\r\n"

@(private = "file")
Channel_Server :: struct {
	ch:   ^ono.Channel,
	work: sync.Sema,
	k:    int, // Atomic.
}

// serve_channel is the server process of the case; it returns only when setup fails.
serve_channel :: proc() -> bool {
	app := ono.app_init(Channel_Server, Channel_Server{}, ono.App_Options{capacity = CHANNEL_CAPACITY})
	ch, ok := ono.channel_make(&app)
	if !ok {
		fmt.eprintln("channel setup failed")
		return false
	}
	app.state.ch = ch
	ono.get(&app, "/feed", proc(c: ^ono.Ctx(Channel_Server)) -> ono.Res {
		if !ono.sse_begin(c) {
			return ono.err(500, "sse")
		}
		if live, lok := ono.live_open(c, ono.Live_Options{heartbeat_seconds = -1}); lok {
			ono.channel_join(c.app.ch, live)
		}
		return ono.streamed()
	})
	ono.get(&app, "/send/:k", proc(c: ^ono.Ctx(Channel_Server)) -> ono.Res {
		k, _ := strconv.parse_int(ono.param(c, "k") or_else "")
		sync.atomic_store(&c.app.k, k)
		sync.sema_post(&c.app.work)
		return ono.text(200, "ok")
	})
	sender := thread.create_and_start_with_poly_data(&app.state, proc(st: ^Channel_Server) {
		for {
			sync.sema_wait(&st.work)
			for _ in 0 ..< sync.atomic_load(&st.k) {
				ono.channel_send(st.ch, sse.Event{data = CHANNEL_DATA})
			}
		}
	})
	if sender == nil {
		fmt.eprintln("sender thread failed")
		return false
	}
	running, err := ono.start(&app, "127.0.0.1", 0, 1)
	if err != .None {
		fmt.eprintln("ono start failed: channel", err)
		return false
	}
	control_loop(running.port)
}

// channel_read fills buf from the socket.
@(private = "file")
channel_read :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
	for got := 0; got < len(buf); {
		n, err := net.recv_tcp(sock, buf[got:])
		if n <= 0 || err != nil {
			return false
		}
		got += n
	}
	return true
}

// channel_request sends a GET and reads the answer up to the text that ends it.
@(private = "file")
channel_request :: proc(sock: net.TCP_Socket, path, end: string) -> bool {
	buf: [1024]u8
	request := fmt.bprintf(buf[:], "GET %s HTTP/1.1\r\nHost: bench\r\n\r\n", path)
	if _, err := net.send_tcp(sock, transmute([]u8)request); err != nil {
		return false
	}
	for got := 0; got < len(buf); {
		n, err := net.recv_tcp(sock, buf[got:])
		if n <= 0 || err != nil {
			return false
		}
		got += n
		if got >= len(end) && string(buf[got - len(end):got]) == end {
			return true
		}
	}
	return false
}

// channel_round asks for k events and checks that every stream got exactly them.
@(private = "file")
channel_round :: proc(control: net.TCP_Socket, streams: []net.TCP_Socket, path: string, want, got: []u8) -> bool {
	if !channel_request(control, path, "ok") {
		return false
	}
	for sock in streams {
		if !channel_read(sock, got) || string(got) != string(want) {
			return false
		}
	}
	return true
}

// channel_measure runs one depth against a fresh server and prints its row.
@(private = "file")
channel_measure :: proc(exe: string, c: Channel_Case, k: int, timing: Timing) -> bool {
	sp: Server_Process
	server_start(&sp, exe, c.name) or_return
	defer _ = server_stop(&sp)
	endpoint := net.Endpoint{address = net.IP4_Loopback, port = sp.port}
	streams := make([]net.TCP_Socket, c.streams)
	defer {
		for sock in streams {
			if sock != 0 {
				net.close(sock)
			}
		}
		delete(streams)
	}
	for &sock in streams {
		s, err := net.dial_tcp(endpoint)
		if err != nil {
			return false
		}
		sock = s
		_ = net.set_option(sock, .Receive_Timeout, 5 * time.Second)
		channel_request(sock, "/feed", "\r\n\r\n") or_return
	}
	control, cerr := net.dial_tcp(endpoint)
	if cerr != nil {
		return false
	}
	defer net.close(control)
	_ = net.set_option(control, .Receive_Timeout, 5 * time.Second)
	want := make([]u8, k * len(CHANNEL_FRAME))
	got := make([]u8, len(want))
	defer delete(want)
	defer delete(got)
	for i in 0 ..< k {
		copy(want[i * len(CHANNEL_FRAME):], CHANNEL_FRAME)
	}
	path_buf: [32]u8
	path := fmt.bprintf(path_buf[:], "/send/%d", k)
	warm := time.tick_now()
	for time.tick_since(warm) < timing.warmup {
		channel_round(control, streams, path, want, got) or_return
	}
	cpu_before, _ := server_stats(&sp) or_return
	start := time.tick_now()
	rounds := 0
	for time.tick_since(start) < timing.duration {
		channel_round(control, streams, path, want, got) or_return
		rounds += 1
	}
	took := time.duration_seconds(time.tick_since(start))
	cpu_after, peak := server_stats(&sp) or_return
	events := f64(rounds) * f64(k) * f64(c.streams)
	fmt.printfln("%-28s %3d events/s %10.0f  CPU us/event %6.3f  peak KiB %d", c.name, k,
		events / took, f64(cpu_after - cpu_before) / 1000 / events, peak)
	return true
}

// run_channel measures each case and depth that the filter selects.
run_channel :: proc(exe: string, o: Options, p: Plan) -> (ok: bool, rows: int) {
	ok = true
	if o.compare != "" {
		return
	}
	for c in CHANNEL_CASES {
		for depth in DEPTHS {
			if !row_selected(o.filter, c.name, depth) {
				continue
			}
			rows += 1
			for _ in 0 ..< p.runs {
				if !channel_measure(exe, c, depth, p.timing) {
					fmt.println(c.name, depth, "FAILED")
					ok = false
				}
			}
		}
	}
	return
}
