package ono

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/sse"

// Live_T is the state of the live stream tests. A handler leaves its stream in live.
@(private)
Live_T :: struct {
	mu:      sync.Mutex,
	live:    Live(Live_T),
	ready:   sync.Sema,
	closed:  int, // Atomic.
	refused: int, // Atomic.
	opts:    Live_Options,
	channel: ^Channel,
}

// live_t_count is the on_close of the tests.
@(private)
live_t_count :: proc(live: Live_Id, data: rawptr) {
	_ = live
	sync.atomic_add(cast(^int)data, 1)
}

// live_t_publish gives the stream to the test.
@(private)
live_t_publish :: proc(st: ^Live_T, live: Live(Live_T)) {
	sync.mutex_lock(&st.mu)
	st.live = live
	sync.mutex_unlock(&st.mu)
	sync.sema_post(&st.ready)
}

// live_t_events opens an event stream with st.opts.
@(private)
live_t_events :: proc(c: ^Ctx(Live_T)) -> Res {
	if !sse_begin(c) {
		return err(500, "sse")
	}
	opts := c.app.opts
	opts.on_close, opts.data = live_t_count, rawptr(&c.app.closed)
	if live, ok := live_open(c, opts); ok {
		live_t_publish(c.app, live)
	} else {
		sync.atomic_add(&c.app.refused, 1)
	}
	return streamed()
}

// live_t_open connects, sends a GET and reads the response head into head.
@(private)
live_t_open :: proc(t: ^testing.T, port: int, request: string, head: ^strings.Builder) -> (c: Socket_Client, ok: bool) {
	c, ok = client_dial(port)
	if !ok || !client_send_str(&c, request) {
		testing.fail_now(t, "cannot connect")
	}
	return c, live_t_head(&c, head)
}

// live_t_head reads header lines up to the empty one.
@(private)
live_t_head :: proc(c: ^Socket_Client, head: ^strings.Builder) -> bool {
	line: [512]u8
	for {
		n, ok := client_read_line(c, line[:])
		if !ok {
			return false
		}
		if n == 0 {
			return true
		}
		strings.write_string(head, string(line[:n]))
		strings.write_byte(head, '\n')
	}
}

// live_t_chunk appends the next chunk to out. last is true for the end of the body.
@(private)
live_t_chunk :: proc(c: ^Socket_Client, out: ^strings.Builder) -> (last, ok: bool) {
	line: [64]u8
	n := client_read_line(c, line[:]) or_return
	size := parse_hex_size(string(line[:n])) or_return
	rest := size
	piece: [1024]u8
	for rest > 0 {
		take := min(rest, len(piece))
		client_read_exact(c, piece[:take]) or_return
		strings.write_bytes(out, piece[:take])
		rest -= take
	}
	_ = client_read_line(c, line[:]) or_return
	return size == 0, true
}

// live_t_until reads chunks until out holds want.
@(private)
live_t_until :: proc(c: ^Socket_Client, out: ^strings.Builder, want: string) -> bool {
	for !strings.contains(strings.to_string(out^), want) {
		last, ok := live_t_chunk(c, out)
		if !ok || last {
			return strings.contains(strings.to_string(out^), want)
		}
	}
	return true
}

// live_t_end reads to the last chunk.
@(private)
live_t_end :: proc(c: ^Socket_Client, out: ^strings.Builder) -> bool {
	for {
		last, ok := live_t_chunk(c, out)
		if !ok {
			return false
		}
		if last {
			return true
		}
	}
}

// live_t_wait polls a counter for up to three seconds.
@(private)
live_t_wait :: proc(counter: ^int, want: int) -> bool {
	for _ in 0 ..< 3000 {
		if sync.atomic_load(counter) >= want {
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

@(private)
LIVE_T_GET :: "GET /events HTTP/1.1\r\nHost: x\r\n\r\n"

@(test)
test_live_events_from_a_thread_then_end :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	get(&app, "/ping", proc(c: ^Ctx(Live_T)) -> Res {
		return text(200, "pong")
	})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head, body: strings.Builder
	strings.builder_init(&head)
	strings.builder_init(&body)
	defer strings.builder_destroy(&head)
	defer strings.builder_destroy(&body)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, strings.contains(strings.to_string(head), "X-Accel-Buffering: no"))
	testing.expect(t, strings.contains(strings.to_string(head), "Transfer-Encoding: chunked"))
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	live := app.state.live
	testing.expect_value(t, live_event(live, sse.Event{event = "n", data = "one\ntwo", id = "1", has_id = true}), Live_Result.Sent)
	testing.expect(t, live_t_until(&c, &body, "event: n\nid: 1\ndata: one\ndata: two\n\n"))
	// A value with a line break cannot start a field.
	testing.expect_value(t, live_event(live, sse.Event{data = "x", id = "2\ndata: no", has_id = true}), Live_Result.Full)
	testing.expect_value(t, live_event(live, sse.Event{data = "x", event = "a\r\nid: 9"}), Live_Result.Full)
	testing.expect_value(t, live_write(live, transmute([]u8)string("data: raw\n\n")), Live_Result.Sent)
	big := strings.repeat("z", 10_000, context.allocator)
	defer delete(big)
	testing.expect_value(t, live_event(live, sse.Event{data = big}), Live_Result.Sent)
	testing.expect(t, live_t_until(&c, &body, big))
	testing.expect(t, live_end(live))
	testing.expect(t, !live_end(live))
	testing.expect_value(t, live_write(live, transmute([]u8)string("late")), Live_Result.Closed)
	testing.expect(t, live_t_end(&c, &body))
	testing.expect(t, !strings.contains(strings.to_string(body), "late"))
	testing.expect(t, !strings.contains(strings.to_string(body), "data: no"))
	testing.expect(t, live_t_wait(&app.state.closed, 1))
	// The connection serves the next request.
	strings.builder_reset(&head)
	testing.expect(t, client_send_str(&c, "GET /ping HTTP/1.1\r\nHost: x\r\n\r\n"))
	testing.expect(t, live_t_head(&c, &head))
	pong: [4]u8
	testing.expect(t, client_read_exact(&c, pong[:]))
	testing.expect_value(t, string(pong[:]), "pong")
}

@(test)
test_live_writes_in_the_handler_and_end_there :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	get(&app, "/events", proc(c: ^Ctx(Live_T)) -> Res {
		if !sse_begin(c) || !sse_send(c, sse.Event{data = "before"}) {
			return err(500, "sse")
		}
		live, ok := live_open(c)
		if !ok {
			return err(500, "open")
		}
		_ = live_event(live, sse.Event{data = "inside"})
		_ = live_write(live, transmute([]u8)string("data: bytes\n\n"))
		_ = live_end(live)
		if live_event(live, sse.Event{data = "after"}) != .Closed {
			sync.atomic_add(&c.app.refused, 1)
		}
		return streamed()
	})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head, body: strings.Builder
	strings.builder_init(&head)
	strings.builder_init(&body)
	defer strings.builder_destroy(&head)
	defer strings.builder_destroy(&body)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, live_t_end(&c, &body))
	testing.expect_value(t, strings.to_string(body), "data: before\n\ndata: inside\n\ndata: bytes\n\n")
	testing.expect_value(t, sync.atomic_load(&app.state.refused), 0)
}

@(test)
test_live_client_that_leaves_closes_the_stream :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{opts = Live_Options{heartbeat_seconds = -1}})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head: strings.Builder
	strings.builder_init(&head)
	defer strings.builder_destroy(&head)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	testing.expect(t, ok)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	client_close(&c)
	testing.expect(t, live_t_wait(&app.state.closed, 1))
	testing.expect_value(t, live_write(app.state.live, transmute([]u8)string("x")), Live_Result.Closed)
	testing.expect(t, !live_end(app.state.live))
}

@(test)
test_live_http_1_0_ends_with_the_connection_and_head_has_no_stream :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head: strings.Builder
	strings.builder_init(&head)
	defer strings.builder_destroy(&head)
	c, ok := live_t_open(t, rs.port, "GET /events HTTP/1.0\r\nHost: x\r\n\r\n", &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, !strings.contains(strings.to_string(head), "chunked"))
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	testing.expect_value(t, live_event(app.state.live, sse.Event{data = "old"}), Live_Result.Sent)
	testing.expect(t, live_end(app.state.live))
	got: [64]u8
	n := 0
	for n < len(got) {
		b, more := client_read_byte(&c)
		if !more {
			break
		}
		got[n] = b
		n += 1
	}
	testing.expect_value(t, string(got[:n]), "data: old\n\n")

	h, hok := client_dial(rs.port)
	testing.expect(t, hok)
	defer client_close(&h)
	testing.expect(t, client_send_str(&h, "HEAD /events HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"))
	strings.builder_reset(&head)
	testing.expect(t, live_t_head(&h, &head))
	testing.expect(t, strings.contains(strings.to_string(head), "text/event-stream"))
	_, more := client_read_byte(&h)
	testing.expect(t, !more)
	testing.expect(t, live_t_wait(&app.state.refused, 1))
}

// live_t_fill writes until the stream refuses, and returns that answer and the bytes taken.
@(private = "file")
live_t_fill :: proc(live: Live(Live_T)) -> (res: Live_Result, taken: int) {
	piece: [1024]u8
	for &b in piece {
		b = 'a'
	}
	// The socket buffers of the kernel fill first; 64 MB is far more than they hold.
	for _ in 0 ..< 64 * 1024 {
		res = live_write(live, piece[:])
		if res != .Sent {
			return
		}
		taken += len(piece)
		if taken % (256 * 1024) == 0 {
			time.sleep(time.Millisecond) // Lets the loop take its queue.
		}
	}
	return
}

@(test)
test_live_slow_client_is_refused_or_closed :: proc(t: ^testing.T) {
	for mode in ([2]Live_When_Full{.Refuse, .Close}) {
		app := app_init(Live_T, Live_T{opts = Live_Options{when_full = mode, max_waiting_bytes = 8192}})
		defer app_destroy(&app)
		get(&app, "/events", live_t_events)
		rs, serr := start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, serr, .None) {
			return
		}
		defer stop(&rs)
		head: strings.Builder
		strings.builder_init(&head)
		defer strings.builder_destroy(&head)
		c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
		defer client_close(&c)
		testing.expect(t, ok)
		testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
		live := app.state.live
		res, taken := live_t_fill(live)
		testing.expectf(t, taken > 0, "nothing was taken")
		switch mode {
		case .Refuse:
			testing.expect_value(t, res, Live_Result.Full)
			testing.expect(t, live_alive(live.loop, live.id))
			huge: [9000]u8
			testing.expect_value(t, live_write(live, huge[:]), Live_Result.Full)
		case .Close:
			testing.expect_value(t, res, Live_Result.Closed)
			testing.expect(t, live_t_wait(&app.state.closed, 1))
		}
	}
}

@(test)
test_live_heartbeat_and_max_seconds :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{opts = Live_Options{heartbeat_seconds = 1, max_seconds = 4}})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head, body: strings.Builder
	strings.builder_init(&head)
	strings.builder_init(&body)
	defer strings.builder_destroy(&head)
	defer strings.builder_destroy(&body)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	_ = net_set_timeout(&c, 8 * time.Second)
	start_at := time.tick_now()
	testing.expect(t, live_t_end(&c, &body))
	took := time.tick_since(start_at)
	testing.expectf(t, took > 2 * time.Second && took < 7 * time.Second, "ended after %v", took)
	testing.expectf(t, strings.count(strings.to_string(body), ":\n\n") >= 2, "heartbeats: %q", strings.to_string(body))
	testing.expect(t, live_t_wait(&app.state.closed, 1))
}

@(test)
test_live_shutdown_ends_streams_in_order :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	head, body: strings.Builder
	strings.builder_init(&head)
	strings.builder_init(&body)
	defer strings.builder_destroy(&head)
	defer strings.builder_destroy(&body)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	live := app.state.live
	_ = live_event(live, sse.Event{data = "last"})
	started := time.tick_now()
	testing.expect(t, shutdown(&rs, 10))
	testing.expect(t, time.tick_since(started) < 3 * time.Second)
	testing.expect(t, live_t_end(&c, &body))
	testing.expect(t, strings.contains(strings.to_string(body), "data: last\n\n"))
	_, more := client_read_byte(&c)
	testing.expect(t, !more)
	testing.expect_value(t, sync.atomic_load(&app.state.closed), 1)
	testing.expect_value(t, live_write(live, transmute([]u8)string("x")), Live_Result.Closed)
}

@(test)
test_live_stop_runs_on_close :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	head: strings.Builder
	strings.builder_init(&head)
	defer strings.builder_destroy(&head)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	live := app.state.live
	stop(&rs)
	testing.expect_value(t, sync.atomic_load(&app.state.closed), 1)
	testing.expect_value(t, live_event(live, sse.Event{data = "x"}), Live_Result.Closed)
	testing.expect(t, !live_end(live))
}

@(test)
test_live_opens_from_a_late_answer :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	get(&app, "/events", proc(c: ^Ctx(Live_T)) -> Res {
		return late_reply_inline(c, proc(c: ^Ctx(Live_T), data: rawptr) -> Res {
			_ = data
			return live_t_events(c)
		})
	})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head, body: strings.Builder
	strings.builder_init(&head)
	strings.builder_init(&body)
	defer strings.builder_destroy(&head)
	defer strings.builder_destroy(&body)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	testing.expect_value(t, live_event(app.state.live, sse.Event{data = "later"}), Live_Result.Sent)
	testing.expect(t, live_t_until(&c, &body, "data: later\n\n"))
	client_close(&c)
	testing.expect(t, live_t_wait(&app.state.closed, 1))
}

// net_set_timeout gives a test client more time to read.
@(private)
net_set_timeout :: proc(c: ^Socket_Client, limit: time.Duration) -> bool {
	return net.set_option(c.sock, .Receive_Timeout, limit) == nil
}

// An end that comes from the handler of another request must not run the pipelined request of the
// stream's connection inside that handler, so the connection closes after the stream.
@(test)
test_live_end_from_another_handler_with_a_pipelined_request :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	get(&app, "/stop", proc(c: ^Ctx(Live_T)) -> Res {
		big := strings.repeat("e", 6000, c.arena)
		sent := live_event(c.app.live, sse.Event{data = big})
		ended := live_end(c.app.live)
		return text(200, "ended" if sent == .Sent && ended else "not")
	})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head, body: strings.Builder
	strings.builder_init(&head)
	strings.builder_init(&body)
	defer strings.builder_destroy(&head)
	defer strings.builder_destroy(&body)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET + LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	res := raw_request(rs.port, "GET /stop HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, string(res.body[:res.body_len]), "ended")
	testing.expect(t, live_t_end(&c, &body))
	testing.expect_value(t, strings.count(strings.to_string(body), "e"), 6000)
	_, more := client_read_byte(&c)
	testing.expect(t, !more)
	testing.expect_value(t, sync.atomic_load(&app.state.closed), 1)
}

@(test)
test_live_shutdown_does_not_wait_for_a_client_that_stopped_reading :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{opts = Live_Options{max_waiting_bytes = 8192}})
	defer app_destroy(&app)
	get(&app, "/events", live_t_events)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	head: strings.Builder
	strings.builder_init(&head)
	defer strings.builder_destroy(&head)
	c, ok := live_t_open(t, rs.port, LIVE_T_GET, &head)
	defer client_close(&c)
	testing.expect(t, ok)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	res, _ := live_t_fill(app.state.live)
	testing.expect_value(t, res, Live_Result.Full)
	started := time.tick_now()
	testing.expect(t, shutdown(&rs, 20))
	testing.expectf(t, time.tick_since(started) < 12 * time.Second, "took %v", time.tick_since(started))
	testing.expect_value(t, sync.atomic_load(&app.state.closed), 1)
}
