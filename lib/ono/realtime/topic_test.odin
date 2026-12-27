package realtime

import "core:net"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// Rt_Join_In is the join and leave request of the topic tests.
Rt_Join_In :: struct {
	topic: string,
	since: string,
}

// Rt_Joined is the acknowledgement of the topic tests.
Rt_Joined :: struct {
	result: string,
}

// Rt_Price is the keyed payload of the slow reader tests.
Rt_Price :: struct {
	v:   i64,
	pad: string,
}

// rt_join_result_name names one join outcome for a test acknowledgement.
rt_join_result_name :: proc(r: Join_Result) -> string {
	switch r {
	case .Joined:
		return "joined"
	case .Joined_Gap:
		return "gap"
	case .Full:
		return "full"
	case .Invalid:
		return "invalid"
	case .Closed:
		return "closed"
	case .Unavailable:
		return "unavailable"
	}
	return "unavailable"
}

// rt_on_join_topic joins the connection to one topic and acknowledges the outcome.
rt_on_join_topic :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Join_In) {
	since: Maybe(u64)
	if len(v.since) > 0 {
		n, ok := strconv.parse_u64_of_base(v.since, 10)
		if ok {
			since = n
		} else {
			since = max(u64)
		}
	}
	result := join(ws, v.topic, since)
	_ = emit(ws, "joined", Rt_Joined{result = rt_join_result_name(result)})
}

// rt_on_leave_topic leaves one topic and acknowledges whether it was a member.
rt_on_leave_topic :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Join_In) {
	ok := leave(ws, v.topic)
	name := "no"
	if ok {
		name = "yes"
	}
	_ = emit(ws, "left", Rt_Joined{result = name})
}

// rt_topic_begin registers cfg on app, starts it and returns the running server.
rt_topic_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Rt_State),
	cfg: Topic,
	pattern: string,
	opts: ono.Ws_Options,
	loops: int,
) -> (rs: ono.Running_Server(Rt_State), ok: bool) {
	app.state.app = app
	topic(app, pattern, cfg)
	events(app, "/live/:id", Events(Rt_State) {
		on = {on("join", rt_on_join_topic), on("leave", rt_on_leave_topic), on("move", rt_on_move)},
		close = rt_close_default,
	})
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

// rt_join_send sends one join request with a decimal since text.
rt_join_send :: proc(t: ^testing.T, c: ^Rt_Cli, name: string, since: string) {
	sent := strings.concatenate({`{"event":"join","data":{"topic":"`, name, `","since":"`, since, `"}}`})
	defer delete(sent)
	rt_send_text(t, c, sent)
}

// rt_leave_send sends one leave request.
rt_leave_send :: proc(t: ^testing.T, c: ^Rt_Cli, name: string) {
	sent := strings.concatenate({`{"event":"leave","data":{"topic":"`, name, `","since":""}}`})
	defer delete(sent)
	rt_send_text(t, c, sent)
}

// rt_field_u64 reads one unsigned field of a flat test frame.
rt_field_u64 :: proc(text: string, field: string) -> (u64, bool) {
	key := strings.concatenate({`"`, field, `":`})
	defer delete(key)
	idx := strings.index(text, key)
	if idx < 0 {
		return 0, false
	}
	rest := text[idx + len(key):]
	end := 0
	for end < len(rest) && rest[end] >= '0' && rest[end] <= '9' {
		end += 1
	}
	if end == 0 {
		return 0, false
	}
	return strconv.parse_u64_of_base(rest[:end], 10)
}

// rt_field_i64 reads one signed field of a flat test frame.
rt_field_i64 :: proc(text: string, field: string) -> (i64, bool) {
	n, ok := rt_field_u64(text, field)
	if ok {
		return i64(n), true
	}
	neg_key := strings.concatenate({`"`, field, `":-`})
	defer delete(neg_key)
	idx := strings.index(text, neg_key)
	if idx < 0 {
		return 0, false
	}
	rest := text[idx + len(neg_key):]
	end := 0
	for end < len(rest) && rest[end] >= '0' && rest[end] <= '9' {
		end += 1
	}
	if end == 0 {
		return 0, false
	}
	m, mok := strconv.parse_i64_of_base(rest[:end], 10)
	return -m, mok
}

// rt_u64_text formats one number as decimal text. The caller deletes it.
rt_u64_text :: proc(n: u64) -> string {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	_ = strings.write_u64(&b, n)
	return strings.clone(strings.to_string(b))
}

// rt_topic_newest joins from the far future and returns the newest sequence of the topic from the reset frame.
rt_topic_newest :: proc(t: ^testing.T, port: int, topic: string) -> u64 {
	c, cok := rt_open(t, port, "/live/1")
	if !cok {
		return 0
	}
	defer rt_close_cli(&c)
	rt_join_send(t, &c, topic, "18446744073709551615")
	text := rt_next_text(t, &c)
	seq, sok := rt_field_u64(text, "seq")
	testing.expectf(t, sok && seq < 9007199254740992, "newest sequence %d is usable", seq)
	return seq
}

// rt_expect_tick_seq reads one tick frame and compares it with a dynamic sequence.
rt_expect_tick_seq :: proc(t: ^testing.T, c: ^Rt_Cli, topic: string, seq: u64, data_json: string) {
	seq_text := rt_u64_text(seq)
	defer delete(seq_text)
	want := strings.concatenate({`{"event":"tick","topic":"`, topic, `","seq":`, seq_text, `,"data":`, data_json, `}`})
	defer delete(want)
	rt_expect_text(t, c, want)
}

// rt_expect_reset_seq reads one reset frame and compares it with a dynamic sequence.
rt_expect_reset_seq :: proc(t: ^testing.T, c: ^Rt_Cli, topic: string, seq: u64) {
	seq_text := rt_u64_text(seq)
	defer delete(seq_text)
	want := strings.concatenate({`{"event":"reset","topic":"`, topic, `","seq":`, seq_text, `}`})
	defer delete(want)
	rt_expect_text(t, c, want)
}

// rt_expect_none reads with a short timeout and expects no frame.
rt_expect_none :: proc(t: ^testing.T, c: ^Rt_Cli) {
	_ = net.set_option(c.sock, .Receive_Timeout, 300 * time.Millisecond)
	_, _, got := rt_read_frame(c)
	_ = net.set_option(c.sock, .Receive_Timeout, 15 * time.Second)
	testing.expect(t, !got, "no frame expected")
}

@(test)
test_realtime_topic_history_replay_and_live :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 100}, "prices/*", ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "prices/A") + 1
	first_texts := [3]string{"m1", "m2", "m3"}
	for text in first_texts {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = text}), "publish kept")
	}
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(base)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_tick_seq(t, &c, "prices/A", base + 1, `{"text":"m2"}`)
	rt_expect_tick_seq(t, &c, "prices/A", base + 2, `{"text":"m3"}`)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	// Joining again is idempotent and replays nothing.
	since_text = rt_u64_text(base)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m4"}), "live publish")
	rt_expect_tick_seq(t, &c, "prices/A", base + 3, `{"text":"m4"}`)
	rt_leave_send(t, &c, "prices/A")
	rt_expect_text(t, &c, `{"event":"left","data":{"result":"yes"}}`)
	rt_leave_send(t, &c, "prices/A")
	rt_expect_text(t, &c, `{"event":"left","data":{"result":"no"}}`)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m5"}), "publish after leave")
	rt_expect_none(t, &c)
}

@(test)
test_realtime_topic_gap_reset_and_wrong_since :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 3}, "prices/*", ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "prices/A") + 1
	for i in 1 ..= 6 {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Ack{count = i32(i)}), "publish kept")
	}
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(base + 1)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_reset_seq(t, &c, "prices/A", base + 5)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"gap"}}`)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Ack{count = 7}), "live after gap")
	rt_expect_tick_seq(t, &c, "prices/A", base + 6, `{"count":7}`)
	c2, cok2 := rt_open(t, rs.port, "/live/2")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	rt_join_send(t, &c2, "prices/A", "18446744073709551615")
	rt_expect_reset_seq(t, &c2, "prices/A", base + 6)
	rt_expect_text(t, &c2, `{"event":"joined","data":{"result":"gap"}}`)
	c3, cok3 := rt_open(t, rs.port, "/live/3")
	defer rt_close_cli(&c3)
	if !cok3 {
		return
	}
	since_text = rt_u64_text(base + 6)
	rt_join_send(t, &c3, "prices/A", since_text)
	delete(since_text)
	rt_expect_text(t, &c3, `{"event":"joined","data":{"result":"joined"}}`)
}

@(test)
test_realtime_topic_history_byte_limit :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 100, history_bytes = 180}, "b/*", ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "b/x") + 1
	pad, perr := strings.repeat("a", 80)
	testing.expect(t, perr == nil, "pad made")
	defer delete(pad)
	for _ in 0 ..< 4 {
		testing.expect(t, publish(&app, "b/x", "tick", Rt_Note{text = pad}), "publish kept")
	}
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(base)
	rt_join_send(t, &c, "b/x", since_text)
	delete(since_text)
	rt_expect_reset_seq(t, &c, "b/x", base + 3)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"gap"}}`)
}

@(test)
test_realtime_topic_history_age_limit :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 100, history_seconds = 1, keep_seconds = 60}, "prices/*", ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "prices/A") + 1
	for i in 1 ..= 3 {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Ack{count = i32(i)}), "publish kept")
	}
	time.sleep(1150 * time.Millisecond)
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(base)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_reset_seq(t, &c, "prices/A", base + 2)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"gap"}}`)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Ack{count = 4}), "live after age gap")
	rt_expect_tick_seq(t, &c, "prices/A", base + 3, `{"count":4}`)
}

@(test)
test_realtime_topic_epoch_after_restart :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 100, history_seconds = 1}, "prices/*", ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	before := rt_topic_newest(t, rs.port, "prices/A")
	base := before + 1
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m1"}), "first kept")
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m2"}), "second kept")
	c, cok := rt_open(t, rs.port, "/live/1")
	if !cok {
		return
	}
	since_text := rt_u64_text(before)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_tick_seq(t, &c, "prices/A", base, `{"text":"m1"}`)
	rt_expect_tick_seq(t, &c, "prices/A", base + 1, `{"text":"m2"}`)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	rt_leave_send(t, &c, "prices/A")
	rt_expect_text(t, &c, `{"event":"left","data":{"result":"yes"}}`)
	rt_close_cli(&c)
	time.sleep(1150 * time.Millisecond)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m3"}), "restart publish")
	restarted := rt_topic_newest(t, rs.port, "prices/A")
	testing.expectf(t, restarted > base + 1 && restarted < 9007199254740992, "restarted number %d above old %d", restarted, base + 1)
	c2, cok2 := rt_open(t, rs.port, "/live/2")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	since_text = rt_u64_text(base + 1)
	rt_join_send(t, &c2, "prices/A", since_text)
	delete(since_text)
	rt_expect_reset_seq(t, &c2, "prices/A", restarted)
	rt_expect_text(t, &c2, `{"event":"joined","data":{"result":"gap"}}`)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m4"}), "live after restart")
	rt_expect_tick_seq(t, &c2, "prices/A", restarted + 1, `{"text":"m4"}`)
}

@(test)
test_realtime_topic_plain_fallback :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_begin(t, &app, Events(Rt_State) {
		on = {on("join", rt_on_join_topic), on("leave", rt_on_leave_topic)},
		close = rt_close_default,
	}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_join_send(t, &c, "plain", "")
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	testing.expect(t, publish(&app, "plain", "note", Rt_Note{text = "hi"}), "plain publish")
	rt_expect_text(t, &c, `{"event":"note","data":{"text":"hi"}}`)
	rt_leave_send(t, &c, "plain")
	rt_expect_text(t, &c, `{"event":"left","data":{"result":"yes"}}`)
	testing.expect(t, publish(&app, "plain", "note", Rt_Note{text = "bye"}), "plain publish after leave")
	rt_expect_none(t, &c)
}

@(test)
test_realtime_topic_pattern_precedence :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	app.state.app = &app
	topic(&app, "p/*", Topic{history = 0})
	topic(&app, "prices/*", Topic{history = 10})
	topic(&app, "prices/special", Topic{history = 0})
	events(&app, "/live/:id", Events(Rt_State) {
		on = {on("join", rt_on_join_topic)},
		close = rt_close_default,
	})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	base_a := rt_topic_newest(t, rs.port, "prices/A") + 1
	base_s := rt_topic_newest(t, rs.port, "prices/special") + 1
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m1"}), "wildcard publish")
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m2"}), "wildcard publish")
	testing.expect(t, publish(&app, "prices/special", "tick", Rt_Note{text = "s1"}), "exact publish")
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(base_a)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_tick_seq(t, &c, "prices/A", base_a + 1, `{"text":"m2"}`)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	since_text = rt_u64_text(base_s - 1)
	rt_join_send(t, &c, "prices/special", since_text)
	delete(since_text)
	rt_expect_reset_seq(t, &c, "prices/special", base_s)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"gap"}}`)
}

@(test)
test_realtime_topic_limits :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 10, max_topics = 1, max_members = 1}, "lim/*", ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	testing.expect(t, publish(&app, "lim/a", "tick", Rt_Note{text = "m1"}), "first topic")
	testing.expectf(t, !publish(&app, "lim/b", "tick", Rt_Note{text = "m2"}), "second topic refused")
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_join_send(t, &c, "lim/a", "")
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	c2, cok2 := rt_open(t, rs.port, "/live/2")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	rt_join_send(t, &c2, "lim/a", "")
	rt_expect_text(t, &c2, `{"event":"joined","data":{"result":"full"}}`)
	rt_join_send(t, &c2, "lim/b", "")
	rt_expect_text(t, &c2, `{"event":"joined","data":{"result":"full"}}`)
}

@(test)
test_realtime_topic_startup_errors :: proc(t: ^testing.T) {
	bad_patterns := [8]string{"", "*", "prices*", "prices/**", "/*", "a/*/*", "a b/*", `a"b/*`}
	for pattern in bad_patterns {
		app := ono.app_init(Rt_State, Rt_State{})
		topic(&app, pattern, Topic{history = 1})
		testing.expectf(t, len(ono.app_error(&app)) > 0, "bad pattern %q noted", pattern)
		ono.app_destroy(&app)
	}
	bad_cfgs := [?]Topic {
		{history = -1},
		{history_bytes = -1},
		{history_seconds = -1},
		{max_topics = -1},
		{max_members = -1},
		{keep_seconds = -1},
		{slow = Slow(9)},
		{history = 2_000_000},
	}
	for cfg in bad_cfgs {
		app := ono.app_init(Rt_State, Rt_State{})
		topic(&app, "prices/*", cfg)
		testing.expect(t, len(ono.app_error(&app)) > 0, "bad setting noted")
		ono.app_destroy(&app)
	}
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		topic(&app, "prices/*", Topic{history = 1})
		topic(&app, "prices/*", Topic{history = 2})
		testing.expect(t, len(ono.app_error(&app)) > 0, "duplicate pattern noted")
	}
	{
		app := ono.app_init(Rt_State, Rt_State{})
		defer ono.app_destroy(&app)
		topic(&app, "prices/*", Topic{history = 1, slow = .Newest})
		testing.expect_value(t, ono.app_error(&app), "")
	}
}
