package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/realtime"

// PAGE is the browser page, served at /.
PAGE :: #load("page.html", string)

MAX_NAME :: 24 // Bounds a chat name and a room name in bytes.
MAX_TEXT :: 500 // Bounds one chat text in bytes.

// State is the app state; rooms, history and presence live in the topics.
State :: struct {}

// Me is the presence value of one member.
Me :: struct {
	name: string,
}

// Join_In joins a room; since is the last kept sequence, 0 for a newcomer.
Join_In :: struct {
	name:  string,
	since: u64,
}

// Chat_In is one chat text from a page.
Chat_In :: struct {
	text: string,
}

// Chat is one chat message in a room.
Chat :: struct {
	name: string,
	text: string,
}

// page serves the chat page at /.
page :: proc(c: ^ono.Ctx(State)) -> ono.Res { return ono.html(200, PAGE) }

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

// room_of returns the room parameter and topic name of ws; caller deletes the topic.
room_of :: proc(ws: ^ono.Ws(State)) -> (string, string, bool) {
	name, has := ono.ws_param(ws, "room")
	if !has || !valid_word(name, MAX_NAME) {
		return "", "", false
	}
	topic, err := strings.concatenate({"room/", name})
	return name, topic, err == nil
}

// fail sends one server error message to ws.
fail :: proc(ws: ^ono.Ws(State), text: string) { _ = realtime.emit(ws, "error", Chat{name = "server", text = text}) }

// on_join joins the connection to its room with its name as presence value and user id.
on_join :: proc(ws: ^ono.Ws(State), v: Join_In) {
	_, topic, ok := room_of(ws)
	if !ok || !valid_word(v.name, MAX_NAME) {
		ono.ws_close(ws, 1008, "bad room or name")
		return
	}
	defer delete(topic)
	// A name is not a login: a real app takes the user from a checked session (ono/middleware.Session).
	if !realtime.identify(ws, v.name) {
		ono.ws_close(ws, 1008, "name refused")
		return
	}
	since: Maybe(u64)
	if v.since > 0 {
		since = v.since
	}
	switch realtime.join_as(ws, topic, Me{name = v.name}, since) {
	case .Joined, .Joined_Gap:
		fmt.printfln("chat: %s joined %s", v.name, topic)
	case .Full, .Invalid, .Closed, .Unavailable:
		fail(ws, "could not join this room")
	}
}

// on_chat publishes one chat text to the room of the connection.
on_chat :: proc(ws: ^ono.Ws(State), v: Chat_In) {
	name := realtime.user(ws)
	if len(name) == 0 {
		fail(ws, "join first")
		return
	}
	if len(v.text) == 0 || len(v.text) > MAX_TEXT {
		fail(ws, "message must be 1..500 bytes")
		return
	}
	_, topic, ok := room_of(ws)
	if !ok {
		return
	}
	defer delete(topic)
	if !realtime.publish(ws, topic, "chat", Chat{name = name, text = v.text}) {
		fmt.eprintln("chat: a loop refused the message")
	}
}

// setup registers the page, the room topics and the chat route on app.
setup :: proc(app: ^ono.App(State)) {
	ono.get(app, "/", page)
	realtime.topic(app, "room/*", realtime.Topic{
		history = 50, recent = 50, history_bytes = 64 * 1024, presence = true, max_topics = 1024, max_members = 256,
	})
	realtime.events(app, "/live/:room", realtime.Events(State) {
		on = {realtime.on("join", on_join), realtime.on("chat", on_chat)},
		limit = {messages_per_second = 200, action = .Drop},
	}, ono.Ws_Options{max_waiting = 1024 * 1024})
}

// main serves the chat rooms on port 8080, or on the first argument as port.
main :: proc() {
	port := 8080
	if len(os.args) > 1 {
		parsed, ok := strconv.parse_int(os.args[1])
		if !ok || parsed < 0 || parsed > 65535 {
			fmt.eprintln("usage: chat [port]")
			return
		}
		port = parsed
	}
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	// Log every request in one short line. The lines are written at most 4 seconds later.
	ono.use(&app, middleware.Access_Log{fields = {.Method, .Path, .Status, .Duration}})
	setup(&app)
	fmt.printfln("chat: open http://127.0.0.1:%d in a browser, Ctrl+C stops the server", port)
	if err := ono.listen(&app, "127.0.0.1", port, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
