package ono

import "core:testing"
import "core:time"

@(private)
Ws_Frame_State :: struct {
	app:     ^App(Ws_Frame_State),
	frame:   Ws_Frame,
	have:    bool,
	conn_ok: bool,
	closes:  int,
}

@(private)
ws_frame_open :: proc(ws: ^Ws(Ws_Frame_State)) {
	st := ws.app
	st.conn_ok = ws_conn(ws) != nil
	frame, ok := ws_frame_make(st.app, .Text, transmute([]u8)string("sent-once"))
	if ok {
		st.frame = frame
		st.have = true
	}
}

@(private)
ws_frame_message :: proc(ws: ^Ws(Ws_Frame_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	_ = data
	st := ws.app
	if !st.have {
		return
	}
	if ws_batch_begin(ws) {
		_ = ws_send_frame(ws, st.frame)
		_ = ws_send_frame(ws, st.frame)
		ws_batch_end(ws)
	}
}

@(private)
ws_frame_close :: proc(ws: ^Ws(Ws_Frame_State), code: u16, reason: string) {
	_ = code
	_ = reason
	st := ws.app
	if st.have {
		ws_frame_free(st.frame)
		st.have = false
	}
	st.closes += 1
}

@(test)
test_ws_raw_frame_make_send_and_batch :: proc(t: ^testing.T) {
	app := app_init(Ws_Frame_State, Ws_Frame_State{})
	defer app_destroy(&app)
	app.state.app = &app
	ws(&app, "/raw", Ws_Handlers(Ws_Frame_State){
		open = ws_frame_open, message = ws_frame_message, close = ws_frame_close,
	})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	// A frame of invalid UTF-8 text is refused.
	bad, bad_ok := ws_frame_make(&app, .Text, []u8{0xff, 0xfe})
	testing.expect(t, !bad_ok, "invalid UTF-8 text made a frame")
	ws_frame_free(bad)
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/raw")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	frame: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(frame[:], "go")))
	ws_test_expect_text(t, &c, "sent-once")
	ws_test_expect_text(t, &c, "sent-once")
	testing.expect(t, app.state.conn_ok, "ws_conn returned the engine Conn")
}

@(private)
Ws_RawPub_State :: struct {
	opens: int,
}

@(private)
ws_rawpub_open :: proc(ws: ^Ws(Ws_RawPub_State)) {
	ws.app.opens += 1
	_ = ws_join(ws, "raw")
}

@(private)
ws_rawpub_message :: proc(ws: ^Ws(Ws_RawPub_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	_ = ws_publish_from(ws, "raw", string(data))
}

@(test)
test_ws_publish_from_and_publish_frame :: proc(t: ^testing.T) {
	app := app_init(Ws_RawPub_State, Ws_RawPub_State{})
	defer app_destroy(&app)
	ws(&app, "/pub", Ws_Handlers(Ws_RawPub_State){open = ws_rawpub_open, message = ws_rawpub_message})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	a, head_a, ok_a := ws_test_open(t, rs.port, "/pub")
	b, head_b, ok_b := ws_test_open(t, rs.port, "/pub")
	defer delete(head_a)
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	start := time.tick_now()
	for app.state.opens < 2 && time.tick_since(start) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, app.state.opens, 2)
	frame_buf: [64]u8
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(frame_buf[:], "a1")))
	ws_test_expect_text(t, &b, "a1")
	testing.expect(t, ws_test_send(&b, ws_test_masked_text(frame_buf[:], "b1")))
	ws_test_expect_text(t, &a, "b1")
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(frame_buf[:], "a2")))
	ws_test_expect_text(t, &b, "a2")
	// A frame made once and published from another thread reaches all subscribers.
	shared, sok := ws_frame_make(&app, .Text, transmute([]u8)string("shared"))
	testing.expect(t, sok, "frame made")
	testing.expect(t, ws_publish_frame(&app, "raw", shared))
	ws_frame_free(shared)
	ws_test_expect_text(t, &a, "shared")
	ws_test_expect_text(t, &b, "shared")
}
