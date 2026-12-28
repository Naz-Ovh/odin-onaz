package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/realtime"

// PAGE is the browser page, served at /.
PAGE :: #load("page.html", string)

// MAX_NAME bounds a login name in bytes.
MAX_NAME :: 32

// MAX_TEXT bounds one note text in bytes.
MAX_TEXT :: 500

// State is the app state; identified users live in the user table of the app.
State :: struct {}

// Login is a login name.
Login :: struct {
	name: string,
}

// Welcome confirms a login name.
Welcome :: struct {
	name: string,
}

// Note is one note text.
Note :: struct {
	text: string,
}

// Note_In is the HTTP POST body: the user to notify and the note text.
Note_In :: struct {
	user: string,
	text: string,
}

// page serves the notifications page at /.
page :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	return ono.html(200, PAGE)
}

// valid_word tells whether s is 1..max bytes of letters, digits, '_' or '-'.
valid_word :: proc(s: string, max: int) -> bool {
	if len(s) == 0 || len(s) > max {
		return false
	}
	for ch in transmute([]u8)s {
		if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' || ch == '_' || ch == '-') {
			return false
		}
	}
	return true
}

// fail sends one server error message to ws.
fail :: proc(ws: ^ono.Ws(State), text: string) {
	_ = realtime.emit(ws, "error", Note{text = text})
}

// on_login identifies the connection as its login name.
on_login :: proc(ws: ^ono.Ws(State), v: Login) {
	if !valid_word(v.name, MAX_NAME) {
		fail(ws, "bad name")
		return
	}
	// A name is not a login: a real app takes the user from a checked session (ono/middleware.Session).
	if !realtime.identify(ws, v.name) {
		fail(ws, "too many tabs for this name")
		return
	}
	_ = realtime.emit(ws, "welcome", Welcome{name = v.name})
}

// on_note sends one note to every connection of the sender's user, this tab included.
on_note :: proc(ws: ^ono.Ws(State), v: Note) {
	user := realtime.user(ws)
	if len(user) == 0 {
		fail(ws, "log in first")
		return
	}
	if len(v.text) == 0 || len(v.text) > MAX_TEXT {
		fail(ws, "message must be 1..500 bytes")
		return
	}
	if !realtime.publish_user(ws, user, "note", v) {
		fail(ws, "could not send")
	}
}

// notify handles POST /notify {user, text}: 200 when the user got it, 404 when nobody is that user.
notify :: proc(c: ^ono.Ctx(State)) -> ono.Res {
	v := ono.bind_json(c, Note_In) or_return
	ono.guard(len(v.user) >= 1 && len(v.user) <= 128, 400, "user must be 1..128 bytes") or_return
	ono.guard(len(v.text) >= 1 && len(v.text) <= MAX_TEXT, 400, "text must be 1..500 bytes") or_return
	if realtime.online(c, v.user) == 0 {
		return ono.text(404, "no such user online")
	}
	if !realtime.publish_user(c, v.user, "note", Note{text = v.text}) {
		return ono.text(503, "send refused")
	}
	return ono.text(200, "sent")
}

// setup registers the page, the live route and POST /notify on app.
setup :: proc(app: ^ono.App(State)) {
	ono.get(app, "/", page)
	ono.post(app, "/notify", notify)
	realtime.events(app, "/live", realtime.Events(State) {
		on = {realtime.on("login", on_login), realtime.on("note", on_note)},
		max_user_connections = 8,
		limit = {messages_per_second = 30, action = .Drop},
	})
}

// main serves the notifications on port 8080, or on the first argument as port.
main :: proc() {
	port := 8080
	if len(os.args) > 1 {
		parsed, ok := strconv.parse_int(os.args[1])
		if !ok || parsed < 0 || parsed > 65535 {
			fmt.eprintln("usage: notifications [port]")
			return
		}
		port = parsed
	}
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	// Log every request in one short line. The lines are written at most 4 seconds later.
	ono.use(&app, middleware.Access_Log{fields = {.Method, .Path, .Status, .Duration}})
	setup(&app)
	fmt.printfln("notifications: open http://127.0.0.1:%d in a browser, Ctrl+C stops the server", port)
	if err := ono.listen(&app, "127.0.0.1", port, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
