package realtime

import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono"

// bg_on_last sends one message to everybody, then kicks the sender.
bg_on_last :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Move) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	_ = m
	_ = space_send_all(sp, "last", Sp_Moved{seq = v.seq})
	_ = space_kick(sp, m, 1008, "done")
}

// bg_on_bye sends one message to everybody, then ends the space.
bg_on_bye :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Move) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	_ = m
	_ = space_send_all(sp, "bye", Sp_Moved{seq = v.seq})
	_ = space_end(sp)
}

// bg_cfg builds the configuration of the bug tests; set on at the call site.
bg_cfg :: proc() -> Space(Sp_State, Sp_Game) {
	cfg := sp_cfg_default()
	cfg.idle_seconds = 60
	return cfg
}

@(test)
test_space_no_message_sent_before_the_join :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := bg_cfg()
	cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout), space_on("last", bg_on_last), space_on("bye", bg_on_bye)}
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 4)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&a)
	if !aok {
		return
	}
	sp_wait_count(t, &app.state, 1, 1)
	rt_send_text(t, &a, `{"event":"shout","data":{"seq":1}}`)
	rt_expect_text(t, &a, `{"event":"shouted","data":{"seq":1}}`)
	b, bok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&b)
	if !bok {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)
	rt_send_text(t, &a, `{"event":"shout","data":{"seq":2}}`)
	// The first frame of the new member is the second shout, never the first.
	rt_expect_text(t, &b, `{"event":"shouted","data":{"seq":2}}`)
}

@(test)
test_space_last_message_then_kick_and_end :: proc(t: ^testing.T) {
	// Kick: the message sent just before the kick still reaches the kicked member.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := bg_cfg()
		cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout), space_on("last", bg_on_last), space_on("bye", bg_on_bye)}
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 4)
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
		rt_send_text(t, &a, `{"event":"last","data":{"seq":9}}`)
		rt_expect_text(t, &a, `{"event":"last","data":{"seq":9}}`)
		testing.expect_value(t, sp_read_until_close(t, &a), 1008)
		rt_expect_text(t, &b, `{"event":"last","data":{"seq":9}}`)
	}
	// End: the message sent just before the end still reaches everybody.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := bg_cfg()
		cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout), space_on("last", bg_on_last), space_on("bye", bg_on_bye)}
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 4)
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
		rt_send_text(t, &a, `{"event":"bye","data":{"seq":3}}`)
		rt_expect_text(t, &a, `{"event":"bye","data":{"seq":3}}`)
		testing.expect_value(t, sp_read_until_close(t, &a), 1001)
		rt_expect_text(t, &b, `{"event":"bye","data":{"seq":3}}`)
		testing.expect_value(t, sp_read_until_close(t, &b), 1001)
		sp_wait_count(t, &app.state, 3, 1)
	}
}

// bg_enter_close sends and closes the connection when the path id asks for it.
bg_enter_close :: proc(ws: ^ono.Ws(Sp_State)) -> bool {
	id, ok := ono.ws_param(ws, "id")
	if ok && id == "bad" {
		_ = ono.ws_send(ws, "hello from enter")
		ono.ws_close(ws, 1008, "enter closed")
	}
	return true
}

@(test)
test_space_enter_closing_the_connection :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := bg_cfg()
	cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout), space_on("last", bg_on_last), space_on("bye", bg_on_bye)}
	cfg.enter = bg_enter_close
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	bad, badok := rt_open(t, rs.port, "/game/bad")
	defer rt_close_cli(&bad)
	if !badok {
		return
	}
	rt_expect_text(t, &bad, "hello from enter")
	testing.expect_value(t, rt_expect_close(t, &bad), 1008)
	// The server is unharmed: a normal member still joins and moves.
	good, goodok := rt_open(t, rs.port, "/game/good")
	defer rt_close_cli(&good)
	if !goodok {
		return
	}
	sp_wait_count(t, &app.state, 1, 1)
	sp_send_move(t, &good, 1)
	sp_expect_moved(t, &good, 1)
}

@(test)
test_space_call_runs_when_the_server_stops :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := bg_cfg()
	cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout), space_on("last", bg_on_last), space_on("bye", bg_on_bye)}
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	a, aok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&a)
	if !aok {
		ono.stop(&rs)
		return
	}
	sp_wait_count(t, &app.state, 1, 1)
	data := Sp_Call_Data{st = &app.state, idx = 77}
	testing.expect(t, space_call(&app, "/game/1", sp_call_run, rawptr(&data)), "call queued")
	ono.stop(&rs)
	testing.expect_value(t, sync.atomic_load(&data.runs), i32(1))
}

// bg_close_probe records the closed view of the leaving member and probes send and kick on it.
bg_close_probe :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game)) {
	st := sp_st(sp)
	ws_nil := m.ws == nil
	sent := space_send(sp, m, "moved", Sp_Moved{seq = 1})
	kicked := space_kick(sp, m, 1008, "gone")
	sync.mutex_lock(&st.mu)
	st.probe_ws_nil = ws_nil
	st.probe_send = sent
	st.probe_kick = kicked
	st.probe_done = true
	sync.mutex_unlock(&st.mu)
}

@(test)
test_space_closed_member_view_is_nil_and_inert :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := bg_cfg()
	cfg.on = {space_on("move", sp_on_move), space_on("shout", sp_on_shout), space_on("last", bg_on_last), space_on("bye", bg_on_bye)}
	cfg.close = bg_close_probe
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 4)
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
	u_client_close_now(&a)
	deadline := time.tick_now()
	for time.tick_since(deadline) < 10*time.Second {
		sync.mutex_lock(&app.state.mu)
		done := app.state.probe_done
		sync.mutex_unlock(&app.state.mu)
		if done {
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	sync.mutex_lock(&app.state.mu)
	ws_nil := app.state.probe_ws_nil
	done := app.state.probe_done
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, done, "the close probe ran")
	testing.expect(t, ws_nil, "the closed member has no ws view")
	// The other member is unaffected and still gets its acknowledgements.
	sp_send_move(t, &b, 1)
	sp_expect_moved(t, &b, 1)
}

// bg_tick_send counts the tick round (either in tick_rounds) and broadcasts one frame.
bg_tick_send :: proc(sp: ^Live_Space(Sp_State, Sp_Game), dt: time.Duration) {
	_ = dt
	st := sp_st(sp)
	sync.mutex_lock(&st.mu)
	st.tick_rounds += 1
	sync.mutex_unlock(&st.mu)
	_ = space_send_all(sp, "tick", Sp_Moved{seq = 1})
}


