package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/realtime"

// PAGE is the browser page, served at /.
PAGE :: #load("page.html", string)
WORLD_W :: 800 // Canvas width in pixels; coordinates outside it are refused.
WORLD_H :: 500 // Canvas height in pixels.
COLORS :: 8 // Palette size; a segment color is an index below this.
SEGS_KEEP :: 512 // Segments kept for a newcomer; older ones fall off the ring.

// State is the app state; a space keeps its own drawing.
State :: struct {}

// Seg is one stored line segment with a palette color index.
Seg :: struct { x0, y0, x1, y1: u16, color: u8 }

// Board is the space state: a bounded ring of segments, oldest first.
Board :: struct { segs: [SEGS_KEEP]Seg, head, count: int }

// page serves the whiteboard page at /.
page :: proc(c: ^ono.Ctx(State)) -> ono.Res { return ono.html(200, PAGE) }

// valid_word tells whether s is 1..24 bytes of letters, digits, '_' or '-'.
valid_word :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 24 { return false }
	for ch in transmute([]u8)s {
		if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' || ch == '_' || ch == '-') { return false }
	}
	return true
}

// entered admits one board id of 1..24 word bytes; anything else closes with 1008.
entered :: proc(ws: ^ono.Ws(State)) -> bool {
	id, ok := ono.ws_param(ws, "id")
	return ok && valid_word(id)
}

// get16 reads one big-endian u16 at i; caller checked the length.
get16 :: proc(d: []u8, i: int) -> u16 { return u16(d[i]) << 8 | u16(d[i + 1]) }

// put16 writes one big-endian u16 at i; caller checked the length.
put16 :: proc(d: []u8, i: int, v: u16) {
	d[i] = u8(v >> 8)
	d[i + 1] = u8(v)
}

// put_seg writes one segment record (4 * u16 + color, 9 bytes) at the start of out.
put_seg :: proc(out: []u8, seg: Seg) {
	put16(out, 0, seg.x0)
	put16(out, 2, seg.y0)
	put16(out, 4, seg.x1)
	put16(out, 6, seg.y1)
	out[8] = seg.color
}

// opened sends the kept drawing to the newcomer as one binary message: 'd', a u16 count,
// then that many 9-byte segment records, oldest first.
opened :: proc(sp: ^realtime.Live_Space(State, Board), m: ^realtime.Space_Member(State, Board)) -> bool {
	board := &sp.state
	if board.count == 0 { return true }
	out := make([]u8, 3 + board.count * 9)
	defer delete(out)
	out[0] = 'd'
	put16(out, 1, u16(board.count))
	for i in 0 ..< board.count {
		seg := board.segs[(board.head - board.count + i + SEGS_KEEP) % SEGS_KEEP]
		put_seg(out[3 + i * 9:], seg)
	}
	_ = realtime.space_send_bytes(sp, m, out)
	return true
}

// on_bytes validates and forwards one binary message: segment 's', cursor 'c' or clear 'x'.
on_bytes :: proc(sp: ^realtime.Live_Space(State, Board), m: ^realtime.Space_Member(State, Board), data: []u8) {
	if len(data) == 0 {
		return
	}
	switch data[0] {
	case 's':
		if len(data) != 10 { return }
		seg := Seg{x0 = get16(data, 1), y0 = get16(data, 3), x1 = get16(data, 5), y1 = get16(data, 7), color = data[9]}
		if seg.x0 > WORLD_W || seg.y0 > WORLD_H || seg.x1 > WORLD_W || seg.y1 > WORLD_H || seg.color >= COLORS { return }
		board := &sp.state
		board.segs[board.head] = seg
		board.head = (board.head + 1) % SEGS_KEEP
		if board.count < SEGS_KEEP {
			board.count += 1
		}
		_ = realtime.space_send_all_bytes(sp, data, m.id)
	case 'c':
		// Cursors are forwarded with the sender id stamped in; a slow member may skip them (skippable).
		if len(data) != 5 || m.id > 65535 { return }
		x, y := get16(data, 1), get16(data, 3)
		if x > WORLD_W || y > WORLD_H { return }
		out: [7]u8
		out[0] = 'c'
		put16(out[:], 1, u16(m.id))
		put16(out[:], 3, x)
		put16(out[:], 5, y)
		_ = realtime.space_send_all_bytes(sp, out[:], m.id, true)
	case 'x':
		if len(data) != 1 { return }
		sp.state.count = 0
		sp.state.head = 0
		_ = realtime.space_send_all_bytes(sp, data, m.id)
	}
}

// setup registers the page and the boards on app.
setup :: proc(app: ^ono.App(State)) {
	ono.get(app, "/", page)
	realtime.space(app, "/board/:id", realtime.Space(State, Board) {
		enter = entered, open = opened, bytes = on_bytes, max_members = 32, // Default slow .Close: segments arrive or the member reconnects.
		limit = {messages_per_second = 240, action = .Drop},
	}, ono.Ws_Options{max_waiting = 256 * 1024})
}

// main serves the boards on port 8080, or on the first argument as port.
main :: proc() {
	port := 8080
	if len(os.args) > 1 {
		parsed, ok := strconv.parse_int(os.args[1])
		if !ok || parsed < 0 || parsed > 65535 {
			fmt.eprintln("usage: whiteboard [port]")
			return
		}
		port = parsed
	}
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	// Log every request in one short line. The lines are written at most 4 seconds later.
	ono.use(&app, middleware.Access_Log{fields = {.Method, .Path, .Status, .Duration}})
	setup(&app)
	fmt.printfln("whiteboard: open http://127.0.0.1:%d in a browser, Ctrl+C stops the server", port)
	if err := ono.listen(&app, "127.0.0.1", port, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
