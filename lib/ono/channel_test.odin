package ono

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/sse"

// channel_t_join opens a stream and joins the channel of the state.
@(private)
channel_t_join :: proc(c: ^Ctx(Live_T)) -> Res {
	if !sse_begin(c) {
		return err(500, "sse")
	}
	live, ok := live_open(c, Live_Options{on_close = live_t_count, data = rawptr(&c.app.closed)})
	if !ok {
		return streamed()
	}
	if !channel_join(c.app.channel, live, req_header(c, "Last-Event-ID")) {
		_ = live_end(live)
	}
	live_t_publish(c.app, live)
	return streamed()
}

// channel_t_send sends one numbered event with an id.
@(private)
channel_t_send :: proc(ch: ^Channel, n: int) -> int {
	buf: [16]u8
	id := fmt.bprintf(buf[:], "%d", n)
	return channel_send(ch, sse.Event{data = id, id = id, has_id = true})
}

// channel_t_text is what a client reads for the events from first to last.
@(private)
channel_t_text :: proc(out: ^strings.Builder, first, last: int) -> string {
	strings.builder_reset(out)
	for n in first ..= last {
		fmt.sbprintf(out, "id: %d\ndata: %d\n\n", n, n)
	}
	return strings.to_string(out^)
}

// Channel_T_Client is one stream of a channel test.
@(private)
Channel_T_Client :: struct {
	c:    Socket_Client,
	head: strings.Builder,
	body: strings.Builder,
}

@(private)
channel_t_open :: proc(t: ^testing.T, st: ^Live_T, port: int, cl: ^Channel_T_Client, last_id := "") {
	strings.builder_init(&cl.head)
	strings.builder_init(&cl.body)
	extra := ""
	buf: [64]u8
	if last_id != "" {
		extra = fmt.bprintf(buf[:], "Last-Event-ID: %s\r\n", last_id)
	}
	request := strings.concatenate({"GET /feed HTTP/1.1\r\nHost: x\r\n", extra, "\r\n"})
	defer delete(request)
	ok: bool
	cl.c, ok = live_t_open(t, port, request, &cl.head)
	testing.expect(t, ok)
	testing.expect(t, sync.sema_wait_with_timeout(&st.ready, 3 * time.Second))
}

@(private)
channel_t_close :: proc(cl: ^Channel_T_Client) {
	client_close(&cl.c)
	strings.builder_destroy(&cl.head)
	strings.builder_destroy(&cl.body)
}

@(test)
test_channel_history_send_and_destroy :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	ch, made := channel_make(&app, Channel_Options{history = 8})
	testing.expect(t, made)
	app.state.channel = ch
	get(&app, "/feed", channel_t_join)
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	want: strings.Builder
	strings.builder_init(&want)
	defer strings.builder_destroy(&want)

	for n in 1 ..= 5 {
		testing.expect_value(t, channel_t_send(ch, n), 0)
	}
	resumed, unknown, fresh: Channel_T_Client
	channel_t_open(t, &app.state, rs.port, &resumed, "2")
	channel_t_open(t, &app.state, rs.port, &unknown, "no-such-id")
	channel_t_open(t, &app.state, rs.port, &fresh)
	defer channel_t_close(&resumed)
	defer channel_t_close(&unknown)
	defer channel_t_close(&fresh)
	// A second join of the same stream changes nothing.
	testing.expect(t, channel_join(ch, app.state.live, "1"))
	time.sleep(50 * time.Millisecond) // Until its loop has seen it, the join is counted.
	testing.expect_value(t, channel_t_send(ch, 6), 3)
	testing.expect(t, live_t_until(&resumed.c, &resumed.body, "data: 6\n\n"))
	testing.expect_value(t, strings.to_string(resumed.body), channel_t_text(&want, 3, 6))
	testing.expect(t, live_t_until(&unknown.c, &unknown.body, "data: 6\n\n"))
	testing.expect_value(t, strings.to_string(unknown.body), channel_t_text(&want, 1, 6))
	testing.expect(t, live_t_until(&fresh.c, &fresh.body, "data: 6\n\n"))
	testing.expect_value(t, strings.to_string(fresh.body), channel_t_text(&want, 6, 6))

	// The history holds the newest eight.
	for n in 7 ..= 20 {
		testing.expect_value(t, channel_t_send(ch, n), 3)
	}
	late: Channel_T_Client
	channel_t_open(t, &app.state, rs.port, &late, "1")
	defer channel_t_close(&late)
	testing.expect(t, live_t_until(&late.c, &late.body, "data: 20\n\n"))
	testing.expect_value(t, strings.to_string(late.body), channel_t_text(&want, 13, 20))
	testing.expect(t, live_t_until(&fresh.c, &fresh.body, "data: 20\n\n"))
	testing.expect_value(t, strings.to_string(fresh.body), channel_t_text(&want, 6, 20))

	testing.expect_value(t, channel_send(ch, sse.Event{data = "x", event = "a\nb"}), 0)
	channel_destroy(ch)
	channel_destroy(ch)
	testing.expect_value(t, channel_t_send(ch, 21), 0)
	testing.expect(t, !channel_join(ch, app.state.live))
	// The streams of a destroyed channel stay open.
	testing.expect_value(t, live_event(app.state.live, sse.Event{data = "still"}), Live_Result.Sent)
	testing.expect(t, live_t_until(&late.c, &late.body, "data: still\n\n"))
}

@(test)
test_channel_sent_by_a_handler_and_members_that_leave :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	ch, made := channel_make(&app)
	other, made2 := channel_make(&app)
	testing.expect(t, made && made2)
	app.state.channel = ch
	get(&app, "/feed", channel_t_join)
	get(&app, "/say/:n", proc(c: ^Ctx(Live_T)) -> Res {
		n := channel_send(c.app.channel, sse.Event{data = param(c, "n") or_else ""})
		return text(200, fmt.aprintf("%d", n, allocator = c.arena))
	})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	a, b: Channel_T_Client
	channel_t_open(t, &app.state, rs.port, &a)
	testing.expect(t, channel_join(other, app.state.live))
	channel_t_open(t, &app.state, rs.port, &b)
	defer channel_t_close(&b)
	res := raw_request(rs.port, "GET /say/hi HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, string(res.body[:res.body_len]), "2")
	testing.expect(t, live_t_until(&a.c, &a.body, "data: hi\n\n"))
	testing.expect(t, live_t_until(&b.c, &b.body, "data: hi\n\n"))
	testing.expect_value(t, channel_send(other, sse.Event{data = "second"}), 1)
	testing.expect(t, live_t_until(&a.c, &a.body, "data: second\n\n"))
	// A member of two channels leaves both when it goes.
	channel_t_close(&a)
	testing.expect(t, live_t_wait(&app.state.closed, 1))
	testing.expect_value(t, channel_t_send(ch, 1), 1)
	testing.expect_value(t, channel_t_send(other, 1), 0)
	channel_destroy(other)
	testing.expect(t, live_t_until(&b.c, &b.body, "data: 1\n\n"))
	testing.expect(t, !strings.contains(strings.to_string(b.body), "second"))
}

// channel_t_hold keeps the only loop busy, so that what other threads send waits and then runs as
// one batch.
@(private)
channel_t_hold :: proc(t: ^testing.T, port: int, holder: ^Socket_Client) {
	ok: bool
	holder^, ok = client_dial(port)
	testing.expect(t, ok && client_send_str(holder, "GET /hold HTTP/1.1\r\nHost: x\r\n\r\n"))
	time.sleep(50 * time.Millisecond)
}

@(private)
channel_t_app :: proc(app: ^App(Live_T)) {
	get(app, "/hold", proc(c: ^Ctx(Live_T)) -> Res {
		time.sleep(200 * time.Millisecond)
		return text(200, "ok")
	})
	get(app, "/small", proc(c: ^Ctx(Live_T)) -> Res {
		if !sse_begin(c) {
			return err(500, "sse")
		}
		live, ok := live_open(c, Live_Options{max_waiting_bytes = 512})
		if !ok || !channel_join(c.app.channel, live) {
			return streamed()
		}
		live_t_publish(c.app, live)
		return streamed()
	})
}

@(test)
test_channel_burst_does_not_count_against_a_client_that_reads :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	ch, made := channel_make(&app)
	testing.expect(t, made)
	app.state.channel = ch
	channel_t_app(&app)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	head, body, want: strings.Builder
	defer strings.builder_destroy(&head)
	defer strings.builder_destroy(&body)
	defer strings.builder_destroy(&want)
	c, ok := live_t_open(t, rs.port, "GET /small HTTP/1.1\r\nHost: x\r\n\r\n", &head)
	testing.expect(t, ok)
	defer client_close(&c)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second))
	holder: Socket_Client
	channel_t_hold(t, rs.port, &holder)
	defer client_close(&holder)
	// Far more than max_waiting_bytes in one batch; the kernel takes it, so nothing is refused.
	for n in 1 ..= 200 {
		testing.expect_value(t, channel_t_send(ch, n), 1)
	}
	testing.expect(t, live_t_until(&c, &body, "data: 200\n\n"))
	testing.expect_value(t, strings.to_string(body), channel_t_text(&want, 1, 200))
}

@(test)
test_channel_batch_keeps_the_order_across_channels :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	one, made := channel_make(&app)
	two, made2 := channel_make(&app)
	testing.expect(t, made && made2)
	app.state.channel = one
	channel_t_app(&app)
	get(&app, "/feed", channel_t_join)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	a, b: Channel_T_Client
	channel_t_open(t, &app.state, rs.port, &a)
	channel_t_open(t, &app.state, rs.port, &b)
	defer channel_t_close(&a)
	defer channel_t_close(&b)
	// b is in both channels only after the first batch.
	second := app.state.live
	holder: Socket_Client
	channel_t_hold(t, rs.port, &holder)
	_ = channel_t_send(one, 1)
	_ = channel_t_send(two, 90)
	_ = channel_t_send(one, 2)
	testing.expect(t, live_t_until(&a.c, &a.body, "data: 2\n\n"))
	testing.expect(t, live_t_until(&b.c, &b.body, "data: 2\n\n"))
	client_close(&holder)
	testing.expect(t, channel_join(two, second))
	time.sleep(50 * time.Millisecond)
	channel_t_hold(t, rs.port, &holder)
	defer client_close(&holder)
	_ = channel_t_send(two, 3)
	_ = channel_t_send(one, 4)
	_ = channel_t_send(two, 5)
	_ = channel_t_send(one, 6)
	testing.expect(t, live_t_until(&b.c, &b.body, "data: 6\n\n"))
	want: strings.Builder
	strings.builder_init(&want)
	defer strings.builder_destroy(&want)
	testing.expect_value(t, strings.to_string(b.body), channel_t_text(&want, 1, 6))
}

@(test)
test_channel_records_are_used_again :: proc(t: ^testing.T) {
	app := app_init(Live_T, Live_T{})
	defer app_destroy(&app)
	first, made := channel_make(&app, Channel_Options{history = 2})
	testing.expect(t, made)
	_ = channel_t_send(first, 1)
	channel_destroy(first)
	// A destroyed channel stays quiet while its record is kept.
	testing.expect_value(t, channel_t_send(first, 2), 0)
	for _ in 0 ..< 3 * LIVE_DESTROYED_KEEP {
		ch, ok := channel_make(&app, Channel_Options{history = 2})
		if !testing.expect(t, ok) {
			return
		}
		_ = channel_t_send(ch, 1)
		channel_destroy(ch)
	}
	testing.expect_value(t, len(app._channels.records), LIVE_DESTROYED_KEEP + 1)
}
