package ono

import "core:fmt"
import "core:testing"
import "core:time"

@(private)
ws_room_wait_count :: proc(app: ^App($S), topic: string, want: int) -> bool {
	for _ in 0 ..< 400 {
		if ws_room_count(app, topic) == want {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return ws_room_count(app, topic) == want
}

@(private)
Ws_Chat_State :: struct {
	path: string,
}

@(test)
test_ws_room_chat_history_and_counts :: proc(t: ^testing.T) {
	app := app_init(Ws_Chat_State, Ws_Chat_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Ws_Chat_State){history = 3})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	topic := "/chat/lobby"
	a, head_a, ok_a := ws_test_open(t, rs.port, topic)
	b, head_b, ok_b := ws_test_open(t, rs.port, topic)
	defer delete(head_a)
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, topic, 2), "two members")
	other, head_o, ok_o := ws_test_open(t, rs.port, "/chat/other")
	defer delete(head_o)
	defer if ok_o {
		ws_test_close(&other)
	}
	if ok_o {
		testing.expect(t, ws_room_wait_count(&app, "/chat/other", 1), "other room member")
	}
	buf: [64]u8
	texts := [?]string{"m1", "m2", "m3", "m4"}
	for text in texts {
		testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], text)))
		ws_test_expect_text(t, &a, text)
		ws_test_expect_text(t, &b, text)
	}
	c, head_c, ok_c := ws_test_open(t, rs.port, topic)
	defer delete(head_c)
	if !ok_c {
		return
	}
	defer ws_test_close(&c)
	// The new member gets the last three messages first, in order and without duplicates.
	ws_test_expect_text(t, &c, "m2")
	ws_test_expect_text(t, &c, "m3")
	ws_test_expect_text(t, &c, "m4")
	testing.expect(t, ws_room_wait_count(&app, topic, 3), "three members")
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], "m5")))
	ws_test_expect_text(t, &a, "m5")
	ws_test_expect_text(t, &b, "m5")
	ws_test_expect_text(t, &c, "m5")
	// The other room stayed apart.
	testing.expect_value(t, ws_room_count(&app, "/chat/other"), 1)
	ws_test_close(&c)
	testing.expect(t, ws_room_wait_count(&app, topic, 2), "member count drops on close")
}

@(private)
ws_test_read_big :: proc(t: ^testing.T, c: ^Ws_Test_Cli, buf: []u8) -> (n: int, ok: bool) {
	opcode, got, _, _, rok := ws_test_read_frame(c, buf)
	testing.expect(t, rok && opcode == 1, "big text frame")
	return got, rok
}

@(test)
test_ws_room_history_byte_limit :: proc(t: ^testing.T) {
	app := app_init(Ws_Chat_State, Ws_Chat_State{})
	defer app_destroy(&app)
	ws_room(&app, "/big/:room", Ws_Room(Ws_Chat_State){history = 10})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	topic := "/big/room"
	a, head_a, ok_a := ws_test_open(t, rs.port, topic)
	defer delete(head_a)
	if !ok_a {
		return
	}
	defer ws_test_close(&a)
	testing.expect(t, ws_room_wait_count(&app, topic, 1), "one member")
	payload: [24 * 1024]u8
	frame_buf: [24 * 1024 + 32]u8
	echo: [24 * 1024]u8
	letters := [?]u8{'a', 'b', 'c'}
	for ch in letters {
		for i in 0 ..< len(payload) {
			payload[i] = ch
		}
		frame := ws_test_masked_frame(frame_buf[:], .Text, payload[:])
		testing.expect(t, ws_test_send(&a, frame))
		n, ok := ws_test_read_big(t, &a, echo[:])
		testing.expect(t, ok && n == len(payload) && echo[0] == ch, "echo of big message")
	}
	b, head_b, ok_b := ws_test_open(t, rs.port, topic)
	defer delete(head_b)
	if !ok_b {
		return
	}
	defer ws_test_close(&b)
	// Three messages are 72 KiB, over the 64 KiB byte limit: only b and c remain.
	for ch in ([2]u8{'b', 'c'}) {
		n, ok := ws_test_read_big(t, &b, echo[:])
		testing.expect(t, ok && n == len(payload) && echo[0] == ch, "replayed byte-limited history")
	}
}

@(private)
Ws_Room_Cb_State :: struct {
	joins:  int,
	leaves: int,
}

@(private)
ws_room_cb_topic :: proc(ws: ^Ws(Ws_Room_Cb_State)) -> string {
	_ = ws
	return "all"
}

@(private)
ws_room_cb_join :: proc(ws: ^Ws(Ws_Room_Cb_State)) -> bool {
	if ws.path == "/c/blocked" {
		return false
	}
	ws.app.joins += 1
	return true
}

@(private)
ws_room_cb_message :: proc(ws: ^Ws(Ws_Room_Cb_State), text: string) -> (string, bool) {
	_ = ws
	if text == "drop" {
		return "", false
	}
	if text == "hi" {
		return "HELLO", true
	}
	return text, true
}

@(private)
ws_room_cb_leave :: proc(ws: ^Ws(Ws_Room_Cb_State)) {
	ws.app.leaves += 1
}

@(test)
test_ws_room_callbacks_topic_no_echo_and_refusal :: proc(t: ^testing.T) {
	app := app_init(Ws_Room_Cb_State, Ws_Room_Cb_State{})
	defer app_destroy(&app)
	ws_room(&app, "/c/:name", Ws_Room(Ws_Room_Cb_State){
		topic   = ws_room_cb_topic,
		join    = ws_room_cb_join,
		message = ws_room_cb_message,
		leave   = ws_room_cb_leave,
		history = 5,
		no_echo = true,
	})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// A member that the join callback refuses gets a Close frame with 1008.
	blocked, head_bl, ok_bl := ws_test_open(t, rs.port, "/c/blocked")
	defer delete(head_bl)
	if ok_bl {
		testing.expect_value(t, ws_test_expect_close(t, &blocked), 1008)
		ws_test_close(&blocked)
	}
	testing.expect_value(t, ws_room_count(&app, "all"), 0)
	a, head_a, ok_a := ws_test_open(t, rs.port, "/c/a")
	b, head_b, ok_b := ws_test_open(t, rs.port, "/c/b")
	defer delete(head_a)
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "all", 2), "two members on one topic")
	testing.expect_value(t, app.state.joins, 2)
	buf: [64]u8
	// no_echo: the sender does not get its message, the other member does.
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], "hi")))
	ws_test_expect_text(t, &b, "HELLO")
	testing.expect(t, ws_test_send(&b, ws_test_masked_text(buf[:], "plain")))
	ws_test_expect_text(t, &a, "plain")
	// A message dropped by the callback reaches nobody and stays out of history.
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], "drop")))
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], "last")))
	ws_test_expect_text(t, &b, "last")
	// A new member sees only the kept messages, not the dropped one.
	c, head_c, ok_c := ws_test_open(t, rs.port, "/c/c")
	defer delete(head_c)
	if ok_c {
		ws_test_expect_text(t, &c, "HELLO")
		ws_test_expect_text(t, &c, "plain")
		ws_test_expect_text(t, &c, "last")
		ws_test_close(&c)
	}
	ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "all", 1), "one member left")
	testing.expect_value(t, app.state.leaves, 2)
	ws_test_close(&a)
	testing.expect(t, ws_room_wait_count(&app, "all", 0), "all left")
	testing.expect_value(t, app.state.leaves, 3)
}

// ---------------- JSON helpers ----------------

@(private)
Ws_Json_In :: struct {
	name: string `json:"name"`,
}

@(private)
Ws_Json_State :: struct {
	parsed: bool,
}

@(private)
ws_json_room_message :: proc(ws: ^Ws(Ws_Json_State), text: string) -> (string, bool) {
	v: Ws_Json_In
	if !ws_read_json(ws, transmute([]u8)text, &v) {
		return "", false
	}
	ws.app.parsed = true
	if v.name == "ada" {
		return "{\"ok\":\"ada\"}", true
	}
	return "{\"ok\":\"no\"}", true
}

@(private)
ws_json_message :: proc(ws: ^Ws(Ws_Json_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	v: Ws_Json_In
	if !ws_read_json(ws, data, &v) {
		return
	}
	_ = ws_send_json(ws, struct{Hi: string `json:"hi"`}{Hi = v.name})
}

@(test)
test_ws_json_helpers_and_publish_json :: proc(t: ^testing.T) {
	app := app_init(Ws_Json_State, Ws_Json_State{})
	defer app_destroy(&app)
	ws_room(&app, "/j/:room", Ws_Room(Ws_Json_State){message = ws_json_room_message, history = 5})
	ws(&app, "/direct", Ws_Handlers(Ws_Json_State){message = ws_json_message})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	a, head_a, ok_a := ws_test_open(t, rs.port, "/j/r")
	b, head_b, ok_b := ws_test_open(t, rs.port, "/j/r")
	defer delete(head_a)
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "/j/r", 2), "json room members")
	frame: [128]u8
	input := `{"name":"ada"}`
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(frame[:], input)))
	ws_test_expect_text(t, &b, `{"ok":"ada"}`)
	ws_test_expect_text(t, &a, `{"ok":"ada"}`)
	testing.expect(t, app.state.parsed, "ws_read_json parsed")
	// Publishing JSON from another thread reaches the room and joins its history.
	testing.expect(t, ws_publish_json(&app, "/j/r", Ws_Json_In{name = "bob"}))
	ws_test_expect_text(t, &a, `{"name":"bob"}`)
	ws_test_expect_text(t, &b, `{"name":"bob"}`)
	c, head_c, ok_c := ws_test_open(t, rs.port, "/j/r")
	defer delete(head_c)
	if ok_c {
		ws_test_expect_text(t, &c, `{"ok":"ada"}`)
		ws_test_expect_text(t, &c, `{"name":"bob"}`)
		ws_test_close(&c)
	}
	// ws_send_json sends a JSON text message.
	d, head_d, ok_d := ws_test_open(t, rs.port, "/direct")
	defer delete(head_d)
	if ok_d {
		defer ws_test_close(&d)
		testing.expect(t, ws_test_send(&d, ws_test_masked_frame(frame[:], .Text, transmute([]u8)string(`{"name":"eve"}`))))
		ws_test_expect_text(t, &d, `{"hi":"eve"}`)
	}
}

// ---------------- numeric params ----------------

@(private)
ws_num_message :: proc(ws: ^Ws(Ws_Json_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	_ = data
	i, iok := ws_param_i64(ws, "i")
	u, uok := ws_param_u64(ws, "u")
	buf: [96]u8
	text := fmt.bprintf(buf[:], "%d:%v:%d:%v", i, iok, u, uok)
	_ = ws_send(ws, text)
}

@(test)
test_ws_param_numbers :: proc(t: ^testing.T) {
	app := app_init(Ws_Json_State, Ws_Json_State{})
	defer app_destroy(&app)
	ws(&app, "/n/:i/:u", Ws_Handlers(Ws_Json_State){message = ws_num_message})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/n/-12/34")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	frame: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(frame[:], "x")))
	ws_test_expect_text(t, &c, "-12:true:34:true")
}
