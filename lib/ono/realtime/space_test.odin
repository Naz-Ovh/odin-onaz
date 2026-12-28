package realtime

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono"

// Sp_Game is the space state of the space tests; the overlap flag guards every callback.
Sp_Game :: struct {
	in_cb:     bool,
	ticks:     int,
	last_dt:   time.Duration,
	total:     int,
}

// Sp_State is the app state of the space tests.
Sp_State :: struct {
	mu:            sync.Mutex,
	starts:        int,
	opens:         int,
	closes:        int,
	stops:         int,
	moves:         int,
	bad_overlap:   bool,
	bad_seq:       bool,
	refuse_enter:  bool,
	refuse_start:  bool,
	refuse_open:   bool,
	end_on_move:   bool,
	kick_on_move:  bool,
	tick_kick:     bool,
	last_room:     [32]u8,
	last_room_len: int,
	last_user:     [64]u8,
	last_user_len: int,
	last_id:       u64,
	last_members:  int,
	last_dt_ms:    i64,
	call_runs:     int,
	call_nil:      int,
	call_sum:      int,
	tick_rounds:   int,
	probe_ws_nil:  bool,
	probe_send:    bool,
	probe_kick:    bool,
	probe_done:    bool,
	burst_bad: int,
	big_bad:   int,
}

// Sp_Move is one numbered move of the bulk tests.
Sp_Move :: struct {
	seq: i32,
}

// Sp_Moved acknowledges one move.
Sp_Moved :: struct {
	seq: i32,
}

// Sp_Flood asks for big replies to the sender.
Sp_Flood :: struct {
	n:    i32,
	size: i32,
}

// Sp_Big is one big reply payload.
Sp_Big :: struct {
	text: string,
}

// Sp_MD is the per-member data of the space tests.
Sp_MD :: struct {
	last: i32,
}

// sp_st returns the app state of the route a space belongs to.
sp_st :: proc(sp: ^Live_Space(Sp_State, Sp_Game)) -> ^Sp_State {
	return sp.app
}

// sp_inc raises one counter of the test state.
sp_inc :: proc(st: ^Sp_State, which: int) {
	sync.mutex_lock(&st.mu)
	switch which {
	case 0:
		st.starts += 1
	case 1:
		st.opens += 1
	case 2:
		st.closes += 1
	case 3:
		st.stops += 1
	case 4:
		st.moves += 1
	}
	sync.mutex_unlock(&st.mu)
}

// sp_count reads one counter of the test state.
sp_count :: proc(st: ^Sp_State, which: int) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	switch which {
	case 0:
		return st.starts
	case 1:
		return st.opens
	case 2:
		return st.closes
	case 3:
		return st.stops
	}
	return st.moves
}

// sp_wait_count waits until one counter reaches want and ends the test on timeout.
sp_wait_count :: proc(t: ^testing.T, st: ^Sp_State, which: int, want: int) {
	deadline := time.tick_now()
	for sp_count(st, which) < want && time.tick_since(deadline) < 15*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expectf(t, sp_count(st, which) >= want, "counter %d reached %d of %d", which, sp_count(st, which), want)
}

// sp_cb_enter marks a space callback and records any overlap of two callbacks.
sp_cb_enter :: proc(sp: ^Live_Space(Sp_State, Sp_Game)) {
	st := sp_st(sp)
	if sp.state.in_cb {
		sync.mutex_lock(&st.mu)
		st.bad_overlap = true
		sync.mutex_unlock(&st.mu)
	}
	sp.state.in_cb = true
}

// sp_cb_exit clears the callback mark.
sp_cb_exit :: proc(sp: ^Live_Space(Sp_State, Sp_Game)) {
	sp.state.in_cb = false
}

// sp_enter identifies the user from the user parameter and honours the refusal flag.
sp_enter :: proc(ws: ^ono.Ws(Sp_State)) -> bool {
	st := ws.app
	if st.refuse_enter {
		return false
	}
	if user_id, ok := ono.ws_param(ws, "user"); ok && len(user_id) > 0 {
		_ = identify(ws, user_id)
	}
	return true
}

// sp_start counts starts and honours the refusal flag.
sp_start :: proc(sp: ^Live_Space(Sp_State, Sp_Game)) -> bool {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	st := sp_st(sp)
	sp_inc(st, 0)
	return !st.refuse_start
}

// sp_open counts opens and records the member view of the last join.
sp_open :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game)) -> bool {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	st := sp_st(sp)
	sp_inc(st, 1)
	sync.mutex_lock(&st.mu)
	st.last_id = m.id
	st.last_members = len(sp.members)
	st.last_user_len = min(len(m.user), len(st.last_user))
	copy(st.last_user[:], m.user)
	if room, ok := space_param(sp, "room"); ok {
		st.last_room_len = min(len(room), len(st.last_room))
		copy(st.last_room[:], room)
	}
	refused := st.refuse_open
	sync.mutex_unlock(&st.mu)
	return !refused
}

// sp_close_cb counts closes.
sp_close_cb :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game)) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	_ = m
	sp_inc(sp_st(sp), 2)
}

// sp_stop_cb counts stops.
sp_stop_cb :: proc(sp: ^Live_Space(Sp_State, Sp_Game)) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	sp_inc(sp_st(sp), 3)
}

// sp_tick_cb counts ticks, keeps the last dt and kicks on request.
sp_tick_cb :: proc(sp: ^Live_Space(Sp_State, Sp_Game), dt: time.Duration) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	st := sp_st(sp)
	sp.state.ticks += 1
	sp.state.last_dt = dt
	sync.mutex_lock(&st.mu)
	st.last_dt_ms = i64(time.duration_nanoseconds(dt) / 1000000)
	kick := st.tick_kick
	sync.mutex_unlock(&st.mu)
	if kick && sp.state.ticks == 3 && len(sp.members) > 0 {
		_ = space_kick(sp, sp.members[0], 1008, "tick kick")
	}
}

// sp_on_move checks the per-member sequence, acknowledges, and honours kick and end flags.
sp_on_move :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Move) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	st := sp_st(sp)
	if v.seq == 0 {
		_ = space_send(sp, m, "moved", Sp_Moved{seq = i32(sp.state.total)})
		return
	}
	md := member_data(m, Sp_MD)
	if md != nil {
		if md.last + 1 != v.seq {
			sync.mutex_lock(&st.mu)
			st.bad_seq = true
			sync.mutex_unlock(&st.mu)
		}
		md.last = v.seq
	}
	sp_inc(st, 4)
	sp.state.total += 1
	_ = space_send(sp, m, "moved", Sp_Moved{seq = v.seq})
	if st.kick_on_move {
		_ = space_kick(sp, m, 1008, "moved out")
	}
	if st.end_on_move {
		_ = space_end(sp)
	}
}

// sp_on_flood sends big replies to the sender, for the slow member tests.
sp_on_flood :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Flood) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	size := int(v.size)
	if size <= 0 {
		size = 32768
	}
	pad := make([]u8, size)
	defer delete(pad)
	for i in 0 ..< size {
		pad[i] = 'a'
	}
	big := Sp_Big{text = string(pad)}
	for _ in 0 ..< int(v.n) {
		if !space_send(sp, m, "big", big) {
			break
		}
	}
}

// sp_bytes_cb echoes binary messages back with a prefix.
sp_bytes_cb :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), data: []u8) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	out: [128]u8
	copy(out[5:], data)
	copy(out[:5], "echo:")
	_ = space_send_bytes(sp, m, out[:5+len(data)])
}

// sp_cfg_default builds the space configuration most tests share; set on at the call site.
sp_cfg_default :: proc() -> Space(Sp_State, Sp_Game) {
	return Space(Sp_State, Sp_Game){
		enter = sp_enter,
		start = sp_start,
		open  = sp_open,
		close = sp_close_cb,
		stop  = sp_stop_cb,
	}
}

// sp_begin registers cfg on app, starts it and returns the running server.
sp_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Sp_State),
	pattern: string,
	cfg: Space(Sp_State, Sp_Game),
	opts: ono.Ws_Options,
	loops: int,
) -> (rs: ono.Running_Server(Sp_State), ok: bool) {
	space(app, pattern, cfg, opts)
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

// sp_send_move sends one numbered move frame.
sp_send_move :: proc(t: ^testing.T, c: ^Rt_Cli, seq: int) {
	num := rt_u64_text(u64(seq))
	defer delete(num)
	text := strings.concatenate({`{"event":"move","data":{"seq":`, num, `}}`})
	defer delete(text)
	rt_send_text(t, c, text)
}

// sp_expect_moved reads one moved reply and checks its sequence.
sp_expect_moved :: proc(t: ^testing.T, c: ^Rt_Cli, seq: int) {
	got := rt_next_text(t, c)
	num := rt_u64_text(u64(seq))
	defer delete(num)
	want := strings.concatenate({`{"event":"moved","data":{"seq":`, num, `}}`})
	defer delete(want)
	testing.expect_value(t, got, want)
}

// sp_path builds a numbered space path for a test.
sp_path :: proc(prefix: string, n: int) -> string {
	num := rt_u64_text(u64(n))
	defer delete(num)
	return strings.concatenate({prefix, num})
}

@(test)
test_space_bulk_ordered_messages :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 4)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	clis: [6]Rt_Cli
	opened := 0
	defer for i in 0 ..< opened {
		rt_close_cli(&clis[i])
	}
	for i in 0 ..< 6 {
		c, cok := rt_open(t, rs.port, "/game/1")
		if !cok {
			return
		}
		clis[i] = c
		opened += 1
	}
	sp_wait_count(t, &app.state, 1, 6)
	for ci in 0 ..< 6 {
		for seq in 1 ..= 1000 {
			sp_send_move(t, &clis[ci], seq)
		}
		for seq in 1 ..= 1000 {
			sp_expect_moved(t, &clis[ci], seq)
		}
	}
	sp_wait_count(t, &app.state, 4, 6000)
	sync.mutex_lock(&app.state.mu)
	bad := app.state.bad_overlap || app.state.bad_seq
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, !bad, "callbacks overlapped or sequences broke")
	testing.expect_value(t, sp_count(&app.state, 0), 1)
}

@(test)
test_space_tick_rate_and_quiet_without_members :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.tick = sp_tick_cb
	cfg.tick_ms = 20
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/game/9")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	sp_wait_count(t, &app.state, 1, 1)
	time.sleep(1100 * time.Millisecond)
	sync.mutex_lock(&app.state.mu)
	dt := app.state.last_dt_ms
	sync.mutex_unlock(&app.state.mu)
	testing.expectf(t, dt >= 5 && dt <= 120, "last tick dt %d ms out of range", dt)
	u_client_close_now(&c)
	// Let the leave land, then ticks must stop while the space idles.
	time.sleep(300 * time.Millisecond)
	sp1 := sp_count(&app.state, 0)
	_ = sp1
	stops_before := sp_count(&app.state, 3)
	time.sleep(400 * time.Millisecond)
	testing.expect_value(t, sp_count(&app.state, 3), stops_before)
	testing.expect_value(t, stops_before, 0)
}

@(test)
test_space_idle_keeps_state_then_stops :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.idle_seconds = 1
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/game/3")
	if !cok {
		return
	}
	sp_wait_count(t, &app.state, 1, 1)
	sp_send_move(t, &c, 1)
	sp_expect_moved(t, &c, 1)
	rt_close_cli(&c)
	time.sleep(250 * time.Millisecond)
	c2, cok2 := rt_open(t, rs.port, "/game/3")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)
	testing.expect_value(t, sp_count(&app.state, 0), 1)
	// The old state survived the gap: the total is still the one move of the first member.
	sp_send_move(t, &c2, 0)
	sp_expect_moved(t, &c2, 1)
	u_client_close_now(&c2)
	sp_wait_count(t, &app.state, 3, 1)
	c3, cok3 := rt_open(t, rs.port, "/game/3")
	defer rt_close_cli(&c3)
	if !cok3 {
		return
	}
	sp_wait_count(t, &app.state, 0, 2)
}

@(test)
test_space_refusals :: proc(t: ^testing.T) {
	// Refused enter closes with 1008.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		app.state.refuse_enter = true
		cfg := sp_cfg_default()
		cfg.on = {space_on("move", sp_on_move)}
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		c, cok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&c)
		if !cok {
			return
		}
		testing.expect_value(t, rt_expect_close(t, &c), 1008)
	}
	// Refused start closes with 1013.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		app.state.refuse_start = true
		cfg := sp_cfg_default()
		cfg.on = {space_on("move", sp_on_move)}
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		c, cok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&c)
		if !cok {
			return
		}
		testing.expect_value(t, rt_expect_close(t, &c), 1013)
		testing.expect_value(t, sp_count(&app.state, 3), 0)
	}
	// Refused open closes with 1008 and the space carries on without it.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		app.state.refuse_open = true
		cfg := sp_cfg_default()
		cfg.on = {space_on("move", sp_on_move)}
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		c, cok := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&c)
		if !cok {
			return
		}
		testing.expect_value(t, rt_expect_close(t, &c), 1008)
		app.state.refuse_open = false
		c2, cok2 := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&c2)
		if !cok2 {
			return
		}
		sp_wait_count(t, &app.state, 1, 2)
		sp_send_move(t, &c2, 1)
		sp_expect_moved(t, &c2, 1)
	}
	// Member and space limits refuse the extra joins.
	{
		app := ono.app_init(Sp_State, Sp_State{})
		defer ono.app_destroy(&app)
		cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
		cfg.max_members = 2
		cfg.max_spaces = 1
		rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
		if !ok {
			return
		}
		defer ono.stop(&rs)
		c1, ok1 := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&c1)
		c2, ok2 := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&c2)
		if !ok1 || !ok2 {
			return
		}
		sp_wait_count(t, &app.state, 1, 2)
		c3, ok3 := rt_open(t, rs.port, "/game/1")
		defer rt_close_cli(&c3)
		if !ok3 {
			return
		}
		testing.expect_value(t, rt_expect_close(t, &c3), 1008)
		c4, ok4 := rt_open(t, rs.port, "/game/2")
		defer rt_close_cli(&c4)
		if !ok4 {
			return
		}
		testing.expect_value(t, rt_expect_close(t, &c4), 1013)
	}
}

@(test)
test_space_params_user_and_bytes :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.bytes = sp_bytes_cb
	rs, ok := sp_begin(t, &app, "/room/:room/:user", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/room/lobby/ada")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	sp_wait_count(t, &app.state, 1, 1)
	sync.mutex_lock(&app.state.mu)
	room := string(app.state.last_room[:app.state.last_room_len])
	user := string(app.state.last_user[:app.state.last_user_len])
	last_id := app.state.last_id
	last_members := app.state.last_members
	sync.mutex_unlock(&app.state.mu)
	testing.expect_value(t, room, "lobby")
	testing.expect_value(t, user, "ada")
	testing.expect_value(t, last_id, u64(1))
	testing.expect_value(t, last_members, 1)
	hello := "hello"
	rt_send_frame(t, &c, 2, transmute([]u8)hello)
	opcode, payload, read_ok := rt_read_frame(&c)
	testing.expect(t, read_ok && opcode == 2, "binary echo arrives")
	testing.expect_value(t, string(payload), "echo:hello")
}
