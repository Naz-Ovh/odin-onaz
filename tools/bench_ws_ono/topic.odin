#+build linux
package main

// Topic case: one sender in the main thread, 10,000 receivers, 1 and 4 loops.
// One connection set joins every topic, so the rounds can run in turns on the
// same sockets: plain ws_publish, a ruled topic without history, a ruled topic
// with history 1000, a presence topic where nobody changes, and a Newest topic
// published with one key. Each round publishes to one topic only.
// Memberships are mixed plain and ruled on purpose. The mixed join is a tested
// shape, and it keeps one handshake set for every round, so no round pays for
// 10,000 new handshakes. Each topic still carries only its own members.

import "core:fmt"
import "core:sync"
import "core:time"
import "onaz:ono"
import "onaz:ono/realtime"

@(private)
TOPIC_RECEIVERS :: 10_000

@(private)
TOPIC_PUBS :: 32

@(private)
TOPIC_CLIENT_SHARDS :: 4

@(private)
TOPIC_PLAIN_NAME :: "plain-topic"

@(private)
TOPIC_RULED_NAME :: "bench/nohist"

@(private)
TOPIC_HISTORY_NAME :: "bench/hist"

@(private)
TOPIC_PRESENCE_NAME :: "bench/pres"

@(private)
TOPIC_NEWEST_NAME :: "bench/newest"

@(private)
TOPIC_PLAIN_PAYLOAD :: "0123456789abcdef"

@(private)
TOPIC_TICK_EVENT :: "\"event\":\"tick\""

// Topic_State counts the five joins of every receiver and every bad join.
Topic_State :: struct {
	plain_joins:   int,
	ruled_joins:   int,
	hist_joins:    int,
	pres_joins:    int,
	newest_joins:  int,
	bad_joins:     int,
}

// Topic_Tick is the ruled publish value of the topic case.
Topic_Tick :: struct {
	x: i32,
}

// Topic_Variant picks one publish path of the topic case.
Topic_Variant :: enum {
	Plain,
	Ruled,
	History,
	Presence,
	Newest,
}

// Topic_Result is one measured publish round.
Topic_Result :: struct {
	deliveries_s: f64,
	server_us:    f64,
	client_us:    f64,
}

// topic_join_count adds one successful join to its counter.
topic_join_count :: proc(st: ^Topic_State, variant: Topic_Variant) {
	switch variant {
	case .Plain:
		sync.atomic_add(&st.plain_joins, 1)
	case .Ruled:
		sync.atomic_add(&st.ruled_joins, 1)
	case .History:
		sync.atomic_add(&st.hist_joins, 1)
	case .Presence:
		sync.atomic_add(&st.pres_joins, 1)
	case .Newest:
		sync.atomic_add(&st.newest_joins, 1)
	}
}

// topic_join_one joins ws to one topic of the case and counts the outcome.
topic_join_one :: proc(ws: ^ono.Ws(Topic_State), name: string, variant: Topic_Variant) {
	result := realtime.join(ws, name)
	if result == .Joined || result == .Joined_Gap {
		topic_join_count(ws.app, variant)
	} else {
		sync.atomic_add(&ws.app.bad_joins, 1)
	}
}

// topic_open joins every new connection to all five topics of the case.
topic_open :: proc(ws: ^ono.Ws(Topic_State)) {
	topic_join_one(ws, TOPIC_PLAIN_NAME, .Plain)
	topic_join_one(ws, TOPIC_RULED_NAME, .Ruled)
	topic_join_one(ws, TOPIC_HISTORY_NAME, .History)
	topic_join_one(ws, TOPIC_PRESENCE_NAME, .Presence)
	topic_join_one(ws, TOPIC_NEWEST_NAME, .Newest)
}

// topic_publish_one publishes one message on the path of variant.
topic_publish_one :: proc(app: ^ono.App(Topic_State), variant: Topic_Variant) -> bool {
	switch variant {
	case .Plain:
		return ono.ws_publish(app, TOPIC_PLAIN_NAME, TOPIC_PLAIN_PAYLOAD)
	case .Ruled:
		return realtime.publish(app, TOPIC_RULED_NAME, "tick", Topic_Tick{x = 1})
	case .History:
		return realtime.publish(app, TOPIC_HISTORY_NAME, "tick", Topic_Tick{x = 1})
	case .Presence:
		return realtime.publish(app, TOPIC_PRESENCE_NAME, "tick", Topic_Tick{x = 1})
	case .Newest:
		return realtime.publish(app, TOPIC_NEWEST_NAME, "tick", Topic_Tick{x = 1}, "AAPL")
	}
	return false
}

// topic_variant_name is the table name of one variant.
topic_variant_name :: proc(variant: Topic_Variant) -> string {
	switch variant {
	case .Plain:
		return "plain"
	case .Ruled:
		return "ruled"
	case .History:
		return "history1000"
	case .Presence:
		return "presence"
	case .Newest:
		return "newest-key"
	}
	return "?"
}

// topic_joins_done tells whether every receiver joined every topic on every loop.
topic_joins_done :: proc(st: ^Topic_State) -> bool {
	return sync.atomic_load(&st.plain_joins) >= TOPIC_RECEIVERS &&
		sync.atomic_load(&st.ruled_joins) >= TOPIC_RECEIVERS &&
		sync.atomic_load(&st.hist_joins) >= TOPIC_RECEIVERS &&
		sync.atomic_load(&st.pres_joins) >= TOPIC_RECEIVERS &&
		sync.atomic_load(&st.newest_joins) >= TOPIC_RECEIVERS
}

// topic_register_topics registers the four ruled topic patterns of the case.
topic_register_topics :: proc(app: ^ono.App(Topic_State)) {
	realtime.topic(app, TOPIC_RULED_NAME, realtime.Topic{})
	realtime.topic(app, TOPIC_HISTORY_NAME, realtime.Topic{history = 1000, history_bytes = 8 * 1024 * 1024})
	realtime.topic(app, TOPIC_PRESENCE_NAME, realtime.Topic{presence = true})
	realtime.topic(app, TOPIC_NEWEST_NAME, realtime.Topic{slow = .Newest})
}

// run_topic_round publishes TOPIC_PUBS messages on variant and checks the deliveries.
run_topic_round :: proc(app: ^ono.App(Topic_State), set: ^Raw_Client_Set, variant: Topic_Variant, loops: int) -> Topic_Result {
	res: Topic_Result
	if variant == .Plain {
		raw_clients_set_expect(set, transmute([]u8)string(TOPIC_PLAIN_PAYLOAD), "")
	} else {
		raw_clients_set_expect(set, nil, TOPIC_TICK_EVENT)
	}
	if !raw_clients_settle(set, 5 * time.Second) {
		raw_clients_stop(set)
		bench_fail("topic", fmt.tprintf("%s loops=%d: client counters never settled", topic_variant_name(variant), loops))
	}
	before := raw_clients_snapshot(set)
	proc0 := process_cpu_seconds()
	main0 := thread_cpu_seconds()
	t0 := time.tick_now()
	raw_clients_go(set)
	published := 0
	pub_deadline := time.tick_add(time.tick_now(), 20 * time.Second)
	for published < TOPIC_PUBS && time.tick_since(pub_deadline) < 0 {
		if topic_publish_one(app, variant) {
			published += 1
		} else {
			time.sleep(100 * time.Microsecond)
		}
	}
	done_ok := raw_clients_wait_done(set)
	detail := ""
	if !done_ok {
		detail = "the client threads did not finish"
	}
	t1 := time.tick_now()
	proc1 := process_cpu_seconds()
	main1 := thread_cpu_seconds()
	after := raw_clients_snapshot(set)
	want := i64(TOPIC_PUBS * TOPIC_RECEIVERS)
	got := after.messages - before.messages
	elapsed := time.duration_seconds(time.tick_diff(t0, t1))
	switch {
	case detail != "":
	case published != TOPIC_PUBS:
		detail = "not all publishes were accepted"
	case raw_clients_round_bad(set):
		detail = "a client thread timed out or a send failed"
	case got != want:
		detail = "wrong number of delivered frames"
	case after.missed != before.missed:
		detail = "a missed notice arrived"
	case after.bad != before.bad:
		detail = "frames with a wrong payload arrived"
	case after.closed != before.closed:
		detail = "a connection closed during the round"
	case elapsed <= 0:
		detail = "the clock did not move"
	}
	if detail != "" {
		timeouts := raw_clients_timeout_count(set)
		raw_clients_stop(set)
		bench_fail("topic", fmt.tprintf("%s loops=%d: %s (published %d of %d, delivered %d of %d, missed %d, bad %d, closed %d, shard timeouts %d)",
			topic_variant_name(variant), loops, detail, published, TOPIC_PUBS, got, want,
			after.missed - before.missed, after.bad - before.bad, after.closed - before.closed, timeouts))
	}
	client_cpu := raw_clients_client_cpu(set)
	server_cpu := max(proc1 - proc0 - (main1 - main0) - client_cpu, 0)
	res.deliveries_s = f64(want) / elapsed
	res.server_us = server_cpu / f64(want) * 1.0e6
	res.client_us = client_cpu / f64(want) * 1.0e6
	return res
}

// run_topic_block runs all variants in turns on one server with loops server loops.
run_topic_block :: proc(block_index: int, loops: int, results: ^[2][5][3]Topic_Result, variant_order: [5]Topic_Variant) {
	app := ono.app_init(Topic_State, Topic_State{}, ono.App_Options{capacity = TOPIC_RECEIVERS + 64})
	topic_register_topics(&app)
	ono.ws(&app, "/bench", ono.Ws_Handlers(Topic_State){open = topic_open}, ono.Ws_Options{max_waiting = 1 << 20})
	rs, err := ono.start(&app, "127.0.0.1", 0, loops)
	if err != .None {
		ono.app_destroy(&app)
		bench_fail("topic", fmt.tprintf("loops=%d: server start failed (%v)", loops, err))
	}
	cfg := Raw_Client_Cfg{port = rs.port, path = "/bench", total = TOPIC_RECEIVERS, shards = TOPIC_CLIENT_SHARDS, threshold = TOPIC_PUBS}
	set, sok := raw_clients_start(cfg)
	if !sok {
		ono.stop(&rs)
		ono.app_destroy(&app)
		bench_fail("topic", fmt.tprintf("loops=%d: cannot start the client threads", loops))
	}
	if !raw_clients_wait_ready(set) {
		bench_fail("topic", fmt.tprintf("loops=%d: receivers did not open in time", loops))
	}
	opened_seen := raw_clients_snapshot(set).opened
	if opened_seen != TOPIC_RECEIVERS {
		raw_clients_stop(set)
		ono.stop(&rs)
		ono.app_destroy(&app)
		bench_fail("topic", fmt.tprintf("loops=%d: only %d of %d receivers opened", loops, opened_seen, TOPIC_RECEIVERS))
	}
	join_deadline := time.tick_add(time.tick_now(), 20 * time.Second)
	for !topic_joins_done(&app.state) && time.tick_since(join_deadline) < 0 {
		time.sleep(time.Millisecond)
	}
	bad_joins_seen := sync.atomic_load(&app.state.bad_joins)
	if !topic_joins_done(&app.state) || bad_joins_seen != 0 {
		raw_clients_stop(set)
		ono.stop(&rs)
		ono.app_destroy(&app)
		bench_fail("topic", fmt.tprintf("loops=%d: joins incomplete (bad %d)", loops, bad_joins_seen))
	}
	for round in 0 ..< 3 {
		for v_idx in 0 ..< 5 {
			variant := variant_order[v_idx]
			results[block_index][int(variant)][round] = run_topic_round(&app, set, variant, loops)
		}
	}
	raw_clients_stop(set)
	ono.stop(&rs)
	ono.app_destroy(&app)
}

// run_topic_case runs the 1-loop and 4-loop blocks and prints the median table.
run_topic_case :: proc() {
	require_fd_limit("topic", TOPIC_RECEIVERS + 1024)
	variant_order := [5]Topic_Variant{.Plain, .Ruled, .History, .Presence, .Newest}
	results: [2][5][3]Topic_Result
	for block_index in 0 ..< 2 {
		loops := 1 if block_index == 0 else 4
		run_topic_block(block_index, loops, &results, variant_order)
	}
	fmt.println("topic: 10000 receivers, 1 sender, median of 3 rounds in turns")
	fmt.println("one connection set joined to every topic; each round publishes to one topic")
	fmt.println("loops variant        deliveries/s   server_us/delivery   client_us/delivery")
	for block_index in 0 ..< 2 {
		loops := 1 if block_index == 0 else 4
		for v in 0 ..< 5 {
			variant := variant_order[v]
			r := &results[block_index][v]
			fmt.printfln("%5d %-13s %14.0f %18.4f %18.4f", loops, topic_variant_name(variant),
				median3(r[0].deliveries_s, r[1].deliveries_s, r[2].deliveries_s),
				median3(r[0].server_us, r[1].server_us, r[2].server_us),
				median3(r[0].client_us, r[1].client_us, r[2].client_us))
		}
	}
}
