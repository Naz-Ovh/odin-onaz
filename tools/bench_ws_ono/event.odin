#+build linux
package main

// Event case: one connection at depth 64. A plain ono.ws route decodes the
// client JSON itself and answers with ws_send_json. A typed realtime route
// decodes into a struct and answers with emit. The client is one raw-socket
// thread with prepared frames; it counts messages and compares payloads byte
// by byte without parsing JSON. Server CPU is process CPU minus the main
// thread and the client thread, the same accounting as the topic rounds.

import "core:fmt"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:ono"
import "onaz:ono/realtime"

@(private)
EVENT_DEPTH :: 64

@(private)
EVENT_WARM :: 2048

@(private)
EVENT_TOTAL :: 300_000

@(private)
EVENT_PLAIN_REQUEST :: "{\"x\":1,\"y\":2}"

@(private)
EVENT_PLAIN_REPLY :: "{\"x\":1,\"y\":2}"

@(private)
EVENT_RT_REQUEST :: "{\"event\":\"move\",\"data\":{\"x\":1,\"y\":2}}"

@(private)
EVENT_RT_REPLY :: "{\"event\":\"moved\",\"data\":{\"x\":1,\"y\":2}}"

// Event_Point is the request and reply value of both variants.
Event_Point :: struct {
	x: i32,
	y: i32,
}

// Event_State counts handled messages and failed decodes of one server.
Event_State :: struct {
	handled: int,
	bad:     int,
}

// Event_Variant picks the plain route or the typed realtime route.
Event_Variant :: enum {
	Plain,
	Typed,
}

// Event_Result is one measured sample.
Event_Result :: struct {
	server_us: f64,
	client_us: f64,
	msgs_s:    f64,
}

// event_plain_message decodes one message itself and answers with the same point.
event_plain_message :: proc(ws: ^ono.Ws(Event_State), kind: ono.Ws_Kind, data: []u8) {
	_ = kind
	p: Event_Point
	if !ono.ws_read_json(ws, data, &p) {
		sync.atomic_add(&ws.app.bad, 1)
		return
	}
	sync.atomic_add(&ws.app.handled, 1)
	_ = ono.ws_send_json(ws, p)
}

// event_typed_move is the typed handler: it answers with emit.
event_typed_move :: proc(ws: ^ono.Ws(Event_State), m: Event_Point) {
	sync.atomic_add(&ws.app.handled, 1)
	_ = realtime.emit(ws, "moved", Event_Point{x = m.x, y = m.y})
}

// event_variant_name is the table name of one variant.
event_variant_name :: proc(variant: Event_Variant) -> string {
	switch variant {
	case .Plain:
		return "plain"
	case .Typed:
		return "typed"
	}
	return "?"
}

// Event_Client is the raw-socket client thread of one sample.
Event_Client :: struct {
	port:       int,
	frame:      []u8,
	target:     int,
	sent:       int,
	rx:         Rx_Conn,
	client_cpu: f64,
	ok:         bool,
	open_bad:   bool,
	ready_sema: sync.Sema,
	warm_sema:  sync.Sema,
	warm_done_sema: sync.Sema,
	go_sema:    sync.Sema,
	done_sema:  sync.Sema,
	quit_sema:  sync.Sema,
}

// event_client_drive keeps depth frames in flight until until messages arrived.
event_client_drive :: proc(cl: ^Event_Client, until: int) -> bool {
	deadline := time.tick_add(time.tick_now(), 25 * time.Second)
	buf: [8192]u8
	for cl.sent < cl.target && cl.sent - cl.rx.messages < EVENT_DEPTH {
		if !raw_send_all(cl.rx.sock, cl.frame) {
			return false
		}
		cl.sent += 1
	}
	for cl.rx.messages < until {
		if time.tick_since(deadline) > 0 {
			return false
		}
		n, err := net.recv_tcp(cl.rx.sock, buf[:])
		if err != nil {
			if err == .Timeout || err == .Would_Block || err == .Interrupted {
				continue
			}
			cl.rx.eof = true
			return false
		}
		if n <= 0 {
			cl.rx.eof = true
			return false
		}
		rx_feed(&cl.rx, buf[:n])
		if cl.rx.ping_pending {
			if !raw_pong_send(cl.rx.sock, cl.rx.ping_buf[:cl.rx.ping_acc]) {
				return false
			}
			cl.rx.ping_pending = false
		}
		if cl.rx.closed_seen || cl.rx.eof {
			return false
		}
		for cl.sent < cl.target && cl.sent - cl.rx.messages < EVENT_DEPTH {
			if !raw_send_all(cl.rx.sock, cl.frame) {
				return false
			}
			cl.sent += 1
		}
	}
	return true
}

// event_client_run is the client thread entry: handshake, warmup, measured run, close.
event_client_run :: proc(data: rawptr) {
	cl := cast(^Event_Client)data
	hs := raw_handshake(cl.port, "/echo")
	if !hs.ok {
		cl.open_bad = true
		sync.sema_post(&cl.ready_sema)
		sync.sema_wait(&cl.quit_sema)
		return
	}
	cl.rx.sock = hs.sock
	if hs.used > hs.body_off {
		rx_feed(&cl.rx, hs.buf[hs.body_off:hs.used])
	}
	sync.sema_post(&cl.ready_sema)
	sync.sema_wait(&cl.warm_sema)
	drive_ok := event_client_drive(cl, EVENT_WARM)
	sync.sema_post(&cl.warm_done_sema)
	sync.sema_wait(&cl.go_sema)
	cpu0 := thread_cpu_seconds()
	if drive_ok {
		drive_ok = event_client_drive(cl, cl.target)
	}
	cl.client_cpu = thread_cpu_seconds() - cpu0
	cl.ok = drive_ok && cl.rx.bad_payloads == 0 && cl.rx.missed == 0 && !cl.rx.closed_seen && !cl.rx.eof
	sync.sema_post(&cl.done_sema)
	sync.sema_wait(&cl.quit_sema)
	net.close(cl.rx.sock)
}

// run_event_sample runs one sample of variant and ends the program on a wrong count.
run_event_sample :: proc(variant: Event_Variant) -> Event_Result {
	res: Event_Result
	app := ono.app_init(Event_State, Event_State{})
	switch variant {
	case .Plain:
		ono.ws(&app, "/echo", ono.Ws_Handlers(Event_State){message = event_plain_message}, ono.Ws_Options{max_waiting = 1 << 20})
	case .Typed:
		realtime.events(&app, "/echo", realtime.Events(Event_State){
			on = {realtime.on("move", event_typed_move)},
		}, ono.Ws_Options{max_waiting = 1 << 20})
	}
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if err != .None {
		ono.app_destroy(&app)
		bench_fail("event", "server start failed")
	}
	request := EVENT_PLAIN_REQUEST if variant == .Plain else EVENT_RT_REQUEST
	reply := EVENT_PLAIN_REPLY if variant == .Plain else EVENT_RT_REPLY
	frame, fok := make_client_frame(1, transmute([]u8)request, context.allocator)
	if !fok {
		ono.stop(&rs)
		ono.app_destroy(&app)
		bench_fail("event", "cannot build the client frame")
	}
	cl := Event_Client{port = rs.port, frame = frame, target = EVENT_WARM + EVENT_TOTAL}
	cl.rx.expected = transmute([]u8)reply
	cl_thread := thread.create_and_start_with_data(rawptr(&cl), event_client_run)
	if cl_thread == nil {
		delete(frame, context.allocator)
		ono.stop(&rs)
		ono.app_destroy(&app)
		bench_fail("event", "cannot start the client thread")
	}
	detail := ""
	if !sync.sema_wait_with_timeout(&cl.ready_sema, 30 * time.Second) || cl.open_bad {
		detail = "client handshake failed"
	} else {
		sync.sema_post(&cl.warm_sema)
		if !sync.sema_wait_with_timeout(&cl.warm_done_sema, 30 * time.Second) {
			detail = "warmup did not finish"
		} else if cl.rx.bad_payloads != 0 || cl.rx.missed != 0 || cl.rx.closed_seen || cl.rx.eof {
			detail = "warmup frames were wrong"
		} else {
			proc0 := process_cpu_seconds()
			main0 := thread_cpu_seconds()
			t0 := time.tick_now()
			sync.sema_post(&cl.go_sema)
			if !sync.sema_wait_with_timeout(&cl.done_sema, 30 * time.Second) {
				detail = "measured run did not finish"
			} else {
				t1 := time.tick_now()
				proc1 := process_cpu_seconds()
				main1 := thread_cpu_seconds()
				elapsed := time.duration_seconds(time.tick_diff(t0, t1))
				got := cl.rx.messages - EVENT_WARM
				server_cpu := max(proc1 - proc0 - (main1 - main0) - cl.client_cpu, 0)
				switch {
				case !cl.ok:
					detail = "client stopped early or frames were wrong"
				case got != EVENT_TOTAL:
					detail = "wrong number of reply frames"
				case cl.rx.bad_payloads != 0:
					detail = "reply payloads differ"
				case cl.rx.missed != 0:
					detail = "a missed notice arrived"
				case sync.atomic_load(&app.state.bad) != 0:
					detail = "the server rejected a message"
				case sync.atomic_load(&app.state.handled) != EVENT_WARM + EVENT_TOTAL:
					detail = "the server handled a wrong number of messages"
				case elapsed <= 0:
					detail = "the clock did not move"
				}
				if detail == "" {
					res.server_us = server_cpu / f64(EVENT_TOTAL) * 1.0e6
					res.client_us = cl.client_cpu / f64(EVENT_TOTAL) * 1.0e6
					res.msgs_s = f64(EVENT_TOTAL) / elapsed
				}
			}
		}
	}
	received := cl.rx.messages
	bad_frames := cl.rx.bad_payloads
	sync.sema_post(&cl.warm_sema)
	sync.sema_post(&cl.go_sema)
	sync.sema_post(&cl.quit_sema)
	thread.join(cl_thread)
	thread.destroy(cl_thread)
	delete(frame, context.allocator)
	ono.stop(&rs)
	ono.app_destroy(&app)
	if detail != "" {
		bench_fail("event", fmt.tprintf("%s variant: %s (received %d frames, bad %d)", event_variant_name(variant), detail, received, bad_frames))
	}
	return res
}

// run_event_case runs both variants in turns, three rounds each, and prints the table.
run_event_case :: proc() {
	results: [3][2]Event_Result
	for round in 0 ..< 3 {
		for v in 0 ..< 2 {
			variant: Event_Variant = .Plain if v == 0 else .Typed
			results[round][v] = run_event_sample(variant)
		}
	}
	plain_server := median3(results[0][0].server_us, results[1][0].server_us, results[2][0].server_us)
	typed_server := median3(results[0][1].server_us, results[1][1].server_us, results[2][1].server_us)
	plain_client := median3(results[0][0].client_us, results[1][0].client_us, results[2][0].client_us)
	typed_client := median3(results[0][1].client_us, results[1][1].client_us, results[2][1].client_us)
	plain_msgs := median3(results[0][0].msgs_s, results[1][0].msgs_s, results[2][0].msgs_s)
	typed_msgs := median3(results[0][1].msgs_s, results[1][1].msgs_s, results[2][1].msgs_s)
	delta := (typed_server - plain_server) / plain_server * 100 if plain_server > 0 else 0
	fmt.println("event: one connection, depth 64, median of 3 rounds")
	fmt.println("variant    server_us/msg    client_us/msg      msgs/s    delta_pct")
	fmt.printfln("%-10s %14.4f %14.4f %11.0f %+10.2f", event_variant_name(.Plain), plain_server, plain_client, plain_msgs, 0.0)
	fmt.printfln("%-10s %14.4f %14.4f %11.0f %+10.2f", event_variant_name(.Typed), typed_server, typed_client, typed_msgs, delta)
}
