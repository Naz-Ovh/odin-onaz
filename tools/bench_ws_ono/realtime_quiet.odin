#+build linux
package main

// Realtime-quiet case: 10,000 quiet connections per variant, measured the way
// quiet.odin measures the plain case. The heap and resident growth of one
// sample is divided by its connections. The table shows the plain ws route
// and, for a typed realtime route, a topic member, a presence member, and an
// identified user, the difference to the plain route.
// One warmup connection allocates what the loop allocates once. The baseline
// is read after it, so the growth counts only the measured connections.

import "core:fmt"
import "core:mem"
import "core:net"
import "core:sync"
import "core:time"
import "onaz:ono"
import "onaz:ono/realtime"

// RQ_Variant picks the feature held by one quiet connection set.
RQ_Variant :: enum {
	Plain,
	Typed,
	Topic,
	Presence,
	Identified,
}

// RQ_State counts finished quiet handshakes and failed feature setup.
RQ_State :: struct {
	opens: int,
	bad:   int,
}

// RQ_Ping is the dummy event value of the typed quiet routes.
RQ_Ping :: struct {
	v: i32,
}

// RQ_Me is the presence value of one quiet presence member.
RQ_Me :: struct {
	step: i64,
}

// RQ_Result is one quiet sample: tracked heap and resident bytes per connection.
RQ_Result :: struct {
	heap_per_conn: f64,
	rss_per_conn:  f64,
	open_ms:       f64,
}

// RQ_Server_Setup owns one started quiet server and its tracking allocator.
RQ_Server_Setup :: struct {
	track: mem.Tracking_Allocator,
	app:   ono.App(RQ_State),
	rs:    ono.Running_Server(RQ_State),
}

// rq_server_start makes the tracked app, registers variant, and starts one loop.
// Memory: rq_server_stop ends the tracking allocator. Failure: false, with setup already destroyed.
rq_server_start :: proc(setup: ^RQ_Server_Setup, variant: RQ_Variant) -> bool {
	mem.tracking_allocator_init(&setup.track, context.allocator)
	allocator := mem.tracking_allocator(&setup.track)
	setup.app = ono.app_init(RQ_State, RQ_State{}, ono.App_Options{capacity = QUIET_CONNS + 64}, allocator)
	rq_register(&setup.app, variant)
	rs, err := ono.start(&setup.app, "127.0.0.1", 0, 1)
	if err != .None {
		ono.app_destroy(&setup.app)
		mem.tracking_allocator_destroy(&setup.track)
		return false
	}
	setup.rs = rs
	return true
}

// rq_server_stop stops the server, destroys the app, and ends the tracking allocator.
rq_server_stop :: proc(setup: ^RQ_Server_Setup) {
	ono.stop(&setup.rs)
	ono.app_destroy(&setup.app)
	mem.tracking_allocator_destroy(&setup.track)
}

// rq_plain_open counts one finished plain handshake.
rq_plain_open :: proc(ws: ^ono.Ws(RQ_State)) {
	sync.atomic_add(&ws.app.opens, 1)
}

// rq_typed_open counts one finished typed handshake.
rq_typed_open :: proc(ws: ^ono.Ws(RQ_State)) {
	sync.atomic_add(&ws.app.opens, 1)
}

// rq_ping_handler is a dummy handler; quiet clients never send it.
rq_ping_handler :: proc(ws: ^ono.Ws(RQ_State), v: RQ_Ping) {
	_ = ws
	_ = v
}

// rq_topic_open joins the connection to the ruled quiet topic.
rq_topic_open :: proc(ws: ^ono.Ws(RQ_State)) {
	result := realtime.join(ws, "bench/quiet")
	if result == .Joined || result == .Joined_Gap {
		sync.atomic_add(&ws.app.opens, 1)
	} else {
		sync.atomic_add(&ws.app.bad, 1)
	}
}

// rq_presence_open joins the connection to the presence quiet topic.
rq_presence_open :: proc(ws: ^ono.Ws(RQ_State)) {
	result := realtime.join_as(ws, "room/quiet", RQ_Me{step = 1})
	if result == .Joined || result == .Joined_Gap {
		sync.atomic_add(&ws.app.opens, 1)
	} else {
		sync.atomic_add(&ws.app.bad, 1)
	}
}

// rq_identified_open identifies the connection with its path id.
rq_identified_open :: proc(ws: ^ono.Ws(RQ_State)) {
	id, has_id := ono.ws_param(ws, "id")
	if has_id && realtime.identify(ws, id) {
		sync.atomic_add(&ws.app.opens, 1)
	} else {
		sync.atomic_add(&ws.app.bad, 1)
	}
}

// rq_register registers the route of one quiet variant on app.
rq_register :: proc(app: ^ono.App(RQ_State), variant: RQ_Variant) {
	switch variant {
	case .Plain:
		ono.ws(app, "/quiet", ono.Ws_Handlers(RQ_State){open = rq_plain_open})
	case .Typed:
		realtime.events(app, "/quiet", realtime.Events(RQ_State){
			on = {realtime.on("ping", rq_ping_handler)},
			open = rq_typed_open,
		}, ono.Ws_Options{max_waiting = 1 << 20})
	case .Topic:
		realtime.topic(app, "bench/*", realtime.Topic{})
		realtime.events(app, "/quiet", realtime.Events(RQ_State){
			on = {realtime.on("ping", rq_ping_handler)},
			open = rq_topic_open,
		}, ono.Ws_Options{max_waiting = 1 << 20})
	case .Presence:
		realtime.topic(app, "room/*", realtime.Topic{presence = true})
		realtime.events(app, "/quiet", realtime.Events(RQ_State){
			on = {realtime.on("ping", rq_ping_handler)},
			open = rq_presence_open,
		}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	case .Identified:
		realtime.events(app, "/quiet/:id", realtime.Events(RQ_State){
			on = {realtime.on("ping", rq_ping_handler)},
			open = rq_identified_open,
		}, ono.Ws_Options{max_waiting = 1 << 20})
	}
}

// rq_variant_name is the table name of one quiet variant.
rq_variant_name :: proc(variant: RQ_Variant) -> string {
	switch variant {
	case .Plain:
		return "plain"
	case .Typed:
		return "typed"
	case .Topic:
		return "topic"
	case .Presence:
		return "presence"
	case .Identified:
		return "identified"
	}
	return "?"
}

// rq_path writes the request path of connection index into buf and returns its length.
rq_path :: proc(buf: []u8, variant: RQ_Variant, index: int) -> int {
	pos := copy(buf, transmute([]u8)string("/quiet"))
	if variant != .Identified {
		return pos
	}
	pos += copy(buf[pos:], transmute([]u8)string("/u"))
	digits: [12]u8
	nd := 0
	n := index
	if n == 0 {
		digits[0] = '0'
		nd = 1
	}
	for n > 0 {
		digits[nd] = u8('0' + n % 10)
		nd += 1
		n /= 10
	}
	for i in 0 ..< nd {
		buf[pos + i] = digits[nd - 1 - i]
	}
	return pos + nd
}

// rq_open_one opens one quiet socket at path.
rq_open_one :: proc(port: int, path: string) -> (net.TCP_Socket, bool) {
	hs := raw_handshake(port, path)
	return hs.sock, hs.ok
}

// rq_wait_opens waits until want handshakes were counted, at most timeout.
rq_wait_opens :: proc(app: ^ono.App(RQ_State), want: int, timeout: time.Duration) -> bool {
	deadline := time.tick_add(time.tick_now(), timeout)
	for sync.atomic_load(&app.state.opens) < want && time.tick_since(deadline) < 0 {
		time.sleep(time.Millisecond)
	}
	return sync.atomic_load(&app.state.opens) >= want
}

// rq_close_socks closes the measured sockets and the warmup socket.
rq_close_socks :: proc(socks: []net.TCP_Socket, opened: int, warm: net.TCP_Socket) {
	for i in 0 ..< opened {
		net.close(socks[i])
	}
	net.close(warm)
}

// rq_open_conns opens QUIET_CONNS quiet sockets into socks and returns how many opened.
rq_open_conns :: proc(port: int, variant: RQ_Variant, socks: []net.TCP_Socket) -> int {
	path_buf: [64]u8
	opened := 0
	open_start := time.tick_now()
	for opened < QUIET_CONNS && time.tick_since(open_start) < 30 * time.Second {
		path := string(path_buf[:rq_path(path_buf[:], variant, opened + 1)])
		sock, ok := rq_open_one(port, path)
		if !ok {
			time.sleep(5 * time.Millisecond)
			continue
		}
		socks[opened] = sock
		opened += 1
	}
	return opened
}

// run_rq_sample opens QUIET_CONNS quiet connections of variant and measures the growth.
run_rq_sample :: proc(variant: RQ_Variant) -> RQ_Result {
	res: RQ_Result
	setup: RQ_Server_Setup
	if !rq_server_start(&setup, variant) {
		bench_fail("realtime-quiet", fmt.tprintf("%s: server start failed", rq_variant_name(variant)))
	}
	defer rq_server_stop(&setup)
	path_buf: [64]u8
	warm_path := string(path_buf[:rq_path(path_buf[:], variant, 0)])
	warm, warm_ok := rq_open_one(setup.rs.port, warm_path)
	if !warm_ok {
		bench_fail("realtime-quiet", fmt.tprintf("%s: warmup handshake failed", rq_variant_name(variant)))
	}
	socks := make([]net.TCP_Socket, QUIET_CONNS)
	defer delete(socks)
	opened := 0
	defer rq_close_socks(socks, opened, warm)
	if !rq_wait_opens(&setup.app, 1, 10 * time.Second) {
		bench_fail("realtime-quiet", fmt.tprintf("%s: warmup open was not counted", rq_variant_name(variant)))
	}
	time.sleep(20 * time.Millisecond)
	base_heap := quiet_heap_bytes(&setup.track)
	base_rss, rss_ok := quiet_rss_bytes()
	open_start := time.tick_now()
	opened = rq_open_conns(setup.rs.port, variant, socks)
	opens_done := rq_wait_opens(&setup.app, opened + 1, 30 * time.Second)
	open_done_at := time.tick_now()
	time.sleep(100 * time.Millisecond)
	if opened != QUIET_CONNS || !opens_done || sync.atomic_load(&setup.app.state.bad) != 0 {
		bench_fail("realtime-quiet", fmt.tprintf("%s: opened %d of %d connections, bad setup %d", rq_variant_name(variant), opened, QUIET_CONNS, sync.atomic_load(&setup.app.state.bad)))
	}
	heap_grown := quiet_heap_bytes(&setup.track) - base_heap
	after_rss, after_ok := quiet_rss_bytes()
	if !rss_ok || !after_ok {
		bench_fail("realtime-quiet", fmt.tprintf("%s: cannot read resident bytes from /proc/self/statm", rq_variant_name(variant)))
	}
	rss_grown := after_rss - base_rss
	res.heap_per_conn = f64(heap_grown) / QUIET_CONNS
	res.rss_per_conn = f64(rss_grown) / QUIET_CONNS
	res.open_ms = time.duration_seconds(time.tick_diff(open_start, open_done_at)) * 1000
	return res
}

// run_realtime_quiet_case runs every variant in turns, three rounds each, and prints the table.
run_realtime_quiet_case :: proc() {
	require_fd_limit("realtime-quiet", QUIET_CONNS + 1024)
	variant_order := [5]RQ_Variant{.Plain, .Typed, .Topic, .Presence, .Identified}
	results: [3][5]RQ_Result
	for round in 0 ..< 3 {
		for v in 0 ..< 5 {
			results[round][v] = run_rq_sample(variant_order[v])
		}
	}
	plain_heap := median3(results[0][0].heap_per_conn, results[1][0].heap_per_conn, results[2][0].heap_per_conn)
	plain_rss := median3(results[0][0].rss_per_conn, results[1][0].rss_per_conn, results[2][0].rss_per_conn)
	fmt.println("realtime-quiet: bytes per connection, median of 3 rounds, difference to plain")
	fmt.println("variant        heap_bytes/conn   heap_delta   rss_bytes/conn    rss_delta     open_ms")
	for v in 0 ..< 5 {
		variant := variant_order[v]
		heap_med := median3(results[0][v].heap_per_conn, results[1][v].heap_per_conn, results[2][v].heap_per_conn)
		rss_med := median3(results[0][v].rss_per_conn, results[1][v].rss_per_conn, results[2][v].rss_per_conn)
		open_med := median3(results[0][v].open_ms, results[1][v].open_ms, results[2][v].open_ms)
		fmt.printfln("%-13s %16.1f %+12.1f %15.1f %+12.1f %11.1f", rq_variant_name(variant), heap_med, heap_med - plain_heap, rss_med, rss_med - plain_rss, open_med)
	}
}
