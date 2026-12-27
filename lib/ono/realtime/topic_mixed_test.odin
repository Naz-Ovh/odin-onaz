package realtime

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// RT_MIXED_N is how many messages of each topic one mixed run publishes.
RT_MIXED_N :: 4000

// Rt_Mixed_State tracks the fast reader of the mixed topic tests.
Rt_Mixed_State :: struct {
	mu:     sync.Mutex,
	counts: [3]int, // Ruled prices, ruled quotes, plain.
	prev:   [2]u64,
	seen:   [2]bool,
	bad:    bool,
	stop:   bool,
	reader: ^thread.Thread,
	cli:    Rt_Cli,
}

// Rt_Mixed_Job carries one fast reader thread of the mixed topic tests.
Rt_Mixed_Job :: struct {
	st:  ^Rt_Mixed_State,
	cli: ^Rt_Cli,
}

// rt_mixed_topic_index names the topic of one wire frame: 0 prices, 1 quotes, -1 plain.
rt_mixed_topic_index :: proc(text: string) -> int {
	if strings.contains(text, `"topic":"prices/A"`) {
		return 0
	}
	if strings.contains(text, `"topic":"quotes/B"`) {
		return 1
	}
	return -1
}

// rt_mixed_open joins the slow and fast readers to both ruled topics and the plain topic.
rt_mixed_open :: proc(ws: ^ono.Ws(Rt_State)) {
	id, has_id := ono.ws_param(ws, "id") // The route of the fast member has no parameter.
	if !has_id || id == "slow" || id == "fast" {
		_ = join(ws, "prices/A")
		_ = join(ws, "quotes/B")
		_ = join(ws, "plain/X")
	}
	st_bump(ws.app, .Opens)
}

// rt_mixed_reader reads every frame until stopped, checking ruled sequences stay contiguous.
rt_mixed_reader :: proc(data: rawptr) {
	job := cast(^Rt_Mixed_Job)data
	st := job.st
	defer free(job, runtime.heap_allocator())
	for {
		sync.mutex_lock(&st.mu)
		stop := st.stop
		sync.mutex_unlock(&st.mu)
		if stop {
			return
		}
		_ = net.set_option(job.cli.sock, .Receive_Timeout, 200 * time.Millisecond)
		opcode, payload, ok := rt_read_frame(job.cli)
		if !ok {
			continue
		}
		if opcode != 1 {
			continue
		}
		text := string(payload)
		sync.mutex_lock(&st.mu)
		if strings.contains(text, `"event":"missed"`) {
			st.bad = true
		}
		idx := rt_mixed_topic_index(text)
		if idx >= 0 {
			seq, sok := rt_field_u64(text, "seq")
			if !sok || (st.seen[idx] && seq != st.prev[idx] + 1) {
				st.bad = true
			}
			if sok {
				st.prev[idx] = seq
				st.seen[idx] = true
			}
			st.counts[idx] += 1
		} else {
			st.counts[2] += 1
		}
		sync.mutex_unlock(&st.mu)
	}
}

// rt_mixed_start_reader starts the fast reader thread over cli.
rt_mixed_start_reader :: proc(st: ^Rt_Mixed_State, cli: ^Rt_Cli) {
	job := new(Rt_Mixed_Job, runtime.heap_allocator())
	job^ = Rt_Mixed_Job{st = st, cli = cli}
	st.reader = thread.create_and_start_with_data(rawptr(job), rt_mixed_reader)
}

// rt_mixed_stop_reader stops and joins the fast reader thread.
rt_mixed_stop_reader :: proc(st: ^Rt_Mixed_State) {
	sync.mutex_lock(&st.mu)
	st.stop = true
	sync.mutex_unlock(&st.mu)
	if st.reader != nil {
		thread.join(st.reader)
		thread.destroy(st.reader)
		st.reader = nil
	}
	_ = net.set_option(st.cli.sock, .Receive_Timeout, 15 * time.Second)
}

// rt_mixed_counts reads the fast reader counts.
rt_mixed_counts :: proc(st: ^Rt_Mixed_State) -> [3]int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.counts
}

// rt_mixed_wait_fast waits until the fast reader got every ruled message up to want and tells whether it did.
rt_mixed_wait_fast :: proc(t: ^testing.T, st: ^Rt_Mixed_State, want: int) -> bool {
	deadline := time.tick_now()
	for time.tick_since(deadline) < 15 * time.Second {
		counts := rt_mixed_counts(st)
		if counts[0] >= want && counts[1] >= want {
			return true
		}
		time.sleep(2 * time.Millisecond)
	}
	counts := rt_mixed_counts(st)
	return testing.expectf(t, false, "fast reader counts %v of %d ruled each", counts, want)
}

// rt_mixed_begin registers both ruled patterns and starts the mixed route on one loop.
rt_mixed_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Rt_State),
	slow: Slow,
) -> (rs: ono.Running_Server(Rt_State), ok: bool) {
	app.state.app = app
	topic(app, "prices/*", Topic{history = 0, slow = slow})
	topic(app, "quotes/*", Topic{history = 0, slow = slow})
	events(app, "/live/:id", Events(Rt_State) {
		on = {on("move", rt_on_move)},
		open = rt_mixed_open,
		close = rt_close_default,
	}, ono.Ws_Options{max_waiting = 2048})
	// The fast member has room for a whole burst: on a busy machine its reader thread may start late,
	// and with the tiny limit of the slow member it would lose messages too.
	events(app, "/live/fast", Events(Rt_State) {
		on = {on("move", rt_on_move)},
		open = rt_mixed_open,
		close = rt_close_default,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

// rt_mixed_publish_one publishes message i of one mixed round in rotating order.
rt_mixed_publish_one :: proc(app: ^ono.App(Rt_State), i: int, step: int, pad: string) {
	switch (i + step) % 3 {
	case 0:
		_ = publish(app, "plain/X", "tick", Rt_Price{v = i64(i), pad = pad})
	case 1:
		key := fmt.aprintf("a%05d", i)
		_ = publish(app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad}, key)
		delete(key)
	case 2:
		key := fmt.aprintf("b%05d", i)
		_ = publish(app, "quotes/B", "tick", Rt_Price{v = i64(i), pad = pad}, key)
		delete(key)
	}
}

// rt_mixed_run floods one slow reader with mixed bursts and checks exact ruled accounting.
rt_mixed_run :: proc(t: ^testing.T, slow: Slow) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_mixed_begin(t, &app, slow)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow_cli, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow_cli)
	fast_cli, fok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&fast_cli)
	if !sok || !fok {
		return
	}
	st_state: Rt_Mixed_State
	st_state.cli = fast_cli
	rt_mixed_start_reader(&st_state, &fast_cli)
	defer rt_mixed_stop_reader(&st_state)
	st_wait(t, &app.state, .Opens, 2)
	pad := rt_pad_text(1024)
	defer delete(pad)
	for base := 0; base < RT_MIXED_N; {
		next := min(base + 25, RT_MIXED_N)
		for i in base ..< next {
			for step in 0 ..< 3 {
				rt_mixed_publish_one(&app, i, step, pad)
			}
		}
		if !rt_mixed_wait_fast(t, &st_state, next) {
			return
		}
		base = next
	}
	sync.mutex_lock(&st_state.mu)
	fast_bad := st_state.bad
	sync.mutex_unlock(&st_state.mu)
	testing.expectf(t, !fast_bad, "fast reader saw a gap or a missed notice")
	delivered: [2]int
	missed: [2]int
	prev: [2]u64
	seen: [2]bool
	close_code := 0
	plain_seen := 0
	eof_retries := 0
	_ = net.set_option(slow_cli.sock, .Receive_Timeout, 3 * time.Second)
	break_reason := "cap"
	cap_frames := RT_MIXED_N * 4 + 1024
	for _ in 0 ..< cap_frames {
		if slow != .Close && delivered[0] + missed[0] >= RT_MIXED_N && delivered[1] + missed[1] >= RT_MIXED_N {
			break_reason = "accounted"
			break
		}
		opcode, payload, rok := rt_read_frame(&slow_cli)
		if !rok {
			eof_retries += 1
			if eof_retries > 40 {
				break_reason = "eof"
				break
			}
			time.sleep(50 * time.Millisecond)
			continue
		}
		eof_retries = 0
		if opcode == 8 {
			break_reason = "close"
			if len(payload) >= 2 {
				close_code = int(payload[0]) << 8 | int(payload[1])
			} else {
				close_code = 1005
			}
			break
		}
		if opcode != 1 {
			continue
		}
		text := string(payload)
		if strings.contains(text, `"event":"missed"`) {
			testing.expectf(t, slow != .Close, "close rule sends no missed notice")
			idx := rt_mixed_topic_index(text)
			mcount, mok := rt_field_u64(text, "count")
			mseq, mok2 := rt_field_u64(text, "seq")
			testing.expectf(t, idx >= 0 && mok && mok2, "missed notice names its topic")
			if idx >= 0 && mok && mok2 {
				if seen[idx] {
					testing.expectf(t, mseq > prev[idx] && mcount == mseq - prev[idx], "missed covers the exact dropped range")
				}
				missed[idx] += int(mcount)
				prev[idx] = mseq
				seen[idx] = true
			}
			continue
		}
		idx := rt_mixed_topic_index(text)
		if idx < 0 {
			plain_seen += 1
			continue
		}
		seq, seq_ok := rt_field_u64(text, "seq")
		testing.expectf(t, seq_ok, "ruled frame carries a sequence")
		if seq_ok {
			if seen[idx] {
				testing.expect_value(t, seq, prev[idx] + 1)
			}
			prev[idx] = seq
			seen[idx] = true
			delivered[idx] += 1
		}
	}
	fmt.printfln("mixed slow=%v delivered=%v missed=%v plain=%d close=%d break=%s", slow, delivered, missed, plain_seen, close_code, break_reason)
	if slow == .Close {
		testing.expect_value(t, close_code, 1013)
		testing.expectf(t, missed[0] == 0 && missed[1] == 0, "close rule sends no missed notice")
		testing.expectf(t, delivered[0] > 0 && delivered[0] < RT_MIXED_N, "prices delivered a prefix before close: %d", delivered[0])
		testing.expectf(t, delivered[1] > 0 && delivered[1] < RT_MIXED_N, "quotes delivered a prefix before close: %d", delivered[1])
	} else {
		testing.expect_value(t, delivered[0] + missed[0], RT_MIXED_N)
		testing.expect_value(t, delivered[1] + missed[1], RT_MIXED_N)
		testing.expectf(t, missed[0] > 0, "prices dropped some messages for the slow member")
		testing.expectf(t, missed[1] > 0, "quotes dropped some messages for the slow member")
	}
}

@(test)
test_realtime_topic_mixed_burst_drop_accounting :: proc(t: ^testing.T) {
	rt_mixed_run(t, .Drop)
}

@(test)
test_realtime_topic_mixed_burst_newest_accounting :: proc(t: ^testing.T) {
	rt_mixed_run(t, .Newest)
}

@(test)
test_realtime_topic_mixed_burst_close_prefix :: proc(t: ^testing.T) {
	rt_mixed_run(t, .Close)
}

RT_ORDER_ROUNDS :: 200

// rt_on_order publishes to a ruled topic and sends a direct message after each publication.
rt_on_order :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Join_In) {
	handle := ono.ws_handle(ws)
	for i in 0 ..< RT_ORDER_ROUNDS {
		_ = publish(ws.app.app, v.topic, "tick", Rt_Price{v = i64(i)})
		buf: [32]u8
		_ = ono.ws_post(handle, fmt.bprintf(buf[:], "direct:%d", i))
	}
}

// A direct message never overtakes the ruled messages that were published before it.
@(test)
test_realtime_topic_direct_message_keeps_order :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	app.state.app = &app
	topic(&app, "prices", Topic{history = 10, slow = .Drop})
	events(&app, "/live/:id", Events(Rt_State){on = {on("join", rt_on_join_topic), on("order", rt_on_order)}})
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	c, ok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !ok {
		return
	}
	rt_join_send(t, &c, "prices", "")
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	rt_send_text(t, &c, `{"event":"order","data":{"topic":"prices","since":""}}`)
	for i in 0 ..< RT_ORDER_ROUNDS {
		value, found := rt_field_i64(rt_next_text(t, &c), "v")
		if !testing.expectf(t, found && value == i64(i), "message %d came as %d", i, value) {
			return
		}
		buf: [32]u8
		rt_expect_text(t, &c, fmt.bprintf(buf[:], "direct:%d", i))
	}
}
