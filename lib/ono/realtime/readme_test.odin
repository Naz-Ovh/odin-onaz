package realtime

import "core:testing"
import "core:time"
import "onaz:ono"

// The examples of README.md: the complete program, compiled and run here.

// Rd_State is the app state of the README program.
Rd_State :: struct {
	name: string,
}

// Rd_Conn is the per-connection data of the README program.
Rd_Conn :: struct {
	moves: int,
}

// Rd_Move is one move of the README program.
Rd_Move :: struct {
	x: i32,
	y: i32,
}

// Rd_Moved is the acknowledgement of the README program.
Rd_Moved :: struct {
	x: i32,
	y: i32,
}

// Rd_Save is one save question of the README program.
Rd_Save :: struct {
	text: string,
}

// Rd_Saved is the answer of the README program.
Rd_Saved :: struct {
	text: string,
}

// rd_opened is the open callback of the README program.
rd_opened :: proc(ws: ^ono.Ws(Rd_State)) {
	conn := data(ws, Rd_Conn)
	_ = conn
}

// rd_closed is the close callback of the README program.
rd_closed :: proc(ws: ^ono.Ws(Rd_State), code: u16, reason: string) {
	_ = ws
	_ = code
	_ = reason
}

// rd_on_move doubles one move and counts it per connection in the README program.
rd_on_move :: proc(ws: ^ono.Ws(Rd_State), m: Rd_Move) {
	conn := data(ws, Rd_Conn)
	if conn != nil {
		conn.moves += 1
		_ = emit(ws, "moved", Rd_Moved{x = m.x * 2, y = m.y * 2})
	}
}

// rd_on_save echoes one save text in the README program.
rd_on_save :: proc(ws: ^ono.Ws(Rd_State), m: Rd_Save) -> (Rd_Saved, Error) {
	_ = ws
	return Rd_Saved{text = m.text}, {}
}

// Rd_Price is the price payload of the README topics program.
Rd_Price :: struct {
	at:    i64,
	cents: i64,
}

// rd_price_opened joins the AAPL topic in the README topics program.
rd_price_opened :: proc(ws: ^ono.Ws(Rd_State)) {
	_ = join(ws, "prices/AAPL")
}

// rd_price_tick is the unused incoming tick handler of the README topics program.
rd_price_tick :: proc(ws: ^ono.Ws(Rd_State), p: Rd_Price) {
	_ = ws
	_ = p
}

@(test)
test_realtime_readme_program :: proc(t: ^testing.T) {
	app := ono.app_init(Rd_State, Rd_State{name = "onaz"})
	defer ono.app_destroy(&app)
	events(&app, "/live/:id", Events(Rd_State) {
		on = {on("move", rd_on_move), ask("save", rd_on_save)},
		open = rd_opened,
		close = rd_closed,
		limit = {messages_per_second = 50, bytes_per_second = 64 * 1024, action = .Close},
	}, ono.Ws_Options{})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, loops = 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	c, ok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !ok {
		return
	}
	rt_send_text(t, &c, `{"event":"move","data":{"x":3,"y":4}}`)
	rt_expect_text(t, &c, `{"event":"moved","data":{"x":6,"y":8}}`)
	rt_send_text(t, &c, `{"id":1,"event":"save","data":{"text":"hi"}}`)
	rt_expect_text(t, &c, `{"id":1,"data":{"text":"hi"}}`)
}

@(test)
test_realtime_readme_topics_program :: proc(t: ^testing.T) {
	app := ono.app_init(Rd_State, Rd_State{name = "onaz"})
	defer ono.app_destroy(&app)
	topic(&app, "prices/*", Topic{history = 100, slow = .Newest})
	events(&app, "/live/:id", Events(Rd_State) {
		on = {on("tick", rd_price_tick)},
		open = rd_price_opened,
	})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, loops = 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	c, ok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !ok {
		return
	}
	testing.expect(t, publish(&app, "prices/AAPL", "tick", Rd_Price{at = 1, cents = 27155}, "AAPL"), "price publish")
	first := rt_next_text(t, &c)
	seq, sok := rt_field_u64(first, "seq")
	testing.expectf(t, sok && seq < 9007199254740992, "price sequence %d is usable", seq)
	testing.expect(t, publish(&app, "prices/AAPL", "tick", Rd_Price{at = 2, cents = 27156}, "AAPL"), "second price publish")
	rt_expect_tick_seq(t, &c, "prices/AAPL", seq + 1, `{"at":2,"cents":27156}`)
}

// Rd_Note is the note payload of the README users program.
Rd_Note :: struct {
	text: string,
}

// rd_user_opened identifies the connection as its path id in the README users program.
rd_user_opened :: proc(ws: ^ono.Ws(Rd_State)) {
	id, ok := ono.ws_param(ws, "id")
	if ok {
		_ = identify(ws, id)
	}
}

// rd_user_ping answers with the current user of the connection in the README users program.
rd_user_ping :: proc(ws: ^ono.Ws(Rd_State), n: Rd_Note) {
	_ = n
	_ = emit(ws, "pong", Rd_Note{text = user(ws)})
}

@(test)
test_realtime_readme_users_program :: proc(t: ^testing.T) {
	app := ono.app_init(Rd_State, Rd_State{name = "onaz"})
	defer ono.app_destroy(&app)
	events(&app, "/live/:id", Events(Rd_State) {
		on                   = {on("ping", rd_user_ping)},
		open                 = rd_user_opened,
		max_user_connections = 4,
	})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, loops = 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	c, ok := rt_open(t, rs.port, "/live/alice")
	defer rt_close_cli(&c)
	if !ok {
		return
	}
	rt_send_text(t, &c, `{"event":"ping","data":{"text":"hi"}}`)
	rt_expect_text(t, &c, `{"event":"pong","data":{"text":"alice"}}`)
	testing.expect_value(t, online(&app, "alice"), 1)
	testing.expect(t, publish_user(&app, "alice", "note", Rd_Note{text = "hello"}), "alice note")
	rt_expect_text(t, &c, `{"event":"note","data":{"text":"hello"}}`)
	testing.expectf(t, !publish_user(&app, "bob", "note", Rd_Note{text = "hello"}), "bob has nobody")
	u_client_close_now(&c)
	for _ in 0 ..< 400 {
		if online(&app, "alice") == 0 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, online(&app, "alice"), 0)
}

// Rd_Pres_Me is the presence value of the README presence program.
Rd_Pres_Me :: struct {
	name: string,
}

// rd_pres_opened identifies and joins the general room in the README presence program.
rd_pres_opened :: proc(ws: ^ono.Ws(Rd_State)) {
	id, ok := ono.ws_param(ws, "id")
	if !ok {
		ono.ws_close(ws, 1008, "no id")
		return
	}
	_ = identify(ws, id)
	_ = join_as(ws, "room/general", Rd_Pres_Me{name = id})
}

// rd_pres_set_name changes the presence value and acknowledges it in the README presence program.
rd_pres_set_name :: proc(ws: ^ono.Ws(Rd_State), n: Rd_Pres_Me) {
	if set_me(ws, "room/general", n) {
		_ = emit(ws, "named", n)
	}
}

@(test)
test_realtime_readme_presence_program :: proc(t: ^testing.T) {
	app := ono.app_init(Rd_State, Rd_State{})
	defer ono.app_destroy(&app)
	topic(&app, "room/*", Topic{presence = true})
	events(&app, "/live/:id", Events(Rd_State) {
		on = {on("set_name", rd_pres_set_name)},
		open = rd_pres_opened,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, loops = 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	c, ok := rt_open(t, rs.port, "/live/ada")
	defer rt_close_cli(&c)
	if !ok {
		return
	}
	rt_expect_text(t, &c, `{"event":"you","topic":"room/general","data":{"id":1}}`)
	rt_expect_text(t, &c, `{"event":"members","topic":"room/general","data":[{"id":1,"user":"ada","me":{"name":"ada"}}]}`)
	rt_send_text(t, &c, `{"event":"set_name","data":{"name":"ada2"}}`)
	rt_expect_text(t, &c, `{"event":"named","data":{"name":"ada2"}}`)
	rt_expect_text(t, &c, `{"event":"presence","topic":"room/general","data":{"joined":[],"changed":[{"id":1,"user":"ada","me":{"name":"ada2"}}],"left":[]}}`)
	list := members(&app, "room/general", context.allocator)
	testing.expect_value(t, len(list), 1)
	if len(list) == 1 {
		testing.expect_value(t, list[0].user, "ada")
		testing.expect_value(t, list[0].me, `{"name":"ada2"}`)
	}
	members_destroy(list, context.allocator)
}
