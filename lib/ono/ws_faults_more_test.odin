package ono

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

// ---------------- fault 6: bounded job queue per loop ----------------

@(private)
Ws_Queue_State :: struct {
	handle:     Ws_Handle(Ws_Queue_State),
	have:       bool,
	holds:      int,
	opens:      int,
	closes:     int,
	release:    sync.Sema,
}

@(private)
ws_queue_open :: proc(ws: ^Ws(Ws_Queue_State)) {
	st := ws.app
	st.opens += 1
	st.handle = ws_handle(ws)
	st.have = true
}

@(private)
ws_queue_message :: proc(ws: ^Ws(Ws_Queue_State), kind: Ws_Kind, data: []u8) {
	st := ws.app
	if kind == .Text && string(data) == "hold" {
		sync.atomic_store(&st.holds, 1)
		_ = sync.sema_wait_with_timeout(&st.release, 3000 * time.Millisecond)
		return
	}
	if kind == .Text {
		_ = ws_send(ws, string(data))
	}
}

@(private)
ws_queue_close :: proc(ws: ^Ws(Ws_Queue_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

@(test)
test_ws_job_queue_has_a_byte_limit :: proc(t: ^testing.T) {
	app := app_init(Ws_Queue_State, Ws_Queue_State{})
	defer app_destroy(&app)
	ws(&app, "/ws", Ws_Handlers(Ws_Queue_State){
		open = ws_queue_open, message = ws_queue_message, close = ws_queue_close,
	})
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
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "hold")))
	start := time.tick_now()
	for sync.atomic_load(&app.state.holds) == 0 && time.tick_since(start) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.holds), 1)
	testing.expect(t, app.state.have, "handle captured")
	big_text := strings.repeat("a", 64 * 1024)
	defer delete(big_text)
	accepted_posts, refused_posts := 0, 0
	for _ in 0 ..< 80 {
		if ws_post(app.state.handle, big_text) {
			accepted_posts += 1
		} else {
			refused_posts += 1
		}
	}
	testing.expect(t, accepted_posts >= 1, "small queue accepted nothing")
	testing.expect(t, refused_posts >= 1, "ws_post did not refuse past the limit")
	accepted_pubs, refused_pubs := 0, 0
	for _ in 0 ..< 5000 {
		if ws_publish(&app, "topic", "x") {
			accepted_pubs += 1
		} else {
			refused_pubs += 1
			break
		}
	}
	testing.expect(t, accepted_pubs >= 1, "ws_publish queued nothing")
	testing.expect(t, refused_pubs >= 1, "ws_publish did not refuse past the limit")
	sync.sema_post(&app.state.release)
	time.sleep(20 * time.Millisecond)
}

// ---------------- fault 8: refusals go through the error handler ----------------

@(private)
Ws_Refuse_State :: struct {
	calls:    int,
	statuses: [8]u16,
	n:        int,
}

@(private)
ws_refuse_open :: proc(ws: ^Ws(Ws_Refuse_State)) {
	_ = ws
}

@(private)
ws_refuse_message :: proc(ws: ^Ws(Ws_Refuse_State), kind: Ws_Kind, data: []u8) {
	_ = ws
	_ = kind
	_ = data
}

@(private)
ws_refuse_error :: proc(c: ^Ctx(Ws_Refuse_State), e: Http_Error) -> Res {
	st := c.app
	st.calls += 1
	if st.n < len(st.statuses) {
		st.statuses[st.n] = e.status
		st.n += 1
	}
	return text(e.status, "handled")
}

@(private)
ws_refuse_raw :: proc(t: ^testing.T, port: int, request: string) -> (status: int, head: string) {
	c, ok := ws_test_dial(t, port)
	if !ok {
		return 0, ""
	}
	defer ws_test_close(&c)
	testing.expect(t, ws_test_send_str(&c, request))
	buf: [2048]u8
	text, hok := ws_test_head(&c, buf[:])
	head = strings.clone(text)
	if hok && len(text) >= 12 {
		for ch in text[9:12] {
			status = status * 10 + int(ch - '0')
		}
	}
	return status, head
}

@(test)
test_ws_refusals_use_the_error_handler :: proc(t: ^testing.T) {
	app := app_init(Ws_Refuse_State, Ws_Refuse_State{})
	defer app_destroy(&app)
	on_error(&app, ws_refuse_error)
	handlers := Ws_Handlers(Ws_Refuse_State){open = ws_refuse_open, message = ws_refuse_message}
	ws(&app, "/ws", handlers, Ws_Options{origins = []string{"https://app.example"}})
	ws(&app, "/limited", handlers, Ws_Options{max_connections = 1})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// Plain request: 426 with Upgrade: websocket, from the error handler.
	status, head := ws_refuse_raw(t, rs.port, "GET /ws HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, status, 426)
	testing.expect(t, strings.contains(head, "Upgrade: websocket"), "Upgrade header")
	testing.expect(t, strings.contains(head, "Content-Length: 7"), "error handler answer")
	delete(head)
	// Wrong version: 426 with Sec-WebSocket-Version: 13.
	req := fmt.aprintf("GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 8\r\n\r\n", WS_TEST_KEY)
	status, head = ws_refuse_raw(t, rs.port, req)
	delete(req)
	testing.expect_value(t, status, 426)
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Version: 13"), "version header")
	testing.expect(t, strings.contains(head, "Content-Length: 7"), "error handler answer")
	delete(head)
	// Broken upgrade: 400.
	status, head = ws_refuse_raw(t, rs.port, "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n\r\n")
	testing.expect_value(t, status, 400)
	testing.expect(t, strings.contains(head, "Content-Length: 7"), "error handler answer")
	delete(head)
	// Foreign origin: 403.
	req = ws_test_upgrade_request("/ws", "Origin: https://evil.example\r\n")
	status, head = ws_refuse_raw(t, rs.port, req)
	delete(req)
	testing.expect_value(t, status, 403)
	testing.expect(t, strings.contains(head, "Content-Length: 7"), "error handler answer")
	delete(head)
	// Over max_connections: 503.
	c, h, ok := ws_test_open(t, rs.port, "/limited")
	defer delete(h)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	req = ws_test_upgrade_request("/limited")
	status, head = ws_refuse_raw(t, rs.port, req)
	delete(req)
	testing.expect_value(t, status, 503)
	testing.expect(t, strings.contains(head, "Content-Length: 7"), "error handler answer")
	delete(head)
	testing.expect_value(t, app.state.calls, 5)
	testing.expect_value(t, app.state.statuses[0], u16(426))
	testing.expect_value(t, app.state.statuses[1], u16(426))
	testing.expect_value(t, app.state.statuses[2], u16(400))
	testing.expect_value(t, app.state.statuses[3], u16(403))
	testing.expect_value(t, app.state.statuses[4], u16(503))
}

// ---------------- faults 1 and 2: app-owned loop state and handle lifetime ----------------

@(private)
Ws_Restart_State :: struct {
	handle: Ws_Handle(Ws_Restart_State),
	have:   bool,
	opens:  int,
	closes: int,
}

@(private)
ws_restart_open :: proc(ws: ^Ws(Ws_Restart_State)) {
	ws.app.opens += 1
	ws.app.handle = ws_handle(ws)
	ws.app.have = true
}

@(private)
ws_restart_message :: proc(ws: ^Ws(Ws_Restart_State), kind: Ws_Kind, data: []u8) {
	if kind == .Text {
		_ = ws_send(ws, string(data))
	}
}

@(private)
ws_restart_close :: proc(ws: ^Ws(Ws_Restart_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

@(test)
test_ws_restart_and_handle_lifetime :: proc(t: ^testing.T) {
	app := app_init(Ws_Restart_State, Ws_Restart_State{})
	defer app_destroy(&app)
	ws(&app, "/ws", Ws_Handlers(Ws_Restart_State){
		open = ws_restart_open, message = ws_restart_message, close = ws_restart_close,
	})
	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "first start failed: %v", err)
	if err != .None {
		return
	}
	c, head, ok := ws_test_open(t, rs.port, "/ws")
	defer delete(head)
	if !ok {
		stop(&rs)
		return
	}
	for !app.state.have {
		time.sleep(time.Millisecond)
	}
	old_handle := app.state.handle
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "one")))
	ws_test_expect_text(t, &c, "one")
	ws_test_close(&c)
	stop(&rs)
	for _ in 0 ..< 200 {
		if app.state.closes >= 1 {
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, app.state.closes, 1)
	// After stop the old handle is safe and refuses work.
	testing.expect(t, !ws_post(old_handle, "late"), "handle of a stopped loop accepted a post")
	// The same app starts again with fresh loops and handles.
	rs2, err2 := start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err2 == .None, "second start failed: %v", err2)
	if err2 != .None {
		return
	}
	defer stop(&rs2)
	app.state.have = false
	c2, head2, ok2 := ws_test_open(t, rs2.port, "/ws")
	defer delete(head2)
	if !ok2 {
		return
	}
	defer ws_test_close(&c2)
	for !app.state.have {
		time.sleep(time.Millisecond)
	}
	new_handle := app.state.handle
	testing.expect(t, !ws_post(old_handle, "still late"), "old handle accepted after restart")
	testing.expect(t, ws_post(new_handle, "two"), "new handle refused")
	ws_test_expect_text(t, &c2, "two")
}
