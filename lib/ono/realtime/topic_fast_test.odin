package realtime

import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// rt_burst_join_open joins the burst topic on open and counts the open.
rt_burst_join_open :: proc(ws: ^ono.Ws(Rt_State)) {
	_ = join(ws, "burst/A")
	st_bump(ws.app, .Opens)
}

// rt_on_burst10 publishes ten ticks from inside one handler call on the loop thread.
rt_on_burst10 :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Move) {
	_ = m
	if ws.app.app == nil {
		return
	}
	pad, perr := strings.repeat("x", 120)
	if perr != nil {
		return
	}
	defer delete(pad)
	for i in 0 ..< 10 {
		_ = publish(ws.app.app, "burst/A", "tick", Rt_Price{v = i64(i), pad = pad})
	}
}

// rt_on_burst_drop publishes one large burst with no keys from one handler call.
rt_on_burst_drop :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Move) {
	_ = m
	if ws.app.app == nil {
		return
	}
	pad, perr := strings.repeat("x", 8192)
	if perr != nil {
		return
	}
	defer delete(pad)
	for i in 0 ..< 2000 {
		_ = publish(ws.app.app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad})
	}
}

// rt_on_burst_newest publishes one large keyed burst from one handler call.
rt_on_burst_newest :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Move) {
	_ = m
	if ws.app.app == nil {
		return
	}
	pad, perr := strings.repeat("x", 8192)
	if perr != nil {
		return
	}
	defer delete(pad)
	keys := [3]string{"AAA", "BBB", "CCC"}
	for i in 0 ..< 2000 {
		_ = publish(ws.app.app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad}, keys[i % 3])
	}
}

// rt_mid_begin registers one slow rule and a burst handler and starts the route on one loop.
rt_mid_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Rt_State),
	slow: Slow,
	burst: proc(ws: ^ono.Ws(Rt_State), v: Rt_Move),
) -> (rs: ono.Running_Server(Rt_State), ok: bool) {
	app.state.app = app
	topic(app, "prices/*", Topic{history = 0, slow = slow})
	events(app, "/live/:id", Events(Rt_State) {
		on = {on("move", rt_on_move), on("burst", burst)},
		open = rt_open_slowfast,
		close = rt_close_default,
	}, ono.Ws_Options{max_waiting = 2048})
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

@(test)
test_realtime_topic_burst_one_write :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	app.state.app = &app
	topic(&app, "burst/*", Topic{history = 0})
	events(&app, "/live/:id", Events(Rt_State) {
		on = {on("burst", rt_on_burst10)},
		open = rt_burst_join_open,
		close = rt_close_default,
	})
	testing.expectf(t, ono.app_error(&app) == "", "unexpected problem: %s", ono.app_error(&app))
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	st_wait(t, &app.state, .Opens, 1)
	rt_send_text(t, &c, `{"event":"burst","data":{"dx":0,"dy":0}}`)
	_ = net.set_option(c.sock, .Receive_Timeout, 10 * time.Second)
	buf: [16384]u8
	n, rerr := net.recv_tcp(c.sock, buf[:])
	testing.expectf(t, rerr == nil && n > 0, "burst chunk received: %v", rerr)
	chunk := buf[:n]
	count := 0
	first_seq: u64
	prev: u64
	off := 0
	for off < len(chunk) {
		if len(chunk) - off < 2 {
			break
		}
		b1 := chunk[off + 1]
		length := int(b1 & 0x7f)
		header := 2
		if length == 126 {
			if len(chunk) - off < 4 {
				break
			}
			length = int(chunk[off + 2]) << 8 | int(chunk[off + 3])
			header = 4
		} else if length == 127 {
			if len(chunk) - off < 10 {
				break
			}
			length = 0
			for i in 0 ..< 8 {
				length = length << 8 | int(chunk[off + 2 + i])
			}
			header = 10
		}
		if length < 0 || off + header + length > len(chunk) {
			break
		}
		payload := string(chunk[off + header:off + header + length])
		seq, sok := rt_field_u64(payload, "seq")
		v, vok := rt_field_i64(payload, "v")
		testing.expect(t, sok && vok, "burst frame carries fields")
		if count == 0 {
			first_seq = seq
			testing.expectf(t, seq < 9007199254740992, "burst sequence %d is usable", seq)
		} else {
			testing.expect_value(t, seq, prev + 1)
		}
		testing.expect_value(t, v, i64(count))
		prev = seq
		count += 1
		off += header + length
	}
	testing.expect_value(t, count, 10)
	testing.expect_value(t, off, len(chunk))
	testing.expect_value(t, first_seq > 0, true)
}

@(test)
test_realtime_topic_mid_burst_drop_missed_exact :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_mid_begin(t, &app, .Drop, rt_on_burst_drop)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	trig, tok := rt_open(t, rs.port, "/live/trig")
	defer rt_close_cli(&trig)
	if !sok || !tok {
		return
	}
	st_wait(t, &app.state, .Opens, 2)
	rt_send_text(t, &trig, `{"event":"burst","data":{"dx":0,"dy":0}}`)
	_ = net.set_option(slow.sock, .Receive_Timeout, 15 * time.Second)
	prev: u64
	base_set := false
	last_want: u64
	missed_total: u64
	received := 0
	for !base_set || prev < last_want {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"missed"`) {
			mcount, mok := rt_field_u64(text, "count")
			mseq, mok2 := rt_field_u64(text, "seq")
			testing.expect(t, mok && mok2 && mseq > prev && mcount == mseq - prev, "missed covers the exact dropped range")
			missed_total += mcount
			prev = mseq
			continue
		}
		seq, sok2 := rt_field_u64(text, "seq")
		testing.expect(t, sok2, "tick carries a sequence")
		if !base_set {
			base_set = true
			last_want = seq + 1999
			prev = seq - 1
			testing.expectf(t, seq < 9007199254740992 && seq > 0, "burst sequence %d is usable", seq)
		}
		testing.expect_value(t, seq, prev + 1)
		prev = seq
		received += 1
	}
	testing.expect_value(t, prev, last_want)
	testing.expectf(t, missed_total > 0, "the burst overtook the slow member")
	testing.expect_value(t, received + int(missed_total), 2000)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = 9999}), "live after burst")
	for {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"missed"`) {
			continue
		}
		seq, _ := rt_field_u64(text, "seq")
		v, _ := rt_field_i64(text, "v")
		testing.expect_value(t, seq, last_want + 1)
		testing.expect_value(t, v, i64(9999))
		break
	}
}

@(test)
test_realtime_topic_mid_burst_newest_order :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_mid_begin(t, &app, .Newest, rt_on_burst_newest)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	trig, tok := rt_open(t, rs.port, "/live/trig")
	defer rt_close_cli(&trig)
	if !sok || !tok {
		return
	}
	st_wait(t, &app.state, .Opens, 2)
	rt_send_text(t, &trig, `{"event":"burst","data":{"dx":0,"dy":0}}`)
	_ = net.set_option(slow.sock, .Receive_Timeout, 15 * time.Second)
	values := make([dynamic]i64, 0, 512)
	defer delete(values)
	for len(values) == 0 || values[len(values) - 1] != 1999 {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"missed"`) {
			continue
		}
		v, vok := rt_field_i64(text, "v")
		testing.expect(t, vok, "tick carries a value")
		if vok {
			if _, aerr := append(&values, v); aerr != nil {
				break
			}
		}
		if len(values) > 2500 {
			break
		}
	}
	n := len(values)
	testing.expectf(t, n >= 4 && n < 2000, "some newest messages were coalesced, got %d frames", n)
	if n >= 4 {
		testing.expect_value(t, values[n - 3], i64(1997))
		testing.expect_value(t, values[n - 2], i64(1998))
		testing.expect_value(t, values[n - 1], i64(1999))
		for i in 0 ..< n - 3 {
			testing.expect_value(t, values[i], i64(i))
		}
	}
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = 9999}, "AAA"), "live after burst")
	for {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"missed"`) {
			continue
		}
		v, _ := rt_field_i64(text, "v")
		testing.expect_value(t, v, i64(9999))
		break
	}
}

// rt_on_burst_fast_ramp publishes 100 frames of about 600 bytes from one handler call.
rt_on_burst_fast_ramp :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Move) {
	_ = m
	if ws.app.app == nil {
		return
	}
	pad, perr := strings.repeat("x", 512)
	if perr != nil {
		return
	}
	defer delete(pad)
	for i in 0 ..< 100 {
		_ = publish(ws.app.app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad})
	}
}

// rt_fast_ramp_begin registers the Drop rule with a 2 KiB waiting limit and starts one loop.
rt_fast_ramp_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Rt_State),
) -> (rs: ono.Running_Server(Rt_State), ok: bool) {
	app.state.app = app
	topic(app, "prices/*", Topic{history = 0, slow = .Drop})
	events(app, "/live/:id", Events(Rt_State) {
		on = {on("move", rt_on_move), on("burst", rt_on_burst_fast_ramp)},
		open = rt_open_slowfast,
		close = rt_close_default,
	}, ono.Ws_Options{max_waiting = 2048})
	// The fast member has room for a whole burst, also when its reader thread starts late.
	events(app, "/live/fast", Events(Rt_State) {
		on = {on("move", rt_on_move), on("burst", rt_on_burst_fast_ramp)},
		open = rt_open_slowfast,
		close = rt_close_default,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

@(test)
test_realtime_topic_fast_ramp_switch_exact_drop :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_fast_ramp_begin(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	fast, fok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&fast)
	if !sok || !fok {
		return
	}
	st_wait(t, &app.state, .Opens, 2)
	st_state: Rt_Slow_State
	st_state.cli = fast
	st_state.cli_ready = true
	rt_slow_start_reader(&st_state, &fast)
	defer rt_slow_stop_reader(&st_state)
	pad := rt_pad_text(512)
	defer delete(pad)
	for i in 0 ..< 3 {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad}), "warm publish")
	}
	if !rt_slow_wait_count(t, &st_state, 3) {
		return
	}
	trig, tok := rt_open(t, rs.port, "/live/trig")
	defer rt_close_cli(&trig)
	if !tok {
		return
	}
	for chunk in 0 ..< 200 {
		rt_send_text(t, &trig, `{"event":"burst","data":{"dx":0,"dy":0}}`)
		if !rt_slow_wait_count(t, &st_state, 3 + (chunk + 1) * 100) {
			return
		}
	}
	_ = net.set_option(slow.sock, .Receive_Timeout, 15 * time.Second)
	prev: u64
	base_set := false
	last_want: u64
	missed_total: u64
	received := 0
	for !base_set || prev < last_want {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"missed"`) {
			mcount, mok := rt_field_u64(text, "count")
			mseq, mok2 := rt_field_u64(text, "seq")
			testing.expect(t, mok && mok2 && mseq > prev && mcount == mseq - prev, "missed covers the exact dropped range")
			missed_total += mcount
			prev = mseq
			continue
		}
		seq, sok2 := rt_field_u64(text, "seq")
		testing.expect(t, sok2, "tick carries a sequence")
		if !base_set {
			base_set = true
			last_want = seq + 20002
			prev = seq - 1
		}
		testing.expect_value(t, seq, prev + 1)
		prev = seq
		received += 1
	}
	testing.expect_value(t, prev, last_want)
	testing.expectf(t, missed_total > 0, "the burst overtook the slow member")
	testing.expect_value(t, received + int(missed_total), 20003)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = 9999}), "live after burst")
	for {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"missed"`) {
			continue
		}
		seq, _ := rt_field_u64(text, "seq")
		testing.expect_value(t, seq, last_want + 1)
		break
	}
	if !rt_slow_wait_count(t, &st_state, 20004) {
		return
	}
	rt_slow_stop_reader(&st_state)
	testing.expectf(t, !st_state.bad, "fast reader saw a gap")
	testing.expect_value(t, rt_slow_count(&st_state), 20004)
}
