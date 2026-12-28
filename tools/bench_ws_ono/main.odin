#+build linux
package main

// Benchmarks for ono WebSocket routes on Linux loopback:
//   echo CPU per message: raw onaz:net/ws/server echo against ono.ws echo in one program,
//     depths 1 and 64, 16-byte and 1 KiB messages;
//   ws_publish: 1 sender, 1,000 receivers, 1 and 4 loops, deliveries per second and CPU per delivery;
//   quiet: 10,000 quiet connections, heap and resident bytes per connection (quiet.odin);
//   event: one connection at depth 64, plain ono.ws JSON handlers against typed
//     realtime.on handlers (event.odin);
//   topic: 10,000 receivers joined to plain and ruled topics, publish rounds in
//     turns at 1 and 4 loops (topic.odin);
//   presence: 1,000 members, 100 senders call set_me every 100 ms for 3 s (presence.odin);
//   realtime-quiet: heap and resident bytes per quiet connection by realtime
//     feature, as the difference to a plain ws connection (realtime_quiet.odin);
//   spaces: 1,000 spaces with 8 members, tick and move load at 4 loops and at
//     1 loop against quiet ticks (spaces.odin).
// Run: odin run tools/bench_ws_ono -collection:onaz=lib -o:speed -lto:thin
// Run one case: <program> event|topic|presence|realtime-quiet|spaces|quiet

import "core:fmt"
import "core:net"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import loop "onaz:net/loop"
import "onaz:ono"
import wsx "onaz:net/ws/server"

@(private)
Echo_Variant :: enum {
	Raw,
	Ono,
}

@(private)
Echo_Result :: struct {
	server_us: f64, // Server CPU per message.
	client_us: f64, // Client CPU per message.
	msgs_s:    f64,
}

@(private)
Raw_Echo_Server :: struct {
	loop:  loop.Loop,
	srv:   ^wsx.Server,
	port:  int,
	ready: int,
	err:   wsx.Error,
	done:  sync.Sema,
}

@(private)
raw_echo_message :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	_ = ud
	_ = kind
	_, _ = wsx.send_binary(c, data)
}

@(private)
loop_stop_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = data
	loop.loop_stop(l)
}

@(private)
raw_echo_server_run :: proc(data: rawptr) {
	s := cast(^Raw_Echo_Server)data
	defer sync.sema_post(&s.done)
	if loop.loop_init(&s.loop, 4096, size_of(rawptr)) != .None {
		s.err = .Invalid
		return
	}
	defer loop.loop_destroy(&s.loop)
	srv, err := wsx.listen(&s.loop, net.Endpoint{address = net.IP4_Loopback}, wsx.Server_Options{
		max_backpressure = 1 << 20,
		handlers         = wsx.Handlers{on_message = raw_echo_message},
	})
	s.srv = srv
	s.err = err
	if err != .None {
		return
	}
	port, perr := wsx.server_local_port(srv)
	if perr != .None {
		s.err = perr
		return
	}
	s.port = port
	sync.atomic_store(&s.ready, 1)
	_ = loop.loop_run(&s.loop)
	wsx.server_destroy(srv)
	s.srv = nil
}

// ---------------- echo client ----------------

@(private)
Echo_Client :: struct {
	conn:     ^wsx.Conn,
	payload:  []u8,
	depth:    int,
	target:   int,
	sent:     int,
	received: int,
}

@(private)
echo_cli_open :: proc(ud: rawptr, c: ^wsx.Conn) {
	cl := cast(^Echo_Client)ud
	cl.conn = c
	for _ in 0 ..< cl.depth {
		if cl.sent >= cl.target {
			break
		}
		_, _ = wsx.send_binary(cl.conn, cl.payload)
		cl.sent += 1
	}
}

@(private)
echo_cli_message :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	_ = c
	_ = kind
	_ = data
	cl := cast(^Echo_Client)ud
	cl.received += 1
	if cl.sent < cl.target {
		_, _ = wsx.send_binary(cl.conn, cl.payload)
		cl.sent += 1
	}
}

@(private)
drive_echo :: proc(l: ^loop.Loop, cl: ^Echo_Client, want: int) -> bool {
	start := time.tick_now()
	for cl.received < want {
		if loop.loop_run_once(l, 2) != .None {
			return false
		}
		if time.tick_since(start) > 20 * time.Second {
			return false
		}
	}
	return true
}

// ---------------- ono echo server state ----------------

@(private)
Echo_Ono_State :: struct {
	dummy: int,
}

@(private)
ono_echo_message :: proc(ws: ^ono.Ws(Echo_Ono_State), kind: ono.Ws_Kind, data: []u8) {
	_ = kind
	_ = ono.ws_send_binary(ws, data)
}

@(private)
Echo_Server_Setup :: struct {
	app:  ono.App(Echo_Ono_State),
	rs:   ono.Running_Server(Echo_Ono_State),
	port: int,
}

@(private)
echo_server_start :: proc(setup: ^Echo_Server_Setup, raw: ^Raw_Echo_Server, variant: Echo_Variant, raw_thread: ^^thread.Thread) -> bool {
	switch variant {
	case .Raw:
		raw^ = {}
		t := thread.create_and_start_with_data(rawptr(raw), raw_echo_server_run)
		if t == nil {
			return false
		}
		raw_thread^ = t
		for sync.atomic_load(&raw.ready) == 0 {
			time.sleep(time.Millisecond)
		}
		return raw.err == .None
	case .Ono:
		setup.app = ono.app_init(Echo_Ono_State, Echo_Ono_State{})
		ono.ws(&setup.app, "/echo", ono.Ws_Handlers(Echo_Ono_State){message = ono_echo_message},
			ono.Ws_Options{max_waiting = 1 << 20})
		rs, err := ono.start(&setup.app, "127.0.0.1", 0, 1)
		if err != .None {
			ono.app_destroy(&setup.app)
			return false
		}
		setup.rs = rs
		setup.port = rs.port
		return true
	}
	return false
}

@(private)
echo_server_stop :: proc(setup: ^Echo_Server_Setup, raw: ^Raw_Echo_Server, variant: Echo_Variant, raw_thread: ^^thread.Thread) {
	switch variant {
	case .Raw:
		if raw_thread^ != nil {
			_ = loop.loop_defer(&raw.loop, loop_stop_job, nil)
			sync.sema_wait(&raw.done)
			thread.destroy(raw_thread^)
			raw_thread^ = nil
		}
	case .Ono:
		ono.stop(&setup.rs)
		ono.app_destroy(&setup.app)
	}
}

@(private)
run_echo_sample :: proc(variant: Echo_Variant, size: int, depth: int, warm: int, total: int) -> Echo_Result {
	res: Echo_Result
	raw: Raw_Echo_Server
	setup: Echo_Server_Setup
	raw_thread: ^thread.Thread
	port := 0
	if !echo_server_start(&setup, &raw, variant, &raw_thread) {
		return res
	}
	switch variant {
	case .Raw:
		port = raw.port
	case .Ono:
		port = setup.port
	}
	client_loop: loop.Loop
	if loop.loop_init(&client_loop, 4096, size_of(rawptr)) != .None {
		echo_server_stop(&setup, &raw, variant, &raw_thread)
		return res
	}
	payload := make([]u8, size)
	for i in 0 ..< size {
		payload[i] = u8('a' + i % 26)
	}
	cl := Echo_Client{payload = payload, depth = depth, target = warm + total}
	_, cerr := wsx.connect(&client_loop, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/echo",
		wsx.Client_Options{
			max_backpressure = 1 << 20,
			handlers         = wsx.Handlers{on_open = echo_cli_open, on_message = echo_cli_message, user_data = &cl},
		})
	if cerr == .None && drive_echo(&client_loop, &cl, warm) {
		proc0 := process_cpu_seconds()
		main0 := thread_cpu_seconds()
		t0 := time.tick_now()
		if drive_echo(&client_loop, &cl, warm + total) {
			t1 := time.tick_now()
			proc1 := process_cpu_seconds()
			main1 := thread_cpu_seconds()
			elapsed := time.duration_seconds(time.tick_diff(t0, t1))
			server_cpu := max(proc1 - proc0 - (main1 - main0), 0)
			res.server_us = server_cpu / f64(total) * 1.0e6
			res.client_us = (main1 - main0) / f64(total) * 1.0e6
			res.msgs_s = f64(total) / elapsed if elapsed > 0 else 0
		}
	}
	delete(payload)
	loop.loop_destroy(&client_loop)
	echo_server_stop(&setup, &raw, variant, &raw_thread)
	return res
}

// ---------------- ws_publish benchmark: 1 sender, 1000 receivers ----------------

@(private)
PUBS_PER_RUN :: 1024
@(private)
RECEIVERS :: 1000
@(private)
PUB_PAYLOAD :: "0123456789abcdef"

@(private)
Pub_Ono_State :: struct {
	joins: int,
}

@(private)
pub_join_open :: proc(ws: ^ono.Ws(Pub_Ono_State)) {
	if ono.ws_join(ws, "bench") {
		sync.atomic_add(&ws.app.joins, 1)
	}
}

@(private)
Recv_Client :: struct {
	st:  ^Recv_State,
	idx: int,
}

@(private)
Recv_State :: struct {
	port:         int,
	loop:         loop.Loop,
	clients:      [RECEIVERS]Recv_Client,
	conns:        [RECEIVERS]^wsx.Conn,
	opened:       int,
	received:     int,
	target:       int,
	go_:          sync.Sema,
	done:         sync.Sema,
	quit:         sync.Sema,
	client_cpu:   f64,
	timed_out:    bool,
	setup_failed: bool,
}

@(private)
recv_open :: proc(ud: rawptr, c: ^wsx.Conn) {
	cl := cast(^Recv_Client)ud
	cl.st.conns[cl.idx] = c
	cl.st.opened += 1
}

@(private)
recv_message :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	_ = c
	_ = kind
	_ = data
	cl := cast(^Recv_Client)ud
	cl.st.received += 1
}

@(private)
recv_thread_run :: proc(data: rawptr) {
	st := cast(^Recv_State)data
	if loop.loop_init(&st.loop, 4096, size_of(rawptr)) != .None {
		st.setup_failed = true
		sync.sema_post(&st.done)
		return
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = st.port}
	for i in 0 ..< RECEIVERS {
		st.clients[i] = Recv_Client{st = st, idx = i}
		_, _ = wsx.connect(&st.loop, ep, "127.0.0.1", "/room", wsx.Client_Options{
			max_backpressure = 1 << 20,
			handlers = wsx.Handlers{
				on_open = recv_open,
				on_message = recv_message,
				user_data = &st.clients[i],
			},
		})
	}
	open_start := time.tick_now()
	for st.opened < RECEIVERS && time.tick_since(open_start) < 20 * time.Second {
		if loop.loop_run_once(&st.loop, 2) != .None {
			break
		}
	}
	sync.sema_post(&st.done)
	sync.sema_wait(&st.go_)
	c0 := thread_cpu_seconds()
	recv_start := time.tick_now()
	for st.received < st.target && time.tick_since(recv_start) < 30 * time.Second {
		if loop.loop_run_once(&st.loop, 1) != .None {
			break
		}
	}
	if st.received < st.target {
		st.timed_out = true
	}
	st.client_cpu = thread_cpu_seconds() - c0
	sync.sema_post(&st.done)
	sync.sema_wait(&st.quit)
	for i in 0 ..< RECEIVERS {
		if st.conns[i] != nil {
			wsx.terminate(st.conns[i])
		}
	}
	for _ in 0 ..< 4 {
		_ = loop.loop_run_once(&st.loop, 1)
	}
	loop.loop_destroy(&st.loop)
}

@(private)
run_publish_sample :: proc(loops: int) {
	app := ono.app_init(Pub_Ono_State, Pub_Ono_State{})
	defer ono.app_destroy(&app)
	ono.ws(&app, "/room", ono.Ws_Handlers(Pub_Ono_State){open = pub_join_open}, ono.Ws_Options{max_waiting = 1 << 20})
	rs, err := ono.start(&app, "127.0.0.1", 0, loops)
	if err != .None {
		fmt.printfln("publish loops=%d: start failed (%v)", loops, err)
		return
	}
	defer ono.stop(&rs)
	st := new(Recv_State)
	defer free(st)
	st.port = rs.port
	recv_thread := thread.create_and_start_with_data(rawptr(st), recv_thread_run)
	if recv_thread == nil {
		return
	}
	sync.sema_wait(&st.done)
	opened := st.opened
	if st.setup_failed || opened == 0 {
		if !st.setup_failed {
			sync.sema_post(&st.go_)
			sync.sema_wait(&st.done)
			sync.sema_post(&st.quit)
		}
		thread.join(recv_thread)
		thread.destroy(recv_thread)
		fmt.printfln("publish loops=%d: no receivers", loops)
		return
	}
	join_start := time.tick_now()
	for sync.atomic_load(&app.state.joins) < opened && time.tick_since(join_start) < 10 * time.Second {
		time.sleep(time.Millisecond)
	}
	st.target = PUBS_PER_RUN * opened
	proc0 := process_cpu_seconds()
	main0 := thread_cpu_seconds()
	t0 := time.tick_now()
	sync.sema_post(&st.go_)
	published := 0
	pub_start := time.tick_now()
	for published < PUBS_PER_RUN && time.tick_since(pub_start) < 10 * time.Second {
		if ono.ws_publish(&app, "bench", PUB_PAYLOAD) {
			published += 1
		} else {
			time.sleep(100 * time.Microsecond)
		}
	}
	sync.sema_wait(&st.done)
	t1 := time.tick_now()
	proc1 := process_cpu_seconds()
	main1 := thread_cpu_seconds()
	got := st.received
	timed_out := st.timed_out
	client_cpu := st.client_cpu
	sync.sema_post(&st.quit)
	thread.join(recv_thread)
	thread.destroy(recv_thread)
	elapsed := time.duration_seconds(time.tick_diff(t0, t1))
	deliveries := got
	server_cpu := max(proc1 - proc0 - (main1 - main0) - client_cpu, 0)
	fmt.printfln("publish loops=%d receivers=%d pubs=%d timed_out=%v elapsed_ms=%.1f pub_msgs_s=%.1f deliveries=%d deliveries_s=%.0f server_cpu_us_per_delivery=%.4f",
		loops, opened, published, timed_out, elapsed * 1000,
		f64(published) / elapsed if elapsed > 0 else 0, deliveries,
		f64(deliveries) / elapsed if elapsed > 0 else 0,
		server_cpu / f64(deliveries) * 1.0e6 if deliveries > 0 else 0)
}

main :: proc() {
	_ = raise_fd_limit()
	if len(os.args) > 1 {
		switch os.args[1] {
		case "quiet":
			run_quiet_sample()
		case "event":
			run_event_case()
		case "topic":
			run_topic_case()
		case "presence":
			run_presence_case()
		case "realtime-quiet":
			run_realtime_quiet_case()
		case "spaces":
			run_spaces_case()
		case:
			fmt.printfln("unknown case %s; use event, topic, presence, realtime-quiet, spaces or quiet, or no argument for echo and ws_publish", os.args[1])
			os.exit(2)
		}
		return
	}
	fmt.println("echo: CPU per message, server time = process minus client thread (median of 3)")
	for size in ([2]int{16, 1024}) {
		for depth in ([2]int{1, 64}) {
			total := 100_000
			if size > 16 {
				total = 40_000
			}
			if depth > 1 {
				total = 1_500_000
			}
			warm := 2000 if depth > 1 else 1000
			raw_trials: [3]Echo_Result
			ono_trials: [3]Echo_Result
			for trial in 0 ..< 3 {
				if trial % 2 == 0 {
					raw_trials[trial] = run_echo_sample(.Raw, size, depth, warm, total)
					ono_trials[trial] = run_echo_sample(.Ono, size, depth, warm, total)
				} else {
					ono_trials[trial] = run_echo_sample(.Ono, size, depth, warm, total)
					raw_trials[trial] = run_echo_sample(.Raw, size, depth, warm, total)
				}
			}
			raw_us := median3(raw_trials[0].server_us, raw_trials[1].server_us, raw_trials[2].server_us)
			ono_us := median3(ono_trials[0].server_us, ono_trials[1].server_us, ono_trials[2].server_us)
			raw_msgs := median3(raw_trials[0].msgs_s, raw_trials[1].msgs_s, raw_trials[2].msgs_s)
			ono_msgs := median3(ono_trials[0].msgs_s, ono_trials[1].msgs_s, ono_trials[2].msgs_s)
			delta := 0.0
			if raw_us > 0 {
				delta = (ono_us - raw_us) / raw_us * 100
			}
			fmt.printfln("echo size=%4d depth=%2d raw_server_us=%.4f ono_server_us=%.4f delta=%+.2f%% raw_msgs_s=%.0f ono_msgs_s=%.0f",
				size, depth, raw_us, ono_us, delta, raw_msgs, ono_msgs)
		}
	}
	fmt.println("ws_publish: 1 sender (cross-thread), 1000 receivers")
	for loops in ([2]int{1, 4}) {
		run_publish_sample(loops)
	}
}
