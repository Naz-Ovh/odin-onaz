package ono

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

// ---------------- fault 1: state stays valid until the loop turn ends ----------------

@(private)
Ws_Uaf_In :: struct {
	name: string `json:"name"`,
}

@(private)
Ws_Uaf_State :: struct {
	done:          int,
	closes:        int,
	closes_inside: int,
	armed:         int,
	leaves:        int,
	send_closed:   bool,
	binary_closed: bool,
	join_false:    bool,
	leave_false:   bool,
	batch_false:   bool,
	param_ok:      bool,
	path_ok:       bool,
	arena_ok:      bool,
	json_ok:       bool,
	arena_text:    string,
	json_name:     string,
}

@(private)
ws_uaf_open :: proc(ws: ^Ws(Ws_Uaf_State)) {
	text, terr := strings.clone("arena-text", ws_arena(ws))
	if terr == nil {
		ws.app.arena_text = text
	}
}

@(private)
ws_uaf_message :: proc(ws: ^Ws(Ws_Uaf_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	st := ws.app
	if string(data) != "boom" {
		return
	}
	parsed: Ws_Uaf_In
	_ = ws_read_json(ws, transmute([]u8)string(`{"name":"ada"}`), &parsed)
	st.json_name = parsed.name
	// A failed loop write closes the socket inline; loop.close is that call.
	loop.close(ws._loop.lp, ws._conn.sock)
	st.closes_inside = st.closes
	st.send_closed = ws_send(ws, "after") == .Closed
	st.binary_closed = ws_send_binary(ws, transmute([]u8)string("after")) == .Closed
	st.join_false = !ws_join(ws, "topic")
	st.leave_false = !ws_leave(ws, "topic")
	st.batch_false = !ws_batch_begin(ws)
	ws_close(ws, 1000, "again")
	value, ok := ws_param(ws, "name")
	st.param_ok = ok && value == "bob"
	st.path_ok = ws.path == "/u/bob"
	st.arena_ok = st.arena_text == "arena-text"
	st.json_ok = st.json_name == "ada"
	sync.atomic_store(&st.done, 1)
}

@(private)
ws_uaf_close :: proc(ws: ^Ws(Ws_Uaf_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

@(test)
test_ws_closed_state_valid_until_turn_end :: proc(t: ^testing.T) {
	app := app_init(Ws_Uaf_State, Ws_Uaf_State{})
	defer app_destroy(&app)
	ws(&app, "/u/:name", Ws_Handlers(Ws_Uaf_State){
		open = ws_uaf_open, message = ws_uaf_message, close = ws_uaf_close,
	})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/u/bob")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "boom")))
	for _ in 0 ..< 400 {
		if sync.atomic_load(&app.state.done) == 1 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.done), 1)
	testing.expect_value(t, app.state.closes, 1)
	testing.expect_value(t, app.state.closes_inside, 1)
	testing.expect(t, app.state.send_closed, "send after close is Closed")
	testing.expect(t, app.state.binary_closed, "binary send after close is Closed")
	testing.expect(t, app.state.join_false, "join after close is false")
	testing.expect(t, app.state.leave_false, "leave after close is false")
	testing.expect(t, app.state.batch_false, "batch after close is false")
	testing.expect(t, app.state.param_ok, "param valid after close in same turn")
	testing.expect(t, app.state.path_ok, "path valid after close in same turn")
	testing.expect(t, app.state.arena_ok, "ws_arena text valid after close in same turn")
	testing.expect(t, app.state.json_ok, "ws_read_json text valid after close in same turn")
}

// ---------------- fault 1 in ws_room_handle_open ----------------

@(private)
ws_uaf_room_join :: proc(ws: ^Ws(Ws_Uaf_State)) -> bool {
	if sync.atomic_load(&ws.app.armed) == 1 {
		loop.close(ws._loop.lp, ws._conn.sock)
	}
	return true
}

@(private)
ws_uaf_room_leave :: proc(ws: ^Ws(Ws_Uaf_State)) {
	ws.app.leaves += 1
}

@(test)
test_ws_room_open_close_in_join_stops :: proc(t: ^testing.T) {
	app := app_init(Ws_Uaf_State, Ws_Uaf_State{})
	defer app_destroy(&app)
	ws_room(&app, "/r/:room", Ws_Room(Ws_Uaf_State){
		join = ws_uaf_room_join, leave = ws_uaf_room_leave, history = 5,
	})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	topic := "/r/lobby"
	a, head_a, ok_a := ws_test_open(t, rs.port, topic)
	defer delete(head_a)
	if !ok_a {
		return
	}
	defer ws_test_close(&a)
	testing.expect(t, ws_room_wait_count(&app, topic, 1), "seed member")
	buf: [64]u8
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], "m1")))
	ws_test_expect_text(t, &a, "m1")
	sync.atomic_store(&app.state.armed, 1)
	b, ok_b := ws_test_dial(t, rs.port)
	if ok_b {
		req := ws_test_upgrade_request(topic)
		defer delete(req)
		testing.expect(t, ws_test_send_str(&b, req))
		_, rok := ws_test_byte(&b)
		testing.expect(t, !rok, "boom connection closes instead of getting history")
		ws_test_close(&b)
	}
	testing.expect_value(t, ws_room_count(&app, topic), 1)
	testing.expect_value(t, app.state.leaves, 0)
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], "m2")))
	ws_test_expect_text(t, &a, "m2")
}

// ---------------- fault 2: room kept while a publication waits ----------------

@(private)
Ws_Uaf_Room_State :: struct {
	holds:   int,
	release: sync.Sema,
}

@(private)
ws_uaf_hold_message :: proc(ws: ^Ws(Ws_Uaf_Room_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	if string(data) == "hold" {
		sync.atomic_store(&ws.app.holds, 1)
		_ = sync.sema_wait_with_timeout(&ws.app.release, 5000 * time.Millisecond)
	}
}

@(private)
ws_uaf_room_len :: proc(app: ^App(Ws_Uaf_Room_State)) -> int {
	sync.mutex_lock(&app._ws.rooms_mu)
	n := len(app._ws.rooms)
	sync.mutex_unlock(&app._ws.rooms_mu)
	return n
}

@(test)
test_ws_room_kept_while_publication_waits :: proc(t: ^testing.T) {
	app := app_init(Ws_Uaf_Room_State, Ws_Uaf_Room_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Ws_Uaf_Room_State){history = 5, keep_seconds = 1})
	ws(&app, "/hold", Ws_Handlers(Ws_Uaf_Room_State){message = ws_uaf_hold_message})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	topic := "/chat/lobby"
	a, head_a, ok_a := ws_test_open(t, rs.port, topic)
	defer delete(head_a)
	if !ok_a {
		return
	}
	testing.expect(t, ws_room_wait_count(&app, topic, 1), "room member")
	ws_test_close(&a)
	testing.expect(t, ws_room_wait_count(&app, topic, 0), "room empty")
	h, head_h, ok_h := ws_test_open(t, rs.port, "/hold")
	defer delete(head_h)
	if !ok_h {
		return
	}
	defer ws_test_close(&h)
	buf: [64]u8
	testing.expect(t, ws_test_send(&h, ws_test_masked_text(buf[:], "hold")))
	for _ in 0 ..< 400 {
		if sync.atomic_load(&app.state.holds) == 1 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.holds), 1)
	testing.expect(t, ws_publish_json(&app, topic, Ws_Uaf_In{name = "queued"}), "publication queued")
	time.sleep(1100 * time.Millisecond)
	ws_rooms_sweep(rs.workers[0].ws)
	testing.expect_value(t, ws_uaf_room_len(&app), 1)
	sync.sema_post(&app.state.release)
	for _ in 0 ..< 400 {
		ws_rooms_sweep(rs.workers[0].ws)
		if ws_uaf_room_len(&app) == 0 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, ws_uaf_room_len(&app), 0)
}
