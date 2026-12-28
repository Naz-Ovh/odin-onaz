package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/realtime"

// PAGE is the browser page, served at /.
PAGE :: #load("page.html", string)
WORLD_W :: 640 // World width in pixels; the server keeps every dot inside.
WORLD_H :: 400 // World height in pixels.
MAX_PLAYERS :: 64 // Most members of one game space.
SPEED :: f32(140) // Dot speed in pixels per second, owned by the server.

// State is the app state; a space keeps its own game state.
State :: struct {}

// Game is the space state: one scratch list of positions for each tick broadcast.
Game :: struct { players: [MAX_PLAYERS]Player }

// Player is one dot in a players message.
Player :: struct {
	id:   u64,
	x, y: i32,
}

// Pos is the per-member data of one player: position and current direction.
Pos :: struct {
	x, y:   f32,
	dx, dy: i32,
}

// Move is a direction of -1, 0 or 1 per axis; the server clamps the values.
Move :: struct { dx, dy: i32 }

// Players is one tick message; you is set only in the first message of a member.
Players :: struct {
	you:     u64,
	players: []Player,
}

// page serves the game page at /.
page :: proc(c: ^ono.Ctx(State)) -> ono.Res { return ono.html(200, PAGE) }

// valid_word tells whether s is 1..24 bytes of letters, digits, '_' or '-'.
valid_word :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 24 { return false }
	for ch in transmute([]u8)s {
		if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' || ch == '_' || ch == '-') { return false }
	}
	return true
}

// entered admits one game id of 1..24 word bytes; anything else closes with 1008.
entered :: proc(ws: ^ono.Ws(State)) -> bool {
	id, ok := ono.ws_param(ws, "id")
	return ok && valid_word(id)
}

// fill_players copies the positions of all members into the scratch list.
fill_players :: proc(sp: ^realtime.Live_Space(State, Game)) -> []Player {
	n := 0
	for m in sp.members {
		pos := realtime.member_data(m, Pos)
		if pos == nil { continue }
		sp.state.players[n] = Player{id = m.id, x = i32(pos.x), y = i32(pos.y)}
		n += 1
	}
	return sp.state.players[:n]
}

// opened spawns the member on a grid and tells it its own id in a players message.
opened :: proc(sp: ^realtime.Live_Space(State, Game), m: ^realtime.Space_Member(State, Game)) -> bool {
	pos := realtime.member_data(m, Pos)
	if pos == nil { return false }
	slot := 0
	for other, i in sp.members {
		if other == m { slot = i; break }
	}
	pos.x = f32(60 + (slot % 8) * 70)
	pos.y = WORLD_H / 2
	_ = realtime.space_send(sp, m, "players", Players{you = m.id, players = fill_players(sp)})
	return true
}

// moved stores the clamped direction of one member; the tick does the moving.
moved :: proc(sp: ^realtime.Live_Space(State, Game), m: ^realtime.Space_Member(State, Game), v: Move) {
	_ = sp
	pos := realtime.member_data(m, Pos)
	if pos == nil { return }
	pos.dx = clamp(v.dx, -1, 1)
	pos.dy = clamp(v.dy, -1, 1)
}

// tick moves every dot by its direction and sends all positions in one message.
tick :: proc(sp: ^realtime.Live_Space(State, Game), dt: time.Duration) {
	secs := f32(time.duration_seconds(dt))
	for m in sp.members {
		pos := realtime.member_data(m, Pos)
		if pos == nil { continue }
		pos.x = clamp(pos.x + f32(pos.dx) * SPEED * secs, 0, WORLD_W)
		pos.y = clamp(pos.y + f32(pos.dy) * SPEED * secs, 0, WORLD_H)
	}
	_ = realtime.space_send_all(sp, "players", Players{players = fill_players(sp)})
}

// setup registers the page and the game spaces on app.
setup :: proc(app: ^ono.App(State)) {
	ono.get(app, "/", page)
	realtime.space(app, "/game/:id", realtime.Space(State, Game) {
		enter = entered, open = opened, on = {realtime.space_on("move", moved)},
		tick = tick, tick_ms = 50, max_members = MAX_PLAYERS, slow = .Drop,
		limit = {messages_per_second = 60, action = .Drop},
	}, ono.Ws_Options{max_waiting = 256 * 1024})
}

// main serves the game spaces on port 8080, or on the first argument as port.
main :: proc() {
	port := 8080
	if len(os.args) > 1 {
		parsed, ok := strconv.parse_int(os.args[1])
		if !ok || parsed < 0 || parsed > 65535 {
			fmt.eprintln("usage: game [port]")
			return
		}
		port = parsed
	}
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	// Log every request in one short line. The lines are written at most 4 seconds later.
	ono.use(&app, middleware.Access_Log{fields = {.Method, .Path, .Status, .Duration}})
	setup(&app)
	fmt.printfln("game: open http://127.0.0.1:%d in a browser, Ctrl+C stops the server", port)
	if err := ono.listen(&app, "127.0.0.1", port, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
