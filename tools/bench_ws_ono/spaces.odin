#+build linux
package main

// Spaces case: 1,000 spaces with 8 members each (8,000 connections). Members
// open space by space, so the members of one space spread over the loops as
// the server distributes connections. The tick runs every 50 ms. In a ticks
// round it sends one players event with 8 positions to all members, and each
// member sends one move event a second. A quiet round runs the same ticks
// but sends nothing, and the clients send no moves.
// Variants: quiet and ticks on one 4-loop server in turns, then ticks on a
// 1-loop server. Each round is 100 ticks, about 5 s. The tick handler counts
// the ticks it sent per space; the case reads those counts back with
// space_call and checks that every member received exactly that many tick
// messages in the window and nothing else. Server CPU is process CPU minus
// the main thread and the client shard threads, as in the topic case.
// Moves variant: 200 spaces with 8 members on 4 loops. The tick sends
// nothing; every member sends 20 moves a second in bursts of 4, and the
// move handler broadcasts each move to the 7 other members. Each round is
// 10 bursts over about 2 s, so every member receives 280 moves.

import "core:fmt"
import "core:mem"
import "core:sync"
import "core:time"
import "onaz:ono"
import "onaz:ono/realtime"

@(private)
SPACES_COUNT :: 1000

@(private)
SPACES_MEMBERS :: 8

@(private)
SPACES_CONNS :: SPACES_COUNT * SPACES_MEMBERS

@(private)
SPACES_TICKS :: 100

@(private)
SPACES_MOVE_ROUNDS :: 5

@(private)
SPACES_MOVE_PAYLOAD :: "{\"event\":\"move\",\"data\":{\"dx\":1}}"

@(private)
SPACES_PLAYERS_SUB :: "\"event\":\"players\""

@(private)
SPACES_MOVE_SUB :: "\"event\":\"move\""

@(private)
SPACES_MOVES_COUNT :: 200

@(private)
SPACES_MOVES_CONNS :: SPACES_MOVES_COUNT * SPACES_MEMBERS

@(private)
SPACES_MOVES_BURST :: 4

@(private)
SPACES_MOVES_BURSTS :: 10

@(private)
SPACES_MOVES_PER_MEMBER :: SPACES_MOVES_BURST * SPACES_MOVES_BURSTS

@(private)
SPACES_MOVES_EXPECTED :: SPACES_MOVES_PER_MEMBER * (SPACES_MEMBERS - 1)

// Spaces_State counts joins, leaves, handled moves, and failed sends of one server.
Spaces_State :: struct {
	opens:     int,
	leaves:    int,
	moves:     int,
	bad_sends: int,
	send_on:   int,
	broadcast_moves: int,
}

// Spaces_Game is the state of one space: one position per member and the sent tick count.
Spaces_Game :: struct {
	xs:         [8]i32,
	ticks_sent: u64,
}

// Spaces_Move is the client event value of the case.
Spaces_Move :: struct {
	dx: i32,
}

// Spaces_Players is the tick event value: the 8 positions of one space.
Spaces_Players :: struct {
	xs: [8]i32,
}

// Spaces_Result is one measured round.
Spaces_Result :: struct {
	pct_core:         f64,
	us_per_delivery:  f64,
	deliveries_s:     f64,
	latest_gap_ms:    f64,
	heap_per_member:  f64,
	rss_per_member:   f64,
	heap_per_empty:   f64,
	rss_per_empty:    f64,
}

// spaces_open counts one joined member.
spaces_open :: proc(sp: ^realtime.Live_Space(Spaces_State, Spaces_Game), m: ^realtime.Space_Member(Spaces_State, Spaces_Game)) -> bool {
	_ = m
	sync.atomic_add(&sp.app.opens, 1)
	return true
}

// spaces_close counts one left member.
spaces_close :: proc(sp: ^realtime.Live_Space(Spaces_State, Spaces_Game), m: ^realtime.Space_Member(Spaces_State, Spaces_Game)) {
	_ = m
	sync.atomic_add(&sp.app.leaves, 1)
}

// spaces_on_move adds the move delta to the position of this member and,
// in a moves round, broadcasts the move to the other members.
spaces_on_move :: proc(sp: ^realtime.Live_Space(Spaces_State, Spaces_Game), m: ^realtime.Space_Member(Spaces_State, Spaces_Game), v: Spaces_Move) {
	idx := int(m.id) - 1
	if idx >= 0 && idx < SPACES_MEMBERS {
		sp.state.xs[idx] += v.dx
	}
	sync.atomic_add(&sp.app.moves, 1)
	if sync.atomic_load(&sp.app.broadcast_moves) != 0 {
		if !realtime.space_send_all(sp, "move", v, m.id) {
			sync.atomic_add(&sp.app.bad_sends, 1)
		}
	}
}

// spaces_tick sends the positions to all members when this round sends.
spaces_tick :: proc(sp: ^realtime.Live_Space(Spaces_State, Spaces_Game), dt: time.Duration) {
	_ = dt
	if sync.atomic_load(&sp.app.send_on) == 0 {
		return
	}
	sp.state.ticks_sent += 1
	if !realtime.space_send_all(sp, "players", Spaces_Players{xs = sp.state.xs}) {
		sync.atomic_add(&sp.app.bad_sends, 1)
	}
}

// Spaces_Tick_Read carries one ticks_sent answer of space_call back to the main thread.
Spaces_Tick_Read :: struct {
	value: u64,
	total: ^int,
}

// spaces_read_ticks_run copies the sent tick count of one space out.
spaces_read_ticks_run :: proc(sp: ^realtime.Live_Space(Spaces_State, Spaces_Game), data: rawptr) {
	r := cast(^Spaces_Tick_Read)data
	if sp != nil {
		r.value = sp.state.ticks_sent
	}
	sync.atomic_add(r.total, 1)
}

// spaces_path writes /game/<index> into buf and returns it as a string.
spaces_path :: proc(buf: []u8, index: int) -> string {
	pos := copy(buf, transmute([]u8)string("/game/"))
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
	return string(buf[:pos + nd])
}

// spaces_read_ticks reads the sent tick count of every space into dest. Failure: false.
spaces_read_ticks :: proc(app: ^ono.App(Spaces_State), dest: []u64) -> bool {
	reads := make([]Spaces_Tick_Read, SPACES_COUNT)
	defer delete(reads)
	total := 0
	path_buf: [32]u8
	for i in 0 ..< SPACES_COUNT {
		reads[i] = Spaces_Tick_Read{total = &total}
		if !realtime.space_call(app, spaces_path(path_buf[:], i), spaces_read_ticks_run, rawptr(&reads[i])) {
			return false
		}
	}
	deadline := time.tick_add(time.tick_now(), 10 * time.Second)
	for sync.atomic_load(&total) < SPACES_COUNT && time.tick_since(deadline) < 0 {
		time.sleep(time.Millisecond)
	}
	if sync.atomic_load(&total) != SPACES_COUNT {
		return false
	}
	for i in 0 ..< SPACES_COUNT {
		dest[i] = reads[i].value
	}
	return true
}

// Spaces_Setup owns one started spaces server and its tracking allocator.
Spaces_Setup :: struct {
	track: mem.Tracking_Allocator,
	app:   ono.App(Spaces_State),
	rs:    ono.Running_Server(Spaces_State),
}

// spaces_server_start registers the space route and starts loops loops on the tracking allocator.
// Memory: spaces_server_stop ends the tracking allocator. Failure: false, with setup already destroyed.
spaces_server_start :: proc(setup: ^Spaces_Setup, loops: int) -> bool {
	mem.tracking_allocator_init(&setup.track, context.allocator)
	allocator := mem.tracking_allocator(&setup.track)
	setup.app = ono.app_init(Spaces_State, Spaces_State{}, ono.App_Options{capacity = SPACES_CONNS + 64}, allocator)
	realtime.space(&setup.app, "/game/:id", realtime.Space(Spaces_State, Spaces_Game){
		open = spaces_open,
		close = spaces_close,
		on = {realtime.space_on("move", spaces_on_move)},
		tick = spaces_tick,
		tick_ms = 50,
		idle_seconds = 120,
		slow = .Drop,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	rs, err := ono.start(&setup.app, "127.0.0.1", 0, loops)
	if err != .None {
		ono.app_destroy(&setup.app)
		mem.tracking_allocator_destroy(&setup.track)
		return false
	}
	setup.rs = rs
	return true
}

// spaces_server_stop stops the server, destroys the app, and ends the tracking allocator.
spaces_server_stop :: proc(setup: ^Spaces_Setup) {
	ono.stop(&setup.rs)
	ono.app_destroy(&setup.app)
	mem.tracking_allocator_destroy(&setup.track)
}

// spaces_block_fail stops the client set and the server, then ends the program FAILED.
spaces_block_fail :: proc(setup: ^Spaces_Setup, set: ^Raw_Client_Set, what: string) {
	if set != nil {
		raw_clients_stop(set)
	}
	spaces_server_stop(setup)
	bench_fail("spaces", what)
}

// spaces_heap_settled waits until the tracked heap stops moving and returns heap and resident bytes.
spaces_heap_settled :: proc(setup: ^Spaces_Setup) -> (heap: int, rss: int, ok: bool) {
	prev := quiet_heap_bytes(&setup.track)
	deadline := time.tick_add(time.tick_now(), 5 * time.Second)
	for time.tick_since(deadline) < 0 {
		time.sleep(100 * time.Millisecond)
		cur := quiet_heap_bytes(&setup.track)
		if cur == prev {
			rss_now, rss_ok := quiet_rss_bytes()
			return cur, rss_now, rss_ok
		}
		prev = cur
	}
	return prev, 0, false
}

// spaces_wait_count waits until an app counter reaches want.
spaces_wait_count :: proc(counter: ^int, want: int, timeout: time.Duration) -> bool {
	deadline := time.tick_add(time.tick_now(), timeout)
	for sync.atomic_load(counter) < want && time.tick_since(deadline) < 0 {
		time.sleep(time.Millisecond)
	}
	return sync.atomic_load(counter) >= want
}

// spaces_check_counts compares per-connection window counts with the expected count of their space.
// It returns the first wrong global index, or -1, and the total deliveries.
spaces_check_counts :: proc(before_counts, after_counts: []int, expected: []int) -> (bad_global: int, deliveries: i64) {
	for g in 0 ..< SPACES_CONNS {
		got := after_counts[g] - before_counts[g]
		deliveries += i64(got)
		if bad_global == 0 && got != expected[g / SPACES_MEMBERS] {
			bad_global = g + 1
		}
	}
	return bad_global, deliveries
}

// spaces_fill_heap writes the heap measures of one block into a round result.
spaces_fill_heap :: proc(res: ^Spaces_Result, per_member_heap, per_member_rss, per_empty_heap, per_empty_rss: f64) {
	res.heap_per_member = per_member_heap
	res.rss_per_member = per_member_rss
	res.heap_per_empty = per_empty_heap
	res.rss_per_empty = per_empty_rss
}

// spaces_finish_ticks ends a ticks round: it stops the sends, waits for the moves, settles, and checks the counts.
spaces_finish_ticks :: proc(setup: ^Spaces_Setup, set: ^Raw_Client_Set, ticks_before, ticks_after: []u64, expected, before_counts, after_counts: []int, moves_before: int, done_ok: bool, detail_in: string) -> (string, i64, i64, bool, bool) {
	text := detail_in
	deliveries: i64 = 0
	expected_sum: i64 = 0
	moves_done := true
	settle_ok := true
	sync.atomic_store(&setup.app.state.send_on, 0)
	if done_ok {
		moves_done = spaces_wait_count(&setup.app.state.moves, moves_before + SPACES_CONNS * SPACES_MOVE_ROUNDS, 5 * time.Second)
		settle_ok = raw_clients_settle(set, 5 * time.Second)
		if settle_ok && !raw_clients_copy_messages(set, after_counts) {
			settle_ok = false
		}
		if settle_ok && !spaces_read_ticks(&setup.app, ticks_after) {
			text = "cannot read the tick counts after the round"
		}
	}
	if done_ok && settle_ok && text == "" {
		range_bad := false
		for s in 0 ..< SPACES_COUNT {
			diff := int(ticks_after[s] - ticks_before[s])
			expected[s] = diff
			expected_sum += i64(diff) * SPACES_MEMBERS
			if diff < 90 || diff > 110 {
				range_bad = true
			}
		}
		bad_global := -1
		bad_global, deliveries = spaces_check_counts(before_counts, after_counts, expected)
		switch {
		case range_bad:
			text = "a space sent far from 100 ticks in the window"
		case bad_global > 0:
			text = fmt.tprintf("connection %d got a wrong number of tick messages", bad_global - 1)
		case deliveries != expected_sum:
			text = "delivered tick messages differ from the sent tick counts"
		}
	}
	return text, deliveries, expected_sum, moves_done, settle_ok
}

// run_spaces_round runs one quiet or ticks round and checks its truth.
run_spaces_round :: proc(setup: ^Spaces_Setup, set: ^Raw_Client_Set, frame: []u8, ticks_on: bool) -> Spaces_Result {
	res: Spaces_Result
	var_name := "ticks" if ticks_on else "quiet"
	detail := ""
	ticks_before: []u64
	ticks_after: []u64
	expected: []int
	before_counts: []int
	after_counts: []int
	if ticks_on {
		ticks_before = make([]u64, SPACES_COUNT)
		ticks_after = make([]u64, SPACES_COUNT)
		expected = make([]int, SPACES_COUNT)
		before_counts = make([]int, SPACES_CONNS)
		after_counts = make([]int, SPACES_CONNS)
		raw_clients_set_round(set, SPACES_TICKS, frame, SPACES_MOVE_ROUNDS, time.Second, 0, 1)
		if !spaces_read_ticks(&setup.app, ticks_before) || !raw_clients_copy_messages(set, before_counts) {
			detail = "cannot read the tick counts before the round"
		}
	} else {
		raw_clients_set_round(set, 0, nil, 0, 0, 5000, 1)
	}
	raw_clients_set_expect(set, nil, SPACES_PLAYERS_SUB)
	sync.atomic_store(&setup.app.state.broadcast_moves, 0)
	moves_before := sync.atomic_load(&setup.app.state.moves)
	bad_before := sync.atomic_load(&setup.app.state.bad_sends)
	before := raw_clients_snapshot(set)
	proc0 := process_cpu_seconds()
	main0 := thread_cpu_seconds()
	t0 := time.tick_now()
	sync.atomic_store(&setup.app.state.send_on, 1 if ticks_on else 0)
	raw_clients_go(set)
	done_ok := raw_clients_wait_done(set)
	moves_done := true
	settle_ok := true
	deliveries: i64 = 0
	expected_sum: i64 = 0
	if ticks_on {
		detail, deliveries, expected_sum, moves_done, settle_ok = spaces_finish_ticks(setup, set, ticks_before, ticks_after, expected, before_counts, after_counts, moves_before, done_ok, detail)
	}
	after := raw_clients_snapshot(set)
	t1 := time.tick_now()
	proc1 := process_cpu_seconds()
	main1 := thread_cpu_seconds()
	switch {
	case detail != "":
	case !done_ok:
		detail = "the client threads did not finish the round"
	case raw_clients_round_bad(set):
		detail = "a client thread timed out or a send failed"
	case !moves_done:
		detail = "the server did not handle every move"
	case !settle_ok:
		detail = "client counters never settled after the round"
	case ticks_on && after.bad != before.bad:
		detail = "frames that are not players frames arrived"
	case ticks_on && after.missed != before.missed:
		detail = "a missed notice arrived"
	case ticks_on && after.closed != before.closed:
		detail = "a connection closed during the round"
	case !ticks_on && after.messages != before.messages:
		detail = "a quiet round delivered a message"
	case sync.atomic_load(&setup.app.state.bad_sends) != bad_before:
		detail = "a tick send failed on the server"
	case !ticks_on && sync.atomic_load(&setup.app.state.moves) != moves_before:
		detail = "a move was handled in a quiet round"
	}
	if detail != "" {
		delete(ticks_before)
		delete(ticks_after)
		delete(expected)
		delete(before_counts)
		delete(after_counts)
		spaces_block_fail(setup, set, fmt.tprintf("%s round: %s (delivered %d, expected %d)", var_name, detail, deliveries, expected_sum))
	}
	delete(ticks_before)
	delete(ticks_after)
	delete(expected)
	delete(before_counts)
	delete(after_counts)
	elapsed := time.duration_seconds(time.tick_diff(t0, t1))
	client_cpu := raw_clients_client_cpu(set)
	server_cpu := max(proc1 - proc0 - (main1 - main0) - client_cpu, 0)
	res.pct_core = server_cpu / elapsed * 100 if elapsed > 0 else 0
	res.deliveries_s = f64(deliveries) / elapsed if elapsed > 0 else 0
	res.us_per_delivery = server_cpu / f64(deliveries) * 1.0e6 if deliveries > 0 else 0
	res.latest_gap_ms = time.duration_seconds(raw_clients_max_gap(set)) * 1000
	return res
}

// spaces_empty_measure opens one member per space, closes them, and measures the retained empty spaces.
// It returns heap and resident bytes per empty space against the baseline.
spaces_empty_measure :: proc(setup: ^Spaces_Setup, base_heap, base_rss: int) -> (per_heap: f64, per_rss: f64, ok: bool) {
	opens_before := sync.atomic_load(&setup.app.state.opens)
	cfg := Raw_Client_Cfg{port = setup.rs.port, path_prefix = "/game/", path_stride = 1, total = SPACES_COUNT, shards = 4}
	set, sok := raw_clients_start(cfg)
	if !sok {
		return 0, 0, false
	}
	if !raw_clients_wait_ready(set) || raw_clients_snapshot(set).opened != SPACES_COUNT {
		raw_clients_stop(set)
		return 0, 0, false
	}
	if !spaces_wait_count(&setup.app.state.opens, opens_before + SPACES_COUNT, 10 * time.Second) {
		raw_clients_stop(set)
		return 0, 0, false
	}
	leaves_before := sync.atomic_load(&setup.app.state.leaves)
	raw_clients_stop(set)
	if !spaces_wait_count(&setup.app.state.leaves, leaves_before + SPACES_COUNT, 10 * time.Second) {
		return 0, 0, false
	}
	heap_now, rss_now, settled := spaces_heap_settled(setup)
	if !settled {
		return 0, 0, false
	}
	return f64(heap_now - base_heap) / SPACES_COUNT, f64(rss_now - base_rss) / SPACES_COUNT, true
}

// run_spaces_block runs one server block: heap measures, then the rounds of its variants.
run_spaces_block :: proc(loops: int, with_quiet: bool, quiet_out: ^[3]Spaces_Result, ticks_out: ^[3]Spaces_Result) {
	setup: Spaces_Setup
	if !spaces_server_start(&setup, loops) {
		bench_fail("spaces", fmt.tprintf("loops=%d: server start failed", loops))
	}
	base_heap, base_rss, base_ok := spaces_heap_settled(&setup)
	if !base_ok {
		spaces_block_fail(&setup, nil, fmt.tprintf("loops=%d: heap never settled at the baseline", loops))
	}
	per_empty_heap, per_empty_rss, empty_ok := spaces_empty_measure(&setup, base_heap, base_rss)
	if !empty_ok {
		spaces_block_fail(&setup, nil, fmt.tprintf("loops=%d: cannot measure the empty spaces", loops))
	}
	empty_heap_abs := base_heap + int(per_empty_heap * SPACES_COUNT)
	empty_rss_abs := base_rss + int(per_empty_rss * SPACES_COUNT)
	cfg := Raw_Client_Cfg{port = setup.rs.port, path_prefix = "/game/", path_stride = SPACES_MEMBERS, total = SPACES_CONNS, shards = 4, send_every = SPACES_CONNS}
	set, sok := raw_clients_start(cfg)
	if !sok {
		spaces_block_fail(&setup, nil, fmt.tprintf("loops=%d: cannot start the client threads", loops))
	}
	opens_before := sync.atomic_load(&setup.app.state.opens)
	joined := false
	if raw_clients_wait_ready(set) && raw_clients_snapshot(set).opened == SPACES_CONNS {
		joined = spaces_wait_count(&setup.app.state.opens, opens_before + SPACES_CONNS, 20 * time.Second)
	}
	if !joined {
		spaces_block_fail(&setup, set, fmt.tprintf("loops=%d: not all members joined", loops))
	}
	full_heap, full_rss, full_ok := spaces_heap_settled(&setup)
	if !full_ok {
		spaces_block_fail(&setup, set, fmt.tprintf("loops=%d: heap never settled with all members in", loops))
	}
	per_member_heap := f64(full_heap - empty_heap_abs) / SPACES_CONNS
	per_member_rss := f64(full_rss - empty_rss_abs) / SPACES_CONNS
	frame, fok := make_client_frame(1, transmute([]u8)string(SPACES_MOVE_PAYLOAD), context.allocator)
	if !fok {
		spaces_block_fail(&setup, set, fmt.tprintf("loops=%d: cannot build the move frame", loops))
	}
	for round in 0 ..< 3 {
		if with_quiet {
			quiet_out[round] = run_spaces_round(&setup, set, frame, false)
			spaces_fill_heap(&quiet_out[round], per_member_heap, per_member_rss, per_empty_heap, per_empty_rss)
		}
		ticks_out[round] = run_spaces_round(&setup, set, frame, true)
		spaces_fill_heap(&ticks_out[round], per_member_heap, per_member_rss, per_empty_heap, per_empty_rss)
	}
	delete(frame, context.allocator)
	raw_clients_stop(set)
	spaces_server_stop(&setup)
}

// spaces_median_row prints one variant row of the table.
spaces_median_row :: proc(name: string, r: ^[3]Spaces_Result) {
	fmt.printfln("%-12s %9.2f %13.4f %13.0f %14.1f %15.1f %15.1f %16.1f %16.1f", name,
		median3(r[0].pct_core, r[1].pct_core, r[2].pct_core),
		median3(r[0].us_per_delivery, r[1].us_per_delivery, r[2].us_per_delivery),
		median3(r[0].deliveries_s, r[1].deliveries_s, r[2].deliveries_s),
		median3(r[0].latest_gap_ms, r[1].latest_gap_ms, r[2].latest_gap_ms),
		median3(r[0].heap_per_member, r[1].heap_per_member, r[2].heap_per_member),
		median3(r[0].rss_per_member, r[1].rss_per_member, r[2].rss_per_member),
		median3(r[0].heap_per_empty, r[1].heap_per_empty, r[2].heap_per_empty),
		median3(r[0].rss_per_empty, r[1].rss_per_empty, r[2].rss_per_empty))
}

// spaces_moves_check_counts compares per-connection move counts with the expected count.
// It returns the first wrong global index, or -1, and the total deliveries.
spaces_moves_check_counts :: proc(before_counts, after_counts: []int) -> (bad_global: int, deliveries: i64) {
	for g in 0 ..< SPACES_MOVES_CONNS {
		got := after_counts[g] - before_counts[g]
		deliveries += i64(got)
		if bad_global == 0 && got != SPACES_MOVES_EXPECTED {
			bad_global = g + 1
		}
	}
	return bad_global, deliveries
}

// run_spaces_moves_round runs one moves round on the 200-space server and checks its truth.
run_spaces_moves_round :: proc(setup: ^Spaces_Setup, set: ^Raw_Client_Set, frame: []u8) -> Spaces_Result {
	res: Spaces_Result
	detail := ""
	before_counts := make([]int, SPACES_MOVES_CONNS)
	after_counts := make([]int, SPACES_MOVES_CONNS)
	defer delete(before_counts)
	defer delete(after_counts)
	raw_clients_set_round(set, SPACES_MOVES_EXPECTED, frame, SPACES_MOVES_BURSTS, 200 * time.Millisecond, 0, SPACES_MOVES_BURST)
	raw_clients_set_expect(set, nil, SPACES_MOVE_SUB)
	sync.atomic_store(&setup.app.state.send_on, 0)
	moves_before := sync.atomic_load(&setup.app.state.moves)
	bad_before := sync.atomic_load(&setup.app.state.bad_sends)
	if !raw_clients_copy_messages(set, before_counts) {
		detail = "cannot read the move counts before the round"
	}
	before := raw_clients_snapshot(set)
	proc0 := process_cpu_seconds()
	main0 := thread_cpu_seconds()
	t0 := time.tick_now()
	sync.atomic_store(&setup.app.state.broadcast_moves, 1)
	raw_clients_go(set)
	done_ok := raw_clients_wait_done(set)
	moves_done := spaces_wait_count(&setup.app.state.moves, moves_before + SPACES_MOVES_CONNS * SPACES_MOVES_PER_MEMBER, 10 * time.Second)
	sync.atomic_store(&setup.app.state.broadcast_moves, 0)
	settle_ok := true
	deliveries: i64 = 0
	if done_ok && moves_done {
		settle_ok = raw_clients_settle(set, 5 * time.Second)
		if settle_ok && !raw_clients_copy_messages(set, after_counts) {
			settle_ok = false
		}
		if settle_ok {
			bad_global := -1
			bad_global, deliveries = spaces_moves_check_counts(before_counts, after_counts)
			if bad_global > 0 {
				detail = fmt.tprintf("connection %d got a wrong number of move messages", bad_global - 1)
			}
		}
	}
	after := raw_clients_snapshot(set)
	t1 := time.tick_now()
	proc1 := process_cpu_seconds()
	main1 := thread_cpu_seconds()
	elapsed := time.duration_seconds(time.tick_diff(t0, t1))
	switch {
	case detail != "":
	case !done_ok:
		detail = "the client threads did not finish the round"
	case raw_clients_round_bad(set):
		detail = fmt.tprintf("a client thread timed out (%d shards) or a send failed after %.1fs", raw_clients_timeout_count(set), elapsed)
	case !moves_done:
		detail = "the server did not handle every move"
	case !settle_ok:
		detail = "client counters never settled after the round"
	case after.bad != before.bad:
		detail = "frames that are not move frames arrived"
	case after.missed != before.missed:
		detail = "a missed notice arrived"
	case after.closed != before.closed:
		detail = "a connection closed during the round"
	case sync.atomic_load(&setup.app.state.bad_sends) != bad_before:
		detail = "a move broadcast failed on the server"
	}
	if detail != "" {
		spaces_block_fail(setup, set, fmt.tprintf("moves round: %s (delivered %d, expected %d)", detail, deliveries, SPACES_MOVES_CONNS * SPACES_MOVES_EXPECTED))
	}
	client_cpu := raw_clients_client_cpu(set)
	server_cpu := max(proc1 - proc0 - (main1 - main0) - client_cpu, 0)
	res.pct_core = server_cpu / elapsed * 100 if elapsed > 0 else 0
	res.deliveries_s = f64(deliveries) / elapsed if elapsed > 0 else 0
	res.us_per_delivery = server_cpu / f64(deliveries) * 1.0e6 if deliveries > 0 else 0
	res.latest_gap_ms = time.duration_seconds(raw_clients_max_gap(set)) * 1000
	return res
}

// run_spaces_moves_block runs the moves server block: 200 spaces, 8 members, 4 loops, 3 rounds.
run_spaces_moves_block :: proc(moves_out: ^[3]Spaces_Result) {
	setup: Spaces_Setup
	if !spaces_server_start(&setup, 4) {
		bench_fail("spaces", "moves: server start failed")
	}
	cfg := Raw_Client_Cfg{port = setup.rs.port, path_prefix = "/game/", path_stride = SPACES_MEMBERS, total = SPACES_MOVES_CONNS, shards = 4, send_every = SPACES_MOVES_CONNS}
	set, sok := raw_clients_start(cfg)
	if !sok {
		spaces_block_fail(&setup, nil, "moves: cannot start the client threads")
	}
	opens_before := sync.atomic_load(&setup.app.state.opens)
	joined := false
	if raw_clients_wait_ready(set) && raw_clients_snapshot(set).opened == SPACES_MOVES_CONNS {
		joined = spaces_wait_count(&setup.app.state.opens, opens_before + SPACES_MOVES_CONNS, 20 * time.Second)
	}
	if !joined {
		spaces_block_fail(&setup, set, "moves: not all members joined")
	}
	frame, fok := make_client_frame(1, transmute([]u8)string(SPACES_MOVE_PAYLOAD), context.allocator)
	if !fok {
		spaces_block_fail(&setup, set, "moves: cannot build the move frame")
	}
	for round in 0 ..< 3 {
		moves_out[round] = run_spaces_moves_round(&setup, set, frame)
	}
	delete(frame, context.allocator)
	raw_clients_stop(set)
	spaces_server_stop(&setup)
}

// spaces_moves_row prints the moves variant row of the table.
spaces_moves_row :: proc(r: ^[3]Spaces_Result) {
	fmt.printfln("%-12s %9.2f %13.4f %13.0f %14.1f", "moves",
		median3(r[0].pct_core, r[1].pct_core, r[2].pct_core),
		median3(r[0].us_per_delivery, r[1].us_per_delivery, r[2].us_per_delivery),
		median3(r[0].deliveries_s, r[1].deliveries_s, r[2].deliveries_s),
		median3(r[0].latest_gap_ms, r[1].latest_gap_ms, r[2].latest_gap_ms))
}

// run_spaces_case runs the 4-loop block in turns, then the 1-loop block, and prints the table.
run_spaces_case :: proc() {
	require_fd_limit("spaces", SPACES_CONNS + 1024)
	quiet_res: [3]Spaces_Result
	ticks_res: [3]Spaces_Result
	one_res: [3]Spaces_Result
	moves_res: [3]Spaces_Result
	run_spaces_block(4, true, &quiet_res, &ticks_res)
	run_spaces_block(1, false, nil, &one_res)
	run_spaces_moves_block(&moves_res)
	fmt.println("spaces: 1000 spaces, 8 members, 20 ticks/s, median of 3 rounds of the same server")
	fmt.println("variant        pct_core   us/delivery   deliveries/s   latest_gap_ms   heap/member   rss/member   heap/empty_space   rss/empty_space")
	spaces_median_row("quiet", &quiet_res)
	spaces_median_row("ticks", &ticks_res)
	spaces_median_row("ticks-1loop", &one_res)
	spaces_moves_row(&moves_res)
	fmt.println("quiet ticks send nothing, so its deliveries and per-delivery values are 0")
	fmt.println("moves: 200 spaces, 8 members, 4 loops, 20 moves/s/member in bursts of 4, no tick sends")
}
