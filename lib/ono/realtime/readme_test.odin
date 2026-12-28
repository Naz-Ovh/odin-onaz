package realtime

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import pool "onaz:task/work_pool"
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

// Rd_Game is the space state of the README game program.
Rd_Game :: struct {
	players: [64]Rd_Game_Player,
}

// Rd_Game_Player is one dot in a players message of the README game program.
Rd_Game_Player :: struct {
	id: u64,
	x:  i32,
	y:  i32,
}

// Rd_Game_Pos is the per-member data of one player of the README game program.
Rd_Game_Pos :: struct {
	x, y:   f32,
	dx, dy: i32,
}

// Rd_Game_Move is one direction of the README game program.
Rd_Game_Move :: struct {
	dx: i32,
	dy: i32,
}

// Rd_Game_Players is the tick message of the README game program.
Rd_Game_Players :: struct {
	you:     u64,
	players: []Rd_Game_Player,
}

// rd_fill_players copies the positions of all members into the scratch list.
rd_fill_players :: proc(sp: ^Live_Space(Rd_State, Rd_Game)) -> []Rd_Game_Player {
	n := 0
	for m in sp.members {
		pos := member_data(m, Rd_Game_Pos)
		if pos == nil {
			continue
		}
		sp.state.players[n] = Rd_Game_Player{id = m.id, x = i32(pos.x), y = i32(pos.y)}
		n += 1
	}
	return sp.state.players[:n]
}

// rd_game_opened spawns the member and tells it its own id.
rd_game_opened :: proc(sp: ^Live_Space(Rd_State, Rd_Game), m: ^Space_Member(Rd_State, Rd_Game)) -> bool {
	pos := member_data(m, Rd_Game_Pos)
	if pos == nil {
		return false
	}
	slot := 0
	for other, i in sp.members {
		if other == m {
			slot = i
			break
		}
	}
	pos.x = f32(60 + (slot % 8) * 70)
	pos.y = 200
	_ = space_send(sp, m, "players", Rd_Game_Players{you = m.id, players = rd_fill_players(sp)})
	return true
}

// rd_game_moved stores the clamped direction of one member.
rd_game_moved :: proc(sp: ^Live_Space(Rd_State, Rd_Game), m: ^Space_Member(Rd_State, Rd_Game), v: Rd_Game_Move) {
	_ = sp
	pos := member_data(m, Rd_Game_Pos)
	if pos == nil {
		return
	}
	pos.dx = clamp(v.dx, -1, 1)
	pos.dy = clamp(v.dy, -1, 1)
}

// rd_game_tick moves every dot and broadcasts all positions.
rd_game_tick :: proc(sp: ^Live_Space(Rd_State, Rd_Game), dt: time.Duration) {
	secs := f32(time.duration_seconds(dt))
	for m in sp.members {
		pos := member_data(m, Rd_Game_Pos)
		if pos == nil {
			continue
		}
		pos.x = clamp(pos.x + f32(pos.dx) * 140 * secs, 0, 640)
		pos.y = clamp(pos.y + f32(pos.dy) * 140 * secs, 0, 400)
	}
	_ = space_send_all(sp, "players", Rd_Game_Players{players = rd_fill_players(sp)})
}

// rd_player_x reads the x of one player id in a players frame.
rd_player_x :: proc(frame: string, id: u64) -> (i64, bool) {
	id_text := rt_u64_text(id)
	defer delete(id_text)
	marker := strings.concatenate({`"id":`, id_text, `,"x":`})
	defer delete(marker)
	idx := strings.index(frame, marker)
	if idx < 0 {
		return 0, false
	}
	rest := frame[idx + len(marker):]
	n: i64 = 0
	digits := 0
	for digits < len(rest) && rest[digits] >= '0' && rest[digits] <= '9' {
		n = n * 10 + i64(rest[digits] - '0')
		digits += 1
	}
	return n, digits > 0
}

@(test)
test_realtime_readme_spaces_game_program :: proc(t: ^testing.T) {
	app := ono.app_init(Rd_State, Rd_State{name = "onaz"})
	defer ono.app_destroy(&app)
	space(&app, "/game/:id", Space(Rd_State, Rd_Game){
		open        = rd_game_opened,
		on          = {space_on("move", rd_game_moved)},
		tick        = rd_game_tick,
		tick_ms     = 50,
		max_members = 64,
		slow        = .Drop,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, loops = 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&b)
	if !aok || !bok {
		return
	}
	you_a: u64
	for _ in 0 ..< 40 {
		if you, yok := rt_field_u64(rt_next_text(t, &a), "you"); yok && you > 0 {
			you_a = you
			break
		}
	}
	testing.expectf(t, you_a > 0, "a learned its id")
	x0: i64
	found_x0 := false
	for _ in 0 ..< 40 {
		if x, xok := rd_player_x(rt_next_text(t, &b), you_a); xok {
			x0 = x
			found_x0 = true
			break
		}
	}
	testing.expect(t, found_x0, "b saw the start position of a")
	rt_send_text(t, &a, `{"event":"move","data":{"dx":1,"dy":0}}`)
	saw_move := false
	for _ in 0 ..< 40 {
		if x, xok := rd_player_x(rt_next_text(t, &b), you_a); xok && x > x0 {
			saw_move = true
			break
		}
	}
	testing.expect(t, saw_move, "the tick moved a to the right")
}

// Rd_Doc is the space state of the README document program.
Rd_Doc :: struct {
	text:   string,
	loaded: bool,
}

// Rd_Edit is one edit of the README document program.
Rd_Edit :: struct {
	text: string,
}

// Rd_Job is one load or save of the README document program.
Rd_Job :: struct {
	work: pool.Work,
	load: bool,
	path: string,
	text: string,
}

// rd_doc_pool is the one-thread pool of the README document program.
rd_doc_pool: pool.Pool

// rd_doc_app is the app of the README document test, for its load threads.
rd_doc_app: ^ono.App(Rd_State)

// rd_doc_run_job reads or writes one document on a pool thread; a load returns by space_call.
rd_doc_run_job :: proc(w: ^pool.Work) {
	job := cast(^Rd_Job)w.data
	if job.load {
		job.text, _ = strings.clone(rd_doc_load_document(job.path), runtime.heap_allocator())
		if !space_call(rd_doc_app, job.path, rd_doc_loaded, rawptr(job)) {
			delete(job.text, runtime.heap_allocator())
			delete(job.path, runtime.heap_allocator())
			free(job, runtime.heap_allocator())
		}
		return
	}
	rd_doc_save_document(job.text)
	delete(job.text, runtime.heap_allocator())
	free(job, runtime.heap_allocator())
}

// rd_doc_submit queues one job on the pool; false when the pool refuses it.
rd_doc_submit :: proc(job: ^Rd_Job) -> bool {
	job.work = {run = rd_doc_run_job, data = job}
	return pool.pool_submit(&rd_doc_pool, &job.work) == .None
}

// rd_doc_edited takes one whole document text; before the load it is refused with an event.
rd_doc_edited :: proc(sp: ^Live_Space(Rd_State, Rd_Doc), m: ^Space_Member(Rd_State, Rd_Doc), v: Rd_Edit) {
	if !sp.state.loaded {
		_ = space_send(sp, m, "error", Rd_Edit{text = "document not loaded yet"})
		return
	}
	text, terr := strings.clone(v.text, runtime.heap_allocator())
	if terr != nil {
		_ = space_send(sp, m, "error", Rd_Edit{text = "out of memory"})
		return
	}
	delete(sp.state.text, runtime.heap_allocator())
	sp.state.text = text
	_ = space_send_all(sp, "edited", Rd_Edit{text = text}, m.id)
}

// rd_doc_opened sends the loaded document to a member that joins after the load.
rd_doc_opened :: proc(sp: ^Live_Space(Rd_State, Rd_Doc), m: ^Space_Member(Rd_State, Rd_Doc)) -> bool {
	if sp.state.loaded {
		_ = space_send(sp, m, "edited", Rd_Edit{text = sp.state.text})
	}
	return true
}

// rd_doc_loaded runs on the owner loop with the loaded text and gives it to everybody.
rd_doc_loaded :: proc(sp: ^Live_Space(Rd_State, Rd_Doc), data: rawptr) {
	job := cast(^Rd_Job)data
	text := job.text
	delete(job.path, runtime.heap_allocator())
	free(job, runtime.heap_allocator())
	if sp == nil || sp.state.loaded {
		delete(text, runtime.heap_allocator())
		return
	}
	delete(sp.state.text, runtime.heap_allocator())
	sp.state.text = text
	sp.state.loaded = true
	_ = space_send_all(sp, "edited", Rd_Edit{text = sp.state.text})
}

// rd_doc_load_document is the blocking read itself; it runs only on the worker thread.
rd_doc_load_document :: proc(_path: string) -> string {
	return "loaded doc"
}

// rd_doc_started begins the load on the pool and returns at once; false refuses the space.
rd_doc_started :: proc(sp: ^Live_Space(Rd_State, Rd_Doc)) -> bool {
	id, _ := space_param(sp, "id")
	path, perr := strings.concatenate({"/doc/", id}, runtime.heap_allocator())
	if perr != nil {
		return false
	}
	job := new(Rd_Job, runtime.heap_allocator())
	job^ = Rd_Job{load = true, path = path}
	if !rd_doc_submit(job) {
		delete(path, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
		return false
	}
	return true
}

// rd_doc_save_document is the blocking write itself; it runs only on the worker thread.
rd_doc_save_document :: proc(_text: string) {
}

// rd_doc_stopped queues a copy of the document for the pool and returns at once.
rd_doc_stopped :: proc(sp: ^Live_Space(Rd_State, Rd_Doc)) {
	text, terr := strings.clone(sp.state.text, runtime.heap_allocator())
	if terr != nil {
		fmt.eprintln("document save skipped: out of memory")
		delete(sp.state.text, runtime.heap_allocator())
		sp.state.text = ""
		return
	}
	job := new(Rd_Job, runtime.heap_allocator())
	job^ = Rd_Job{text = text}
	if !rd_doc_submit(job) {
		fmt.eprintln("document save skipped: pool refused it")
		delete(text, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
	}
	delete(sp.state.text, runtime.heap_allocator())
	sp.state.text = ""
}

@(test)
test_realtime_readme_spaces_document_program :: proc(t: ^testing.T) {
	app := ono.app_init(Rd_State, Rd_State{name = "onaz"})
	defer ono.app_destroy(&app)
	rd_doc_app = &app
	defer rd_doc_app = nil
	testing.expect(t, pool.pool_init(&rd_doc_pool, {max_threads = 1, max_waiting = 8}) == .None, "work pool started")
	defer pool.pool_destroy(&rd_doc_pool)
	space(&app, "/doc/:id", Space(Rd_State, Rd_Doc){
		start = rd_doc_started,
		open  = rd_doc_opened,
		on    = {space_on("edit", rd_doc_edited)},
		stop  = rd_doc_stopped,
	})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, loops = 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/doc/1")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/doc/1")
	defer rt_close_cli(&b)
	if !aok || !bok {
		return
	}
	// The loaded text arrives at the first member from the load thread.
	saw_loaded := false
	for steps in 0 ..< 40 {
		_ = steps
		if strings.contains(rt_next_text(t, &a), "loaded doc") {
			saw_loaded = true
			break
		}
	}
	testing.expect(t, saw_loaded, "the loaded document arrived")
	// The later member got the loaded document from open as its first frame.
	rt_expect_text(t, &b, `{"event":"edited","data":{"text":"loaded doc"}}`)
	rt_send_text(t, &a, `{"event":"edit","data":{"text":"hello doc"}}`)
	rt_expect_text(t, &b, `{"event":"edited","data":{"text":"hello doc"}}`)
}
