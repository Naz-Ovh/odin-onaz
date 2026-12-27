package ono

import "core:testing"

// The examples of the WebSocket section in README.md: every one is compiled here.

// The browser page of the 15-line chat example.
@(private)
README_BROWSER_PAGE :: `<input id="m" autofocus><pre id="log"></pre>
<script>
const ws = new WebSocket("ws://" + location.host + "/chat/lobby")
ws.onmessage = e => log.textContent += e.data + "\n"
m.onkeydown = e => {
  if (e.key === "Enter") { ws.send(m.value); m.value = "" }
}
</script>
`

// ---- Chat in 15 lines ----

Chat_State :: struct {
	joined: int,
}

// ---- Handlers and connection state ----

App_State :: struct {
	name: string,
}

Echo_Conn :: struct {
	room: string,
}

echo_open :: proc(ws: ^Ws(App_State)) {
	ws.data = new(Echo_Conn, ws_arena(ws))
}

echo_message :: proc(ws: ^Ws(App_State), kind: Ws_Kind, data: []u8) {
	conn := (^Echo_Conn)(ws.data)
	switch kind {
	case .Text:
		if room, ok := ws_param(ws, "room"); ok && conn != nil {
			conn.room = room // Decoded once, in the connection memory.
		}
		_ = ws_send(ws, string(data))
	case .Binary:
		_ = ws_send_binary(ws, data)
	}
}

echo_close :: proc(ws: ^Ws(App_State), code: u16, reason: string) {
	_ = ws
	_ = code
	_ = reason
}

// ---- Rooms and JSON ----

Room_State :: struct {
	app: ^App(Room_State),
}

Chat_Message :: struct {
	user: string,
	text: string,
}

Chat_Joined :: struct {
	room:    string,
	members: int,
}

room_join :: proc(ws: ^Ws(Room_State)) -> bool {
	return ws_basic_user(ws) != ""
}

welcome_open :: proc(ws: ^Ws(Room_State)) {
	_ = ws_send_json(ws, Chat_Joined{
		room    = ws.path,
		members = ws_room_count(ws.app.app, ws.path),
	})
}

room_message :: proc(ws: ^Ws(Room_State), text: string) -> (out: string, send: bool) {
	msg: Chat_Message
	if !ws_read_json(ws, transmute([]u8)text, &msg) || msg.text == "" {
		return "", false
	}
	return msg.text, true
}

room_leave :: proc(ws: ^Ws(Room_State)) {
	_ = ws
}

publish_room_json :: proc(app: ^App(Room_State)) -> bool {
	return ws_publish_json(app, "/chat/lobby", Chat_Joined{room = "/chat/lobby", members = 3})
}

// ---- Login before the socket ----

Auth_User :: struct {
	name: string,
}

login_mw :: proc(c: ^Ctx(App_State)) -> Res {
	if cookie(c, "sid") != "good" {
		return text(401, "login first")
	}
	_ = set_value(c, Auth_User{name = "ada"})
	return next(c)
}

auth_open :: proc(ws: ^Ws(App_State)) {
	if user, ok := ws_value(ws, Auth_User); ok {
		_ = user.name // Survives the upgrade; stored in connection memory.
	}
	if sid, ok := ws_session_get(ws, "sid"); ok {
		_ = sid // Session loads on the connection arena on first use.
	}
	if claims, ok := ws_claims(ws); ok {
		_ = claims.sub
	}
	if header, ok := ws_jwt_header(ws); ok {
		_ = header.typ
	}
	_ = ws_jwt_payload(ws)
	_ = ws_jwt_verified(ws)
	if user := ws_basic_user(ws); user != "" {
		_ = user
	}
	_ = ws_language(ws)
}

// ---- Sending from another thread ----

send_open :: proc(ws: ^Ws(App_State)) {
	handle := ws_handle(ws) // Store it for another thread.
	thread_send(handle)
}

thread_send :: proc(handle: Ws_Handle(App_State)) {
	if !ws_post(handle, "a message") {
		// The connection is gone, or the loop's job queue is over WS_QUEUE_MAX_BYTES (4 MiB).
	}
	if !ws_post_close(handle, 1000, "bye") {
		// Already closed or stopped.
	}
	_ = ws_post_binary(handle, []u8{1, 2, 3})
}

// ---- Low layer ----

low_layer_example :: proc(ws: ^Ws(App_State), app: ^App(App_State)) {
	if ws == nil || app == nil {
		return
	}
	conn := ws_conn(ws) // ^onaz:net/ws/server.Conn for APIs ono does not wrap.
	_ = conn

	frame, ok := ws_frame_make(app, .Text, transmute([]u8)string("hello"))
	if !ok {
		return
	}
	defer ws_frame_free(frame) // The frame is immutable and may be shared.

	_ = ws_send_frame(ws, frame)
	_ = ws_publish_frame(app, "/room/lobby", frame)
	_ = ws_publish_from(ws, "/room/lobby", "everyone but the sender")

	if ws_batch_begin(ws) {
		_ = ws_send_frame(ws, frame)
		_ = ws_send(ws, "second frame in the same write")
		ws_batch_end(ws) // Flushes the batch on the loop thread.
	}
}

@(test)
test_ws_readme_chat_example :: proc(t: ^testing.T) {
	app := app_init(Chat_State, Chat_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Chat_State){history = 50, no_echo = true},
		Ws_Options{compress = true})
	testing.expect(t, len(README_BROWSER_PAGE) > 0, "browser example kept")
	testing.expect_value(t, app_error(&app), "")
}

@(test)
test_ws_readme_handlers_example :: proc(t: ^testing.T) {
	app := app_init(App_State, App_State{name = "onaz"})
	defer app_destroy(&app)
	ws(&app, "/room/:room", Ws_Handlers(App_State){
		open = echo_open,
		message = echo_message,
		close = echo_close,
	}, Ws_Options{
		origins = []string{"https://app.example"},
		protocols = []string{"chat.v2", "chat.v1"},
		max_message = 64 * 1024,
		max_waiting = 64 * 1024,
		idle_seconds = 60,
		compress = true,
		max_connections = 1000,
	})
	testing.expect_value(t, app_error(&app), "")
}

@(test)
test_ws_readme_room_and_json_example :: proc(t: ^testing.T) {
	app := app_init(Room_State, Room_State{})
	defer app_destroy(&app)
	app.state.app = &app
	ws_room(&app, "/chat/:room", Ws_Room(Room_State){
		join = room_join,
		message = room_message,
		leave = room_leave,
		history = 50,
		no_echo = true,
	}, Ws_Options{compress = true})
	ws(&app, "/welcome", Ws_Handlers(Room_State){open = welcome_open})
	_ = publish_room_json(&app)
	_ = ws_room_count(&app, "/chat/lobby")
	testing.expect_value(t, app_error(&app), "")
}

@(test)
test_ws_readme_login_example :: proc(t: ^testing.T) {
	app := app_init(App_State, App_State{})
	defer app_destroy(&app)
	ws(&app, "/private", Ws_Handlers(App_State){open = auth_open}, Ws_Options{}, login_mw)
	testing.expect_value(t, app_error(&app), "")
}

@(test)
test_ws_readme_threads_and_low_layer_examples :: proc(t: ^testing.T) {
	app := app_init(App_State, App_State{})
	defer app_destroy(&app)
	ws(&app, "/thread", Ws_Handlers(App_State){open = send_open})
	low_layer_example(nil, &app)
	handle: Ws_Handle(App_State)
	thread_send(handle)
	testing.expect_value(t, app_error(&app), "")
}
