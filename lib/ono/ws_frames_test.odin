package ono

import "core:testing"
import "core:time"
import wc "onaz:net/ws/codec"

@(test)
test_ws_fragments_ping_and_control_frames :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/echo", ws_basic_handlers())
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/echo")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	// A fragmented message with a ping between its two fragments.
	buf: [128]u8
	n := len(ws_test_masked_ex(buf[:], .Text, transmute([]u8)string("he"), false))
	testing.expect(t, ws_test_send(&c, buf[:n]))
	pong := len(ws_test_masked_frame(buf[:], .Ping, transmute([]u8)string("p")))
	testing.expect(t, ws_test_send(&c, buf[:pong]))
	payload: [64]u8
	opcode, pn, _, _, rok := ws_test_read_frame(&c, payload[:])
	testing.expect(t, rok && opcode == 10 && string(payload[:pn]) == "p", "pong arrives between fragments")
	n = len(ws_test_masked_ex(buf[:], .Continuation, transmute([]u8)string("llo"), true))
	testing.expect(t, ws_test_send(&c, buf[:n]))
	ws_test_expect_text(t, &c, "hello")
	// A pong from the client is accepted and ignored.
	pong2 := len(ws_test_masked_frame(buf[:], .Pong, transmute([]u8)string("x")))
	testing.expect(t, ws_test_send(&c, buf[:pong2]))
	text_frame := len(ws_test_masked_text(buf[:], "ok"))
	testing.expect(t, ws_test_send(&c, buf[:text_frame]))
	ws_test_expect_text(t, &c, "ok")
}

@(test)
test_ws_wrong_mask_too_large_and_bad_utf8 :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/small", ws_basic_handlers(), Ws_Options{max_message = 16})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// An unmasked client frame is a protocol error: close 1002.
	c, head, ok := ws_test_open(t, rs.port, "/small")
	defer delete(head)
	if !ok {
		return
	}
	unmasked: [64]u8
	un_len, _ := wc.encode_frame_ex(unmasked[:], .Text, transmute([]u8)string("hi"), true, false, {}, false)
	testing.expect(t, ws_test_send(&c, unmasked[:un_len]))
	testing.expect_value(t, ws_test_expect_close(t, &c), 1002)
	ws_test_close(&c)
	// A message over the route limit closes with 1009.
	c2, head2, ok2 := ws_test_open(t, rs.port, "/small")
	defer delete(head2)
	if !ok2 {
		return
	}
	buf: [128]u8
	long := len(ws_test_masked_text(buf[:], "this message is too long"))
	testing.expect(t, ws_test_send(&c2, buf[:long]))
	testing.expect_value(t, ws_test_expect_close(t, &c2), 1009)
	ws_test_close(&c2)
	// Text that is not UTF-8 closes with 1007.
	c3, head3, ok3 := ws_test_open(t, rs.port, "/small")
	defer delete(head3)
	if !ok3 {
		return
	}
	bad := []u8{0xff, 0xfe}
	bad_len := len(ws_test_masked_frame(buf[:], .Text, bad))
	testing.expect(t, ws_test_send(&c3, buf[:bad_len]))
	testing.expect_value(t, ws_test_expect_close(t, &c3), 1007)
	ws_test_close(&c3)
}

@(test)
test_ws_close_from_server_and_client_that_vanishes :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true, server_close = true})
	defer app_destroy(&app)
	ws(&app, "/echo", ws_basic_handlers())
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// The server starts the close handshake; the client answers; close runs once.
	c, head, ok := ws_test_open(t, rs.port, "/echo")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	buf: [128]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "close")))
	testing.expect_value(t, ws_test_expect_close(t, &c), 4000)
	reply := []u8{0x0f, 0xa0}
	n := len(ws_test_masked_frame(buf[:], .Close, reply))
	testing.expect(t, ws_test_send(&c, buf[:n]))
	testing.expect(t, ws_basic_wait_closed(&app.state, 1), "close callback ran")
	testing.expect_value(t, app.state.closes, 1)
	ws_test_close(&c)
	// A client that vanishes without a close frame gets 1006 once.
	c2, head2, ok2 := ws_test_open(t, rs.port, "/echo")
	defer delete(head2)
	if !ok2 {
		return
	}
	ws_test_close(&c2)
	testing.expect(t, ws_basic_wait_closed(&app.state, 2), "close callback ran for vanished client")
	testing.expect_value(t, app.state.closes, 2)
	testing.expect_value(t, app.state.last_code, u16(1006))
}

@(test)
test_ws_and_plain_http_on_one_port :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/ws", ws_basic_handlers())
	get(&app, "/health", ws_test_health)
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
	buf: [128]u8
	for i in 0 ..< 4 {
		status, body := ws_test_http_get(t, rs.port, "/health")
		testing.expect_value(t, status, 200)
		testing.expect_value(t, body, "ok")
		delete(body)
		testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "ping")))
		ws_test_expect_text(t, &c, "ping")
		_ = i
	}
	for _ in 0 ..< 100 {
		if app.state.messages == 4 {
			break
		}
		time.sleep(time.Millisecond)
	}
}

@(private)
ws_test_health :: proc(c: ^Ctx(Ws_Basic_State)) -> Res {
	return text(200, "ok")
}
