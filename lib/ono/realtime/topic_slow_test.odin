package realtime

import "base:runtime"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// Rt_Slow_State tracks the fast reader thread of the slow tests.
Rt_Slow_State :: struct {
	mu:        sync.Mutex,
	count:     int,
	last_seq:  u64,
	bad:       bool,
	stop:      bool,
	reader:    ^thread.Thread,
	cli:       Rt_Cli,
	cli_ready: bool,
}

// Rt_Slow_Job carries one fast reader thread of the slow tests.
Rt_Slow_Job :: struct {
	st:  ^Rt_Slow_State,
	cli: ^Rt_Cli,
}

// rt_track_current reads the exact bytes the tracked app allocator currently holds.
rt_track_current :: proc(track: ^mem.Tracking_Allocator) -> i64 {
	sync.mutex_lock(&track.mutex)
	defer sync.mutex_unlock(&track.mutex)
	return track.current_memory_allocated
}

// rt_slow_count reads the fast reader count.
rt_slow_count :: proc(st: ^Rt_Slow_State) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.count
}

// rt_slow_last_seq reads the last sequence the fast reader saw.
rt_slow_last_seq :: proc(st: ^Rt_Slow_State) -> u64 {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.last_seq
}

// rt_slow_wait_count waits until the fast reader reaches want and tells whether it did.
rt_slow_wait_count :: proc(t: ^testing.T, st: ^Rt_Slow_State, want: int) -> bool {
	deadline := time.tick_now()
	for rt_slow_count(st) < want && time.tick_since(deadline) < 15 * time.Second {
		time.sleep(2 * time.Millisecond)
	}
	return testing.expectf(t, rt_slow_count(st) >= want, "fast reader reached %d of %d", rt_slow_count(st), want)
}

// rt_slow_reader reads tick frames until stopped, checking the sequence stays contiguous.
rt_slow_reader :: proc(data: rawptr) {
	job := cast(^Rt_Slow_Job)data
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
		seq, sok := rt_field_u64(string(payload), "seq")
		sync.mutex_lock(&st.mu)
		if !sok || (st.count > 0 && seq != st.last_seq + 1) {
			st.bad = true
		}
		if sok {
			st.last_seq = seq
		}
		st.count += 1
		sync.mutex_unlock(&st.mu)
	}
}

// rt_slow_start_reader starts the fast reader thread over cli.
rt_slow_start_reader :: proc(st: ^Rt_Slow_State, cli: ^Rt_Cli) {
	job := new(Rt_Slow_Job, runtime.heap_allocator())
	job^ = Rt_Slow_Job{st = st, cli = cli}
	st.reader = thread.create_and_start_with_data(rawptr(job), rt_slow_reader)
}

// rt_slow_stop_reader stops and joins the fast reader thread.
rt_slow_stop_reader :: proc(st: ^Rt_Slow_State) {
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

// rt_open_tiny opens one client that will stop reading. It keeps the small receive buffer a new socket has:
// net.set_option(.Receive_Buffer_Size) of Odin sets the largest size on Linux, whatever the value, and the
// kernel then drops packets and waits up to two minutes before each new try.
rt_open_tiny :: proc(t: ^testing.T, port: int, path: string) -> (c: Rt_Cli, ok: bool) {
	c, ok = rt_dial(t, port)
	if !ok {
		return c, false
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

// rt_open_slowfast joins the priced topic in open when the path id asks for it.
rt_open_slowfast :: proc(ws: ^ono.Ws(Rt_State)) {
	id, has_id := ono.ws_param(ws, "id") // The route of the fast member has no parameter.
	if !has_id || id == "slow" || id == "fast" {
		_ = join(ws, "prices/A")
	}
	st_bump(ws.app, .Opens)
}

// rt_slow_begin registers one slow rule and starts the slow test route.
rt_slow_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Rt_State),
	slow: Slow,
	opts: ono.Ws_Options,
	loops: int,
) -> (rs: ono.Running_Server(Rt_State), ok: bool) {
	app.state.app = app
	topic(app, "prices/*", Topic{history = 0, slow = slow})
	events(app, "/live/:id", Events(Rt_State) {
		on = {on("move", rt_on_move)},
		open = rt_open_slowfast,
		close = rt_close_default,
	}, opts)
	// The fast member has room for a whole burst: on a busy machine its reader thread may start late,
	// and with the tiny limit of the slow member it would lose messages too.
	events(app, "/live/fast", Events(Rt_State) {
		on = {on("move", rt_on_move)},
		open = rt_open_slowfast,
		close = rt_close_default,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

// rt_slow_abandon closes the socket of c now; the deferred rt_close_cli still frees its buffers once.
rt_slow_abandon :: proc(c: ^Rt_Cli) {
	if !c.closed {
		c.closed = true
		net.close(c.sock)
	}
}

// rt_pad_text makes one padding text of n bytes. The caller deletes it.
rt_pad_text :: proc(n: int) -> string {
	text: [1]string
	text[0] = ""
	cloned, err := strings.repeat("x", n)
	if err != nil {
		return ""
	}
	return cloned
}

@(test)
test_realtime_topic_slow_close_does_not_block_fast :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_slow_begin(t, &app, .Close, ono.Ws_Options{max_waiting = 2048}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	st_state: Rt_Slow_State
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	fast, fok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&fast)
	if !sok || !fok {
		return
	}
	st_state.cli = fast
	st_state.cli_ready = true
	rt_slow_start_reader(&st_state, &fast)
	defer rt_slow_stop_reader(&st_state)
	st_wait(t, &app.state, .Opens, 2)
	pad := rt_pad_text(512)
	defer delete(pad)
	N :: 20000
	for base in 0 ..< N {
		if base % 500 != 0 {
			continue
		}
		for i in base ..< min(base + 500, N) {
			_ = publish(&app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad})
		}
		if !rt_slow_wait_count(t, &st_state, min(base + 500, N)) {
			return
		}
	}
	time.sleep(300 * time.Millisecond)
	testing.expectf(t, !st_state.bad, "fast reader saw a gap")
	_ = net.set_option(slow.sock, .Receive_Timeout, 5 * time.Second)
	code := rt_expect_close(t, &slow)
	testing.expect_value(t, code, 1013)
}

@(test)
test_realtime_topic_slow_drop_missed_count :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_slow_begin(t, &app, .Drop, ono.Ws_Options{max_waiting = 2048}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	st_state: Rt_Slow_State
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	fast, fok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&fast)
	if !sok || !fok {
		return
	}
	st_state.cli = fast
	st_state.cli_ready = true
	rt_slow_start_reader(&st_state, &fast)
	defer rt_slow_stop_reader(&st_state)
	st_wait(t, &app.state, .Opens, 2)
	pad := rt_pad_text(512)
	defer delete(pad)
	N :: 20000
	for i in 0 ..< 5 {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad}), "warm publish")
	}
	if !rt_slow_wait_count(t, &st_state, 5) {
		return
	}
	seq_base := rt_slow_last_seq(&st_state) - 4
	last_want := seq_base + u64(N) - 1
	for base := 5; base < N; {
		next := min(base + 500, N)
		for i in base ..< next {
			_ = publish(&app, "prices/A", "tick", Rt_Price{v = i64(i), pad = pad})
		}
		if !rt_slow_wait_count(t, &st_state, next) {
			return
		}
		base = next
	}
	testing.expectf(t, !st_state.bad, "fast reader saw a gap")
	time.sleep(500 * time.Millisecond)
	_ = net.set_option(slow.sock, .Receive_Timeout, 5 * time.Second)
	prev := seq_base - 1
	missed_total: u64
	for prev < last_want {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"missed"`) {
			mcount, mok := rt_field_u64(text, "count")
			mseq, mok2 := rt_field_u64(text, "seq")
			testing.expect(t, mok && mok2 && mseq > prev && mcount == mseq - prev, "missed covers the dropped range")
			missed_total += mcount
			prev = mseq
			continue
		}
		seq, sok2 := rt_field_u64(text, "seq")
		testing.expect(t, sok2 && seq == prev + 1, "received stays contiguous")
		if sok2 {
			prev = seq
		}
	}
	testing.expect_value(t, prev, last_want)
	testing.expectf(t, missed_total > 0, "some messages were dropped for the slow member")
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = 7777, pad = pad}), "live after resume")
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
	// A client that leaves during the flood does not wedge the topic.
	rt_slow_abandon(&slow)
	for i in 0 ..< 3 {
		_ = publish(&app, "prices/A", "tick", Rt_Price{v = 8000 + i64(i), pad = pad})
	}
	if !rt_slow_wait_count(t, &st_state, N + 4) {
		return
	}
	testing.expectf(t, !st_state.bad, "fast reader saw a gap after close")
}

@(test)
test_realtime_topic_slow_newest_keys :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_slow_begin(t, &app, .Newest, ono.Ws_Options{max_waiting = 2048}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	st_state: Rt_Slow_State
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	fast, fok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&fast)
	if !sok || !fok {
		return
	}
	st_state.cli = fast
	st_state.cli_ready = true
	rt_slow_start_reader(&st_state, &fast)
	defer rt_slow_stop_reader(&st_state)
	st_wait(t, &app.state, .Opens, 2)
	pad := rt_pad_text(512)
	defer delete(pad)
	keys := [3]string{"AAA", "BBB", "CCC"}
	ROUNDS :: 7000
	for base := 0; base < ROUNDS; {
		next := min(base + 500, ROUNDS)
		for r in base ..< next {
			for key in keys {
				_ = publish(&app, "prices/A", "tick", Rt_Price{v = i64(r), pad = pad}, key)
			}
		}
		if !rt_slow_wait_count(t, &st_state, next * 3) {
			return
		}
		base = next
	}
	testing.expectf(t, !st_state.bad, "fast reader saw a gap")
	time.sleep(500 * time.Millisecond)
	for key, i in keys {
		_ = publish(&app, "prices/A", "tick", Rt_Price{v = 9001 + i64(i), pad = pad}, key)
	}
	if !rt_slow_wait_count(t, &st_state, ROUNDS * 3 + 3) {
		return
	}
	time.sleep(300 * time.Millisecond)
	got := [3]i64{0, 0, 0}
	seen := 0
	for _ in 0 ..< ROUNDS * 3 + 16 {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		v, vok := rt_field_i64(text, "v")
		if vok && v >= 9001 && v <= 9003 {
			testing.expectf(t, seen < 3, "no fourth newest value")
			if seen < 3 {
				got[seen] = v
			}
			seen += 1
			if seen == 3 {
				break
			}
		}
	}
	testing.expect_value(t, seen, 3)
	testing.expect_value(t, got[0], i64(9001))
	testing.expect_value(t, got[1], i64(9002))
	testing.expect_value(t, got[2], i64(9003))
}

@(test)
test_realtime_topic_slow_newest_bounded_memory :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := ono.app_init(Rt_State, Rt_State{}, ono.App_Options{capacity = 1024}, alloc)
	defer ono.app_destroy(&app)
	rs, ok := rt_slow_begin(t, &app, .Newest, ono.Ws_Options{max_waiting = 2048}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	if !sok {
		return
	}
	st_wait(t, &app.state, .Opens, 1)
	time.sleep(50 * time.Millisecond)
	base := rt_track_current(&track)
	keys := [3]string{"AAA", "BBB", "CCC"}
	N :: 100_000
	for i in 0 ..< N {
		_ = publish(&app, "prices/A", "tick", Rt_Price{v = i64(i)}, keys[i % 3])
	}
	for key, i in keys {
		_ = publish(&app, "prices/A", "tick", Rt_Price{v = 200001 + i64(i)}, key)
	}
	time.sleep(300 * time.Millisecond)
	got := [3]i64{0, 0, 0}
	seen := 0
	for _ in 0 ..< 120000 {
		text := rt_next_text(t, &slow)
		if len(text) == 0 {
			break
		}
		v, vok := rt_field_i64(text, "v")
		if vok && v >= 200001 && v <= 200003 {
			if seen < 3 {
				got[seen] = v
			}
			seen += 1
			if seen == 3 {
				break
			}
		}
	}
	testing.expect_value(t, seen, 3)
	testing.expect_value(t, got[0], i64(200001))
	testing.expect_value(t, got[1], i64(200002))
	testing.expect_value(t, got[2], i64(200003))
	// The sentinels arrived on the loop of the reader. The other loop may still work off its own
	// bounded queue (4 MiB), so the steady state is awaited: what is held for good never falls.
	grown := int(rt_track_current(&track)) - int(base)
	for start := time.tick_now(); grown >= 1_000_000 && time.tick_since(start) < 5 * time.Second; {
		time.sleep(10 * time.Millisecond)
		grown = int(rt_track_current(&track)) - int(base)
	}
	testing.expectf(t, grown < 1_000_000, "bounded memory grew by %d bytes", grown)
}
