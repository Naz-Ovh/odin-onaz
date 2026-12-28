package realtime

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// Sp_Call_Data is one space_call of the threading test.
Sp_Call_Data :: struct {
	st:     ^Sp_State,
	idx:    i32,
	runs:   i32,
	posted: i32,
}

// Sp_Call_Worker drives space_call from one thread of the threading test.
Sp_Call_Worker :: struct {
	app:     ^ono.App(Sp_State),
	path:    string,
	results: []Sp_Call_Data,
	start:   int,
}

// sp_on_shout sends one message to every member, for the closing-send test.
sp_on_shout :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Move) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	_ = m
	_ = space_send_all(sp, "shouted", Sp_Moved{seq = v.seq})
}

// sp_probe_close reads up to a few frames for a close frame without failing on timeout.
sp_probe_close :: proc(c: ^Rt_Cli) -> (code: int, got: bool) {
	for steps in 0 ..< 8 {
		_ = steps
		opcode, payload, ok := rt_read_frame(c)
		if !ok {
			return -1, false
		}
		if opcode == 8 {
			if len(payload) < 2 {
				return 1005, true
			}
			return int(payload[0]) << 8 | int(payload[1]), true
		}
	}
	return -1, false
}

// sp_read_until_close reads frames until a close frame and returns its code, or -1 on timeout.
sp_read_until_close :: proc(t: ^testing.T, c: ^Rt_Cli) -> int {
	for steps in 0 ..< 800 {
		_ = steps
		opcode, payload, ok := rt_read_frame(c)
		testing.expect(t, ok, "a frame arrives before the close")
		if !ok {
			return -1
		}
		if opcode == 8 {
			if len(payload) < 2 {
				return 1005
			}
			return int(payload[0]) << 8 | int(payload[1])
		}
	}
	testing.expect(t, false, "no close frame arrived")
	return -1
}

// sp_open_sized opens one client socket with the given receive buffer, never below 64 KiB.
sp_open_sized :: proc(t: ^testing.T, port: int, path: string, recv_bytes: int) -> (c: Rt_Cli, ok: bool) {
	c, ok = rt_dial(t, port)
	if !ok {
		return c, false
	}
	if recv_bytes >= 64 * 1024 {
		if err := net.set_option(c.sock, .Receive_Buffer_Size, recv_bytes); err != nil {
			testing.expectf(t, false, "receive buffer failed: %v", err)
		}
	}
	req := strings.concatenate({
		"GET ", path, " HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n",
		"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
	})
	sent := rt_send_all(&c, transmute([]u8)req)
	delete(req)
	testing.expect(t, sent, "upgrade request sent")
	for len(c.inbuf) < 4 || !strings.contains(string(c.inbuf[:]), "\r\n\r\n") {
		if !rt_fill(&c) {
			testing.expect(t, false, "no upgrade answer")
			rt_close_cli(&c)
			return c, false
		}
	}
	end := strings.index(string(c.inbuf[:]), "\r\n\r\n") + 4
	head := string(c.inbuf[:end])
	testing.expectf(t, strings.has_prefix(head, "HTTP/1.1 101 "), "no 101: %q", head)
	rt_consume(&c, end)
	return c, true
}

// sp_wait_flag waits until a plain test flag reads true, with a bounded wait.
sp_wait_stops :: proc(t: ^testing.T, st: ^Sp_State, want: int) {
	deadline := time.tick_now()
	for sp_count(st, 3) < want && time.tick_since(deadline) < 10*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expectf(t, sp_count(st, 3) >= want, "stops reached %d of %d", sp_count(st, 3), want)
}

@(test)
test_space_kick_end_and_tick_kick :: proc(t: ^testing.T) {
	// A kick inside a move handler closes only that member, after the handler.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
		cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout)}
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		a, aok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&a)
		b, bok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&b)
		if !aok || !bok {
			return
		}
		sp_wait_count(t, &app.state, 1, 2)
		app.state.kick_on_move = true
		sp_send_move(t, &a, 1)
		sp_expect_moved(t, &a, 1)
		testing.expect_value(t, sp_read_until_close(t, &a), 1008)
		sp_wait_count(t, &app.state, 2, 1)
		app.state.kick_on_move = false
		sp_send_move(t, &b, 1)
		sp_expect_moved(t, &b, 1)
	}
	// An end inside a move handler closes everybody, then stop runs once.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := sp_cfg_default()
		cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		a, aok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&a)
		b, bok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&b)
		if !aok || !bok {
			return
		}
		sp_wait_count(t, &app.state, 1, 2)
		app.state.end_on_move = true
		sp_send_move(t, &a, 1)
		sp_expect_moved(t, &a, 1)
		testing.expect_value(t, sp_read_until_close(t, &a), 1001)
		testing.expect_value(t, sp_read_until_close(t, &b), 1001)
		sp_wait_count(t, &app.state, 3, 1)
		testing.expect_value(t, sp_count(&app.state, 3), 1)
	}
	// A kick inside a tick callback closes the first member.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
		cfg.tick = sp_tick_cb
		cfg.tick_ms = 20
		app.state.tick_kick = true
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		a, aok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&a)
		b, bok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&b)
		if !aok || !bok {
			return
		}
		sp_wait_count(t, &app.state, 1, 2)
		_ = net.set_option(a.sock, .Receive_Timeout, 800 * time.Millisecond)
		_ = net.set_option(b.sock, .Receive_Timeout, 800 * time.Millisecond)
		code_a, got_a := sp_probe_close(&a)
		code_b, got_b := sp_probe_close(&b)
		testing.expectf(t, (got_a && code_a == 1008 && !got_b) || (got_b && code_b == 1008 && !got_a),
			"tick kick codes %d (%v) and %d (%v)", code_a, got_a, code_b, got_b)
		survivor := &a
		if got_a {
			survivor = &b
		}
		_ = net.set_option(survivor.sock, .Receive_Timeout, 15 * time.Second)
		sp_send_move(t, survivor, 1)
		sp_expect_moved(t, survivor, 1)
		sync.mutex_lock(&app.state.mu)
		bad := app.state.bad_overlap
		sync.mutex_unlock(&app.state.mu)
		testing.expect(t, !bad, "callbacks overlapped at the tick kick")
	}
}

@(test)
test_space_send_all_past_a_closed_member :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout)}
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/game/1")
	if !aok || !bok {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)
	rt_close_cli(&b)
	time.sleep(100 * time.Millisecond)
	rt_send_text(t, &a, `{"event":"shout","data":{"seq":7}}`)
	got := rt_next_text(t, &a)
	testing.expect_value(t, got, `{"event":"shouted","data":{"seq":7}}`)
	sp_send_move(t, &a, 1)
	sp_expect_moved(t, &a, 1)
	sp_wait_count(t, &app.state, 2, 1)
}

@(test)
test_space_join_at_the_end_moment :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.idle_seconds = 1
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for round in 0 ..< 24 {
		path := sp_path("/game/", 100 + round)
		defer delete(path)
		stops_before := sp_count(&app.state, 3)
		a, aok := rt_open(t, rs.port, path)
		if !aok {
			return
		}
		app.state.end_on_move = true
		sp_send_move(t, &a, 1)
		b, bok := rt_open(t, rs.port, path)
		if !bok {
			rt_close_cli(&a)
			return
		}
		_ = net.set_option(b.sock, .Receive_Timeout, 600 * time.Millisecond)
		opcode, payload, got := rt_read_frame(&b)
		app.state.end_on_move = false
		if got && opcode == 8 {
			code := 1005
			if len(payload) >= 2 {
				code = int(payload[0]) << 8 | int(payload[1])
			}
			testing.expectf(t, code == 1001 || code == 1008 || code == 1013, "round %d close code %d", round, code)
		} else {
			// B joined a live space (new or not yet ended): it must work or be closed cleanly.
			_ = net.set_option(b.sock, .Receive_Timeout, 15 * time.Second)
			sp_send_move(t, &b, 1)
			op2, _, got2 := rt_read_frame(&b)
			testing.expectf(t, got2 && (op2 == 1 || op2 == 8), "round %d late join answers or closes", round)
		}
		rt_close_cli(&a)
		rt_close_cli(&b)
		sp_wait_stops(t, &app.state, stops_before + 1)
	}
}

@(test)
test_space_slow_close_and_drop :: proc(t: ^testing.T) {
	// Close rule: a member that stops reading is closed with 1013.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
		cfg.slow = .Close
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 64 * 1024}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		c, cok := sp_open_sized(t, rs.port, "/game/1", 64*1024)
		defer rt_close_cli(&c)
		if !cok {
			return
		}
		sp_wait_count(t, &app.state, 1, 1)
		rt_send_text(t, &c, `{"event":"flood","data":{"n":3000,"size":32768}}`)
		// Do not read for a while, so the pipe stays full while the server floods.
		time.sleep(2 * time.Second)
		testing.expect_value(t, sp_read_until_close(t, &c), 1013)
	}
	// Drop rule: waiting messages are skipped, later ones arrive again.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
		cfg.slow = .Drop
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 64 * 1024}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		c, cok := sp_open_sized(t, rs.port, "/game/1", 64*1024)
		defer rt_close_cli(&c)
		if !cok {
			return
		}
		sp_wait_count(t, &app.state, 1, 1)
		rt_send_text(t, &c, `{"event":"flood","data":{"n":300,"size":32768}}`)
		time.sleep(600 * time.Millisecond)
		sp_send_move(t, &c, 1)
		big := 0
		marker := false
		for steps in 0 ..< 600 {
			_ = steps
			opcode, payload, read_ok := rt_read_frame(&c)
			testing.expect(t, read_ok, "a frame arrives in the drop test")
			if !read_ok {
				break
			}
			testing.expect_value(t, opcode, 1)
			text := string(payload)
			if strings.contains(text, `"event":"big"`) {
				big += 1
			}
			if strings.contains(text, `"event":"moved"`) {
				marker = true
				break
			}
		}
		testing.expect(t, marker, "the marker after the drop arrived")
		testing.expectf(t, big < 300, "big frames kept: %d of 300", big)
	}
}

// sp_call_run counts one space_call run.
sp_call_run :: proc(sp: ^Live_Space(Sp_State, Sp_Game), data: rawptr) {
	cd := cast(^Sp_Call_Data)data
	_ = sync.atomic_add(&cd.runs, 1)
	sync.mutex_lock(&cd.st.mu)
	cd.st.call_runs += 1
	cd.st.call_sum += int(cd.idx)
	if sp == nil {
		cd.st.call_nil += 1
	}
	sync.mutex_unlock(&cd.st.mu)
}

// sp_call_worker calls space_call many times from one thread over its own segment.
sp_call_worker :: proc(data: rawptr) {
	w := cast(^Sp_Call_Worker)data
	for i in 0 ..< len(w.results) {
		ok := space_call(w.app, w.path, sp_call_run, rawptr(&w.results[i]))
		if ok {
			w.results[i].posted = 1
		}
	}
}

@(test)
test_space_call_from_threads_while_spaces_come_and_go :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 4)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/game/5")
	defer rt_close_cli(&a)
	if !aok {
		return
	}
	sp_wait_count(t, &app.state, 1, 1)
	per_thread := 150
	total := per_thread * 4
	results := make([]Sp_Call_Data, total)
	defer delete(results)
	workers: [4]Sp_Call_Worker
	threads: [4]^thread.Thread
	for wi in 0 ..< 4 {
		for i in 0 ..< per_thread {
			results[wi * per_thread + i] = Sp_Call_Data{st = &app.state, idx = i32(wi * per_thread + i + 1)}
		}
		workers[wi] = Sp_Call_Worker{app = &app, path = "/game/5", results = results[wi * per_thread:(wi + 1) * per_thread], start = wi * per_thread}
		threads[wi] = thread.create_and_start_with_data(rawptr(&workers[wi]), sp_call_worker)
	}
	time.sleep(60 * time.Millisecond)
	app.state.end_on_move = true
	sp_send_move(t, &a, 1)
	sp_expect_moved(t, &a, 1)
	for wi in 0 ..< 4 {
		thread.join(threads[wi])
		thread.destroy(threads[wi])
	}
	posted := 0
	for r in results {
		if r.posted != 0 {
			posted += 1
		}
	}
	deadline := time.tick_now()
	for {
		sync.mutex_lock(&app.state.mu)
		runs := app.state.call_runs
		sync.mutex_unlock(&app.state.mu)
		if runs >= posted || time.tick_since(deadline) >= 10*time.Second {
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	sync.mutex_lock(&app.state.mu)
	runs := app.state.call_runs
	sync.mutex_unlock(&app.state.mu)
	testing.expect_value(t, runs, posted)
	for r, i in results {
		want: i32 = 1 if r.posted != 0 else 0
		testing.expectf(t, r.runs == want, "call %d ran %d times, posted %d", i, r.runs, r.posted)
	}
	// After the end, a call is refused without running.
	sp_wait_count(t, &app.state, 3, 1)
	before := Sp_Call_Data{st = &app.state, idx = 9999}
	testing.expect(t, !space_call(&app, "/game/5", sp_call_run, rawptr(&before)), "call after the end refused")
	testing.expect_value(t, before.runs, i32(0))
}

@(test)
test_space_server_stop_runs_each_stop :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 4)
	if !ok {
		return
	}
	clis: [50]Rt_Cli
	opened := 0
	for i in 0 ..< 50 {
		path := sp_path("/game/", i)
		c, cok := rt_open(t, rs.port, path)
		delete(path)
		if !cok {
			break
		}
		clis[i] = c
		opened += 1
	}
	testing.expect_value(t, opened, 50)
	sp_wait_count(t, &app.state, 1, 50)
	ono.stop(&rs)
	testing.expect_value(t, sp_count(&app.state, 3), 50)
	for i in 0 ..< opened {
		rt_close_cli(&clis[i])
	}
}
