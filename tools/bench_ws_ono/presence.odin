#+build linux
package main

// Presence case: 1,000 members join one presence topic. Then the first 100
// members send one set_me event each every 100 ms for 3 s: 30 rounds. The
// server handler stores a per-connection step with realtime.set_me, so every
// round changes the value. Clients count presence frames and payload bytes
// without parsing JSON. The case also reads the member list at the end and
// checks that exactly the 100 senders reached step 30.
// The counted window starts at the first send round and ends after the last
// handler ran and the client counters settled, so the final presence flush
// belongs to the window. Server CPU is process CPU minus the main thread and
// the four client shard threads, as in the topic case.
// The server runs one loop. Presence frames keep their order per connection
// on one loop, and one loop keeps the flush count easy to reason about.

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import "onaz:ono"
import "onaz:ono/realtime"

@(private)
PRES_MEMBERS :: 1000

@(private)
PRES_SENDERS :: 100

@(private)
PRES_ROUNDS :: 30

@(private)
PRES_TOPIC :: "room/7"

@(private)
PRES_REQUEST :: "{\"event\":\"set_name\",\"data\":{\"v\":1}}"

@(private)
PRES_EXPECT :: "\"event\":\"presence\""

// Presence_State counts joins and failed set_me calls of one server.
Presence_State :: struct {
	joins:     int,
	handled:   int,
	bad_sets:  int,
	bad_joins: int,
}

// Presence_Me is the presence value of the case.
Presence_Me :: struct {
	step: i64,
}

// Presence_In is the client event value; the handler ignores it.
Presence_In :: struct {
	v: i64,
}

// Presence_Conn is the per-connection step counter of the handler.
Presence_Conn :: struct {
	step: i64,
}

// Presence_Result is one measured presence round.
Presence_Result :: struct {
	join_ms:             f64,
	elapsed_s:           f64,
	frames_per_member:   f64,
	payload_per_member:  f64,
	server_us_per_frame: f64,
	client_us_per_frame: f64,
}

// Presence_Server_Setup owns one started presence server.
Presence_Server_Setup :: struct {
	app: ono.App(Presence_State),
	rs:  ono.Running_Server(Presence_State),
}

// presence_register registers the presence topic and the set_name route on app.
presence_register :: proc(app: ^ono.App(Presence_State)) {
	realtime.topic(app, "room/*", realtime.Topic{presence = true})
	realtime.events(app, "/live", realtime.Events(Presence_State){
		on = {realtime.on("set_name", presence_on_set_name)},
		open = presence_open,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
}

// presence_server_start registers and starts the server on one loop.
// Memory: the caller owns setup and ends it with presence_server_stop.
// Failure: false, with the app already destroyed.
presence_server_start :: proc(setup: ^Presence_Server_Setup) -> bool {
	setup.app = ono.app_init(Presence_State, Presence_State{}, ono.App_Options{capacity = PRES_MEMBERS + 64})
	presence_register(&setup.app)
	rs, err := ono.start(&setup.app, "127.0.0.1", 0, 1)
	if err != .None {
		ono.app_destroy(&setup.app)
		return false
	}
	setup.rs = rs
	return true
}

// presence_server_stop stops the server and destroys its app.
presence_server_stop :: proc(setup: ^Presence_Server_Setup) {
	ono.stop(&setup.rs)
	ono.app_destroy(&setup.app)
}

// presence_open joins the connection to the presence topic with step 0.
presence_open :: proc(ws: ^ono.Ws(Presence_State)) {
	result := realtime.join_as(ws, PRES_TOPIC, Presence_Me{step = 0})
	if result == .Joined || result == .Joined_Gap {
		sync.atomic_add(&ws.app.joins, 1)
	} else {
		sync.atomic_add(&ws.app.bad_joins, 1)
	}
}

// presence_on_set_name stores the next step of this member.
presence_on_set_name :: proc(ws: ^ono.Ws(Presence_State), req: Presence_In) {
	_ = req
	conn := realtime.data(ws, Presence_Conn)
	if conn == nil {
		sync.atomic_add(&ws.app.bad_sets, 1)
		return
	}
	conn.step += 1
	sync.atomic_add(&ws.app.handled, 1)
	if !realtime.set_me(ws, PRES_TOPIC, Presence_Me{step = conn.step}) {
		sync.atomic_add(&ws.app.bad_sets, 1)
	}
}

// presence_count_step counts members whose stored value is at step.
presence_count_step :: proc(list: []realtime.Member, step: int) -> int {
	pattern := fmt.tprintf("\"step\":%d}", step)
	n := 0
	for m in list {
		if strings.contains(m.me, pattern) {
			n += 1
		}
	}
	return n
}

// presence_wait_joined waits for every member to join and returns the wait in milliseconds.
presence_wait_joined :: proc(app: ^ono.App(Presence_State), start: time.Tick) -> (ms: f64, ok: bool) {
	deadline := time.tick_add(time.tick_now(), 10 * time.Second)
	for sync.atomic_load(&app.state.joins) < PRES_MEMBERS && time.tick_since(deadline) < 0 {
		time.sleep(time.Millisecond)
	}
	ms = time.duration_seconds(time.tick_diff(start, time.tick_now())) * 1000
	return ms, sync.atomic_load(&app.state.joins) == PRES_MEMBERS
}

// presence_wait_handled waits until the handler ran for every send.
presence_wait_handled :: proc(app: ^ono.App(Presence_State)) {
	deadline := time.tick_add(time.tick_now(), 5 * time.Second)
	for sync.atomic_load(&app.state.handled) < PRES_SENDERS * PRES_ROUNDS && time.tick_since(deadline) < 0 {
		time.sleep(time.Millisecond)
	}
}

// run_presence_sample runs one full presence round and checks its truth.
run_presence_sample :: proc() -> Presence_Result {
	res: Presence_Result
	setup: Presence_Server_Setup
	if !presence_server_start(&setup) {
		bench_fail("presence", "server start failed")
	}
	frame, fok := make_client_frame(1, transmute([]u8)string(PRES_REQUEST), context.allocator)
	if !fok {
		presence_server_stop(&setup)
		bench_fail("presence", "cannot build the client frame")
	}
	cfg := Raw_Client_Cfg{
		port = setup.rs.port, path = "/live", total = PRES_MEMBERS, shards = 4,
		expect_sub = PRES_EXPECT, send_frame = frame, send_every = PRES_SENDERS,
		send_rounds = PRES_ROUNDS, send_interval = 100 * time.Millisecond, threshold = PRES_ROUNDS,
	}
	join_start := time.tick_now()
	set, sok := raw_clients_start(cfg)
	if !sok {
		delete(frame, context.allocator)
		presence_server_stop(&setup)
		bench_fail("presence", "cannot start the client threads")
	}
	detail := ""
	join_ms := 0.0
	if !raw_clients_wait_ready(set) {
		detail = "members did not open in time"
	} else if raw_clients_snapshot(set).opened != PRES_MEMBERS {
		detail = "not all members opened"
	} else {
		joined_ok: bool
		join_ms, joined_ok = presence_wait_joined(&setup.app, join_start)
		if !joined_ok {
			detail = "not all members joined"
		} else if !raw_clients_settle(set, 5 * time.Second) {
			detail = "client counters never settled"
		}
	}
	at30 := -1
	at0 := -1
	list_len := 0
	if detail == "" {
		before := raw_clients_snapshot(set)
		proc0 := process_cpu_seconds()
		main0 := thread_cpu_seconds()
		t0 := time.tick_now()
		raw_clients_go(set)
		done_ok := raw_clients_wait_done(set)
		settle_ok := true
		if done_ok {
			presence_wait_handled(&setup.app)
			settle_ok = raw_clients_settle(set, 5 * time.Second)
		}
		after := raw_clients_snapshot(set)
		t1 := time.tick_now()
		proc1 := process_cpu_seconds()
		main1 := thread_cpu_seconds()
		list := realtime.members(&setup.app, PRES_TOPIC, context.allocator)
		if list != nil {
			list_len = len(list)
			at30 = presence_count_step(list, PRES_ROUNDS)
			at0 = presence_count_step(list, 0)
			realtime.members_destroy(list, context.allocator)
		}
		frames := after.messages - before.messages
		payload := after.payload_bytes - before.payload_bytes
		client_cpu := raw_clients_client_cpu(set)
		server_cpu := max(proc1 - proc0 - (main1 - main0) - client_cpu, 0)
		// The order of the cases reports the first broken promise, from the
		// client threads inward to the member list of the server.
		switch {
		case !done_ok:
			detail = "the client threads did not finish"
		case raw_clients_round_bad(set):
			detail = "a client thread timed out or a send failed"
		case frames < PRES_ROUNDS * PRES_MEMBERS:
			detail = "too few presence frames"
		case after.missed != before.missed:
			detail = "a missed notice arrived"
		case after.bad != before.bad:
			detail = "frames that are not presence frames arrived"
		case after.closed != before.closed:
			detail = "a connection closed during the round"
		case sync.atomic_load(&setup.app.state.bad_sets) != 0 || sync.atomic_load(&setup.app.state.bad_joins) != 0:
			detail = "a join or set_me call failed on the server"
		case !settle_ok:
			detail = "client counters never settled after the last round"
		case sync.atomic_load(&setup.app.state.handled) != PRES_SENDERS * PRES_ROUNDS:
			detail = "the handler did not run for every send"
		case list_len != PRES_MEMBERS:
			detail = "the member list does not hold every member"
		case at30 != PRES_SENDERS:
			detail = "the member list does not show step 30 for exactly the senders"
		case at0 != PRES_MEMBERS - PRES_SENDERS:
			detail = "a member that never sent changed its value"
		case time.duration_seconds(time.tick_diff(t0, t1)) < 2.9:
			detail = "the send schedule ended before 3 s"
		case:
			res.join_ms = join_ms
			res.elapsed_s = time.duration_seconds(time.tick_diff(t0, t1))
			res.frames_per_member = f64(frames) / PRES_MEMBERS
			res.payload_per_member = f64(payload) / PRES_MEMBERS
			res.server_us_per_frame = server_cpu / f64(frames) * 1.0e6
			res.client_us_per_frame = client_cpu / f64(frames) * 1.0e6
		}
	}
	joins_seen := sync.atomic_load(&setup.app.state.joins)
	handled_seen := sync.atomic_load(&setup.app.state.handled)
	raw_clients_stop(set)
	delete(frame, context.allocator)
	presence_server_stop(&setup)
	if detail != "" {
		bench_fail("presence", fmt.tprintf("%s (joined %d, handled %d, at step 30: %d)", detail, joins_seen, handled_seen, at30))
	}
	return res
}

// run_presence_case runs three full rounds and prints the median table.
run_presence_case :: proc() {
	require_fd_limit("presence", PRES_MEMBERS + 1024)
	results: [3]Presence_Result
	for round in 0 ..< 3 {
		results[round] = run_presence_sample()
	}
	fmt.println("presence: 1000 members, 100 senders set_me every 100 ms for 3 s, median of 3 rounds")
	fmt.println("variant     join_ms   elapsed_s   frames/member   payload_bytes/member   server_us/frame   client_us/frame")
	fmt.printfln("%-10s %9.1f %11.2f %14.1f %21.1f %16.4f %16.4f", "presence",
		median3(results[0].join_ms, results[1].join_ms, results[2].join_ms),
		median3(results[0].elapsed_s, results[1].elapsed_s, results[2].elapsed_s),
		median3(results[0].frames_per_member, results[1].frames_per_member, results[2].frames_per_member),
		median3(results[0].payload_per_member, results[1].payload_per_member, results[2].payload_per_member),
		median3(results[0].server_us_per_frame, results[1].server_us_per_frame, results[2].server_us_per_frame),
		median3(results[0].client_us_per_frame, results[1].client_us_per_frame, results[2].client_us_per_frame))
}
