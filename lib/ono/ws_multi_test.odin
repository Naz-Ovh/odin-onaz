package ono

import "core:testing"
import "core:thread"
import "core:time"

@(private)
Ws_Room_State :: struct {
	app_ptr:     ^App(Ws_Room_State),
	opens:       int,
	closes:      int,
	messages:    int,
	last_code:   u16,
	echo:        bool,
	join_room:   bool,
	broadcast:   bool,
	capture:     bool,
	handle:           Ws_Handle(Ws_Room_State),
	has_handle:      bool,
	topic:           string,
	fail_first:      bool,
	leave_after_join: bool,
	last_join_ok:    bool,
	last_leave_ok:   bool,
}

@(private)
ws_room_open :: proc(ws: ^Ws(Ws_Room_State)) {
	st := ws.app
	st.opens += 1
	if st.join_room {
		topic := st.topic if len(st.topic) > 0 else "room"
		st.last_join_ok = ws_join(ws, topic)
		if st.leave_after_join {
			st.last_leave_ok = ws_leave(ws, topic)
		}
	}
	if st.capture && !st.has_handle {
		st.handle = ws_handle(ws)
		st.has_handle = true
	}
}

@(private)
ws_room_message :: proc(ws: ^Ws(Ws_Room_State), kind: Ws_Kind, data: []u8) {
	st := ws.app
	st.messages += 1
	if st.broadcast {
		topic := st.topic if len(st.topic) > 0 else "room"
		_ = ws_publish(st.app_ptr, topic, string(data))
		return
	}
	if st.echo {
		if kind == .Text {
			_ = ws_send(ws, string(data))
		} else {
			_ = ws_send_binary(ws, data)
		}
	}
}

@(private)
ws_room_close :: proc(ws: ^Ws(Ws_Room_State), code: u16, reason: string) {
	_ = reason
	st := ws.app
	st.closes += 1
	st.last_code = code
}

@(private)
ws_room_handlers :: proc() -> Ws_Handlers(Ws_Room_State) {
	return Ws_Handlers(Ws_Room_State){open = ws_room_open, message = ws_room_message, close = ws_room_close}
}

@(private)
ws_room_wait_opens :: proc(st: ^Ws_Room_State, want: int) -> bool {
	for _ in 0 ..< 400 {
		if st.opens >= want {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return st.opens >= want
}

@(test)
test_ws_chat_rooms_over_all_loops :: proc(t: ^testing.T) {
	app := app_init(Ws_Room_State, Ws_Room_State{join_room = true, broadcast = true})
	defer app_destroy(&app)
	app.state.app_ptr = &app
	ws(&app, "/chat/:room", ws_room_handlers())
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	clients: [6]Ws_Test_Cli
	opened := 0
	defer for i in 0 ..< opened {
		ws_test_close(&clients[i])
	}
	for opened < len(clients) {
		head: string
		ok: bool
		clients[opened], head, ok = ws_test_open(t, rs.port, "/chat/room")
		delete(head)
		if !ok {
			return
		}
		opened += 1
	}
	testing.expect(t, ws_room_wait_opens(&app.state, len(clients)), "all connections opened")
	// A message from one client is published to every subscriber on every loop.
	buf: [128]u8
	testing.expect(t, ws_test_send(&clients[0], ws_test_masked_text(buf[:], "hello all")))
	for i in 0 ..< len(clients) {
		ws_test_expect_text(t, &clients[i], "hello all")
	}
	// Publishing from the test thread reaches every loop too.
	testing.expect(t, ws_publish(&app, "room", "from thread"))
	for i in 0 ..< len(clients) {
		ws_test_expect_text(t, &clients[i], "from thread")
	}
	// A binary publish reaches every subscriber.
	payload := []u8{9, 8, 7}
	testing.expect(t, ws_publish_binary(&app, "room", payload))
	for i in 0 ..< len(clients) {
		ws_test_expect_binary(t, &clients[i], payload)
	}
	// A topic with no subscribers is still accepted by the running loops.
	testing.expect(t, ws_publish(&app, "nobody", "x"))
}

@(private)
Post_Thread :: struct {
	handle: Ws_Handle(Ws_Room_State),
	text:   string,
	result: bool,
	close:  bool,
	code:   u16,
	reason: string,
}

@(private)
post_thread_run :: proc(data: rawptr) {
	j := cast(^Post_Thread)data
	if j.close {
		j.result = ws_post_close(j.handle, j.code, j.reason)
	} else {
		j.result = ws_post(j.handle, j.text)
	}
}

@(private)
run_post_thread :: proc(j: ^Post_Thread) -> bool {
	t := thread.create_and_start_with_data(rawptr(j), post_thread_run)
	if t == nil {
		return false
	}
	thread.join(t)
	thread.destroy(t)
	return true
}

@(test)
test_ws_post_and_handle_from_another_thread :: proc(t: ^testing.T) {
	app := app_init(Ws_Room_State, Ws_Room_State{echo = true, capture = true})
	defer app_destroy(&app)
	ws(&app, "/ws", ws_room_handlers())
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/ws")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	testing.expect(t, ws_room_wait_opens(&app.state, 1), "opened")
	if !app.state.has_handle {
		testing.expect(t, false, "the open handler captured a handle")
		return
	}
	handle := app.state.handle
	job := Post_Thread{handle = handle, text = "from thread"}
	testing.expect(t, run_post_thread(&job))
	testing.expect_value(t, job.result, true)
	ws_test_expect_text(t, &c, "from thread")
	close_job := Post_Thread{handle = handle, close = true, code = 4001, reason = "remote"}
	testing.expect(t, run_post_thread(&close_job))
	testing.expect_value(t, close_job.result, true)
	testing.expect_value(t, ws_test_expect_close(t, &c), 4001)
	ws_test_close(&c)
	for _ in 0 ..< 200 {
		if app.state.closes >= 1 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, app.state.closes, 1)
	// A handle after close is safe and returns false.
	stale := Post_Thread{handle = handle, text = "late"}
	testing.expect(t, run_post_thread(&stale))
	testing.expect_value(t, stale.result, false)
	// A new connection may reuse the slot; the old handle stays stale.
	c2, head2, ok2 := ws_test_open(t, rs.port, "/ws")
	defer delete(head2)
	if !ok2 {
		return
	}
	defer ws_test_close(&c2)
	testing.expect(t, ws_room_wait_opens(&app.state, 2), "second opened")
	again := Post_Thread{handle = handle, text = "still late"}
	testing.expect(t, run_post_thread(&again))
	testing.expect_value(t, again.result, false)
	// The new connection is open and has its own handle.
	testing.expect(t, app.state.has_handle, "a handle was captured")
}

@(test)
test_ws_route_in_mount_and_host :: proc(t: ^testing.T) {
	outer := app_init(Ws_Room_State, Ws_Room_State{echo = true})
	defer app_destroy(&outer)
	inner := app_init(Ws_Room_State, Ws_Room_State{join_room = true, broadcast = true})
	defer app_destroy(&inner)
	inner.state.app_ptr = &inner
	ws(&inner, "/ws", ws_room_handlers())
	testing.expectf(t, app_error(&inner) == "", "inner problem: %s", app_error(&inner))
	testing.expect(t, mount(&outer, "/blog", &inner))
	api := host(&outer, "api.example.com")
	ws(&api, "/ws", ws_room_handlers(), Ws_Options{}, ws_basic_mw_room)
	get(&outer, "/health", ws_test_health_room)
	testing.expectf(t, app_error(&outer) == "", "outer problem: %s", app_error(&outer))
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// Mounted WebSocket route.
	c, head, ok := ws_test_open(t, rs.port, "/blog/ws")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	testing.expect(t, ws_room_wait_opens(&inner.state, 1), "inner opened")
	buf: [128]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "mounted")))
	ws_test_expect_text(t, &c, "mounted")
	// Publishing on the inner app reaches its mounted clients.
	testing.expect(t, ws_publish(&inner, "room", "inner publish"))
	ws_test_expect_text(t, &c, "inner publish")
	// Host WebSocket route.
	hc, hhead, hok := ws_test_open(t, rs.port, "/ws", nil, "", "api.example.com")
	defer delete(hhead)
	if !hok {
		return
	}
	defer ws_test_close(&hc)
	testing.expect(t, ws_room_wait_opens(&outer.state, 1), "host opened")
	_ = ws_test_send(&hc, ws_test_masked_text(buf[:], "host"))
	ws_test_expect_text(t, &hc, "host")
	status, body := ws_test_http_get(t, rs.port, "/health")
	defer delete(body)
	testing.expect_value(t, status, 200)
}

@(private)
ws_basic_mw_room :: proc(c: ^Ctx(Ws_Room_State)) -> Res {
	return next(c)
}

@(private)
ws_test_health_room :: proc(c: ^Ctx(Ws_Room_State)) -> Res {
	return text(200, "ok")
}

@(test)
test_ws_middleware_combinations :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/some", ws_basic_handlers(), Ws_Options{}, some(&app, ws_basic_deny, ws_basic_mw))
	ws(&app, "/except", ws_basic_handlers(), Ws_Options{}, except(&app, ws_skip_all, ws_basic_deny), every(&app, ws_basic_mw, ws_basic_mw))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/some")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	buf: [128]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "ok")))
	ws_test_expect_text(t, &c, "ok")
	c2, head2, ok2 := ws_test_open(t, rs.port, "/except")
	defer delete(head2)
	if !ok2 {
		return
	}
	defer ws_test_close(&c2)
	testing.expect(t, ws_test_send(&c2, ws_test_masked_text(buf[:], "ok2")))
	ws_test_expect_text(t, &c2, "ok2")
}

@(private)
ws_skip_all :: proc(r: ^Request) -> bool {
	_ = r
	return true
}

@(test)
test_ws_join_and_leave :: proc(t: ^testing.T) {
	app := app_init(Ws_Room_State, Ws_Room_State{join_room = true, leave_after_join = true})
	defer app_destroy(&app)
	ws(&app, "/room", ws_room_handlers())
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/room")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	testing.expect(t, ws_room_wait_opens(&app.state, 1), "opened")
	testing.expect(t, app.state.last_join_ok, "join worked")
	testing.expect(t, app.state.last_leave_ok, "leave worked")
	zero: Ws(Ws_Room_State)
	testing.expect(t, !ws_leave(&zero, "room"), "missing connection is false")
}

@(test)
test_ws_publish_while_loops_stop :: proc(t: ^testing.T) {
	app := app_init(Ws_Room_State, Ws_Room_State{join_room = true, broadcast = true})
	defer app_destroy(&app)
	app.state.app_ptr = &app
	ws(&app, "/chat", ws_room_handlers())
	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	c, head, ok := ws_test_open(t, rs.port, "/chat")
	defer delete(head)
	if ok {
		defer ws_test_close(&c)
	}
	stop(&rs)
	testing.expect(t, !ws_publish(&app, "room", "after stop"), "publish after stop is false")
	testing.expect(t, !ws_publish_binary(&app, "room", []u8{1}), "binary publish after stop is false")
}
