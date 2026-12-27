package realtime

import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// rt_race_topic_name builds the race topic name of an index into buf and returns it.
rt_race_topic_name :: proc(buf: []u8, index: int) -> string {
	copy(buf, transmute([]u8)string("race/"))
	digits, _ := strconv.write_int(buf[5:], i64(index), 10)
	return string(buf[:5 + len(digits)])
}

// rt_sweep_open joins the race topic of the connection id, or none for the join-all client.
rt_sweep_open :: proc(ws: ^ono.Ws(Rt_State)) {
	id, _ := ono.ws_param(ws, "id")
	st_bump(ws.app, .Opens)
	if id == "all" {
		return
	}
	n, ok := ono.ws_param_i64(ws, "id")
	if !ok || n < 0 {
		return
	}
	buf: [32]u8
	_ = join(ws, rt_race_topic_name(buf[:], int(n) / 4))
}

@(test)
test_realtime_topic_pattern_on_mounted_app :: proc(t: ^testing.T) {
	outer := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&outer)
	inner := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&inner)
	outer.state.app = &outer
	inner.state.app = &inner
	topic(&inner, "prices/*", Topic{history = 10})
	events(&inner, "/live/:id", Events(Rt_State) {
		on = {on("join", rt_on_join_topic), on("move", rt_on_move)},
		close = rt_close_default,
	})
	testing.expect(t, ono.mount(&outer, "/blog", &inner), "mount inner")
	testing.expectf(t, ono.app_error(&outer) == "", "unexpected problem: %s", ono.app_error(&outer))
	rs, err := ono.start(&outer, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&outer))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/blog/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_join_send(t, &c, "prices/A", "")
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	testing.expect(t, publish(&outer, "prices/A", "tick", Rt_Note{text = "root"}), "publish through root")
	first := rt_next_text(t, &c)
	seq, sok := rt_field_u64(first, "seq")
	testing.expectf(t, sok && seq > 0 && seq < 9007199254740992, "root publish carries a sequence: %q", first)
	testing.expect(t, publish(&inner, "prices/A", "tick", Rt_Note{text = "inner"}), "publish through inner")
	second := rt_next_text(t, &c)
	seq2, sok2 := rt_field_u64(second, "seq")
	testing.expectf(t, sok2 && seq2 == seq + 1, "inner publish follows in sequence: %q", second)
}

@(test)
test_realtime_topic_mounted_pattern_twice_is_startup_error :: proc(t: ^testing.T) {
	outer := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&outer)
	inner := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&inner)
	outer.state.app = &outer
	inner.state.app = &inner
	topic(&outer, "prices/*", Topic{history = 1})
	topic(&inner, "prices/*", Topic{history = 1})
	events(&inner, "/live/:id", Events(Rt_State) {
		on = {on("join", rt_on_join_topic)},
		close = rt_close_default,
	})
	testing.expect(t, ono.mount(&outer, "/blog", &inner), "mount inner")
	rs, err := ono.start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err != .None, "duplicate mounted pattern refused at startup")
	testing.expectf(t, len(ono.app_error(&outer)) > 0, "startup error noted: %s", ono.app_error(&outer))
	if err == .None {
		ono.stop(&rs)
	}
}

@(test)
test_realtime_topic_numbers_after_app_restart :: proc(t: ^testing.T) {
	app1 := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app1)
	rs1, ok1 := rt_topic_begin(t, &app1, Topic{history = 10}, "prices/*", ono.Ws_Options{}, 1)
	if !ok1 {
		return
	}
	before1 := rt_topic_newest(t, rs1.port, "prices/A")
	testing.expect(t, publish(&app1, "prices/A", "tick", Rt_Note{text = "m1"}), "first app publish")
	testing.expect(t, publish(&app1, "prices/A", "tick", Rt_Note{text = "m2"}), "first app second publish")
	old_last := rt_topic_newest(t, rs1.port, "prices/A")
	testing.expect_value(t, old_last, before1 + 2)
	ono.stop(&rs1)
	app2 := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app2)
	rs2, ok2 := rt_topic_begin(t, &app2, Topic{history = 10}, "prices/*", ono.Ws_Options{}, 1)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	before2 := rt_topic_newest(t, rs2.port, "prices/A")
	testing.expectf(t, before2 > old_last, "restarted numbers %d start above old %d", before2, old_last)
	testing.expect(t, publish(&app2, "prices/A", "tick", Rt_Note{text = "m3"}), "second app publish")
	c, cok := rt_open(t, rs2.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(old_last)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_reset_seq(t, &c, "prices/A", before2 + 1)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"gap"}}`)
	testing.expect(t, publish(&app2, "prices/A", "tick", Rt_Note{text = "m4"}), "second app live publish")
	rt_expect_tick_seq(t, &c, "prices/A", before2 + 2, `{"text":"m4"}`)
}

@(test)
test_realtime_topic_swept_while_other_loop_closes :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	app.state.app = &app
	topic(&app, "race/*", Topic{history = 10, keep_seconds = 1})
	events(&app, "/live/:id", Events(Rt_State) {
		on = {on("join", rt_on_join_topic)},
		open = rt_sweep_open,
		close = rt_close_default,
	})
	testing.expectf(t, ono.app_error(&app) == "", "unexpected problem: %s", ono.app_error(&app))
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	clients := make([]Rt_Cli, 80)
	defer delete(clients)
	opened := 0
	for opened < 80 {
		id_text := rt_u64_text(u64(opened))
		path := strings.concatenate({"/live/", id_text})
		delete(id_text)
		c, cok := rt_open(t, rs.port, path)
		delete(path)
		if !cok {
			break
		}
		clients[opened] = c
		opened += 1
	}
	testing.expect_value(t, opened, 80)
	st_wait(t, &app.state, .Opens, 80)
	buf: [32]u8
	for k in 0 ..< 20 {
		for i in k * 4 ..< k * 4 + 4 {
			rt_close_cli(&clients[i])
		}
		_ = publish(&app, rt_race_topic_name(buf[:], k), "tick", Rt_Note{text = "during"})
	}
	deadline := time.tick_now()
	for st_count(&app.state, .Closes) < 80 && time.tick_since(deadline) < 10 * time.Second {
		time.sleep(5 * time.Millisecond)
	}
	testing.expectf(t, st_count(&app.state, .Closes) >= 80, "every client close was processed")
	time.sleep(1300 * time.Millisecond)
	all1, aok1 := rt_open(t, rs.port, "/live/all")
	if !aok1 {
		return
	}
	for k in 0 ..< 20 {
		name := rt_race_topic_name(buf[:], k)
		rt_join_send(t, &all1, name, "")
		rt_expect_text(t, &all1, `{"event":"joined","data":{"result":"joined"}}`)
	}
	seqs2: [20]u64
	for k in 0 ..< 20 {
		name := rt_race_topic_name(buf[:], k)
		testing.expect(t, publish(&app, name, "tick", Rt_Note{text = "second"}), "publish after expiry")
		text := rt_next_text(t, &all1)
		seq, sok := rt_field_u64(text, "seq")
		testing.expect(t, sok && seq < 9007199254740992, "second sequence usable")
		seqs2[k] = seq
	}
	rt_close_cli(&all1)
	time.sleep(5500 * time.Millisecond)
	all2, aok2 := rt_open(t, rs.port, "/live/all")
	defer rt_close_cli(&all2)
	if !aok2 {
		return
	}
	for k in 0 ..< 20 {
		name := rt_race_topic_name(buf[:], k)
		rt_join_send(t, &all2, name, "")
		rt_expect_text(t, &all2, `{"event":"joined","data":{"result":"joined"}}`)
	}
	for k in 0 ..< 20 {
		name := rt_race_topic_name(buf[:], k)
		testing.expect(t, publish(&app, name, "tick", Rt_Note{text = "third"}), "publish after sweep window")
		text := rt_next_text(t, &all2)
		seq, sok := rt_field_u64(text, "seq")
		testing.expectf(t, sok && seq > seqs2[k], "sequence grows after sweep window: %d after %d", seq, seqs2[k])
	}
}
