package realtime

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono"

// User_In is the identify and who request of the user tests.
User_In :: struct {
	user: string,
}

// User_Ack is the identified acknowledgement of the user tests.
User_Ack :: struct {
	ok:   bool,
	user: string,
}

// User_Pong is the ping answer carrying the current user of the connection.
User_Pong :: struct {
	user: string,
}

// User_Sent is the shout acknowledgement of the user tests.
User_Sent :: struct {
	ok: bool,
}

// User_State is the app state of the user tests, guarded by its own mutex.
User_State :: struct {
	mu:            sync.Mutex,
	app:           ^ono.App(User_State),
	opens:         int,
	closes:        int,
	identify_open: bool,
	close_in_open: bool,
	open_user_id:  string,
	open_ok:       bool,
	close_user_eq: bool,
	close_id_ok:   bool,
	shout_ok:      bool,
	pub_done:      i32,
	pub_ok:        i32,
	wrong:         int,
	received:      int,
}

// u_record stores one counted callback outcome under the state mutex.
u_record :: proc(st: ^User_State, what: string, value: bool) {
	sync.mutex_lock(&st.mu)
	switch what {
	case "open":
		st.open_ok = value
	case "close_eq":
		st.close_user_eq = value
	case "close_id":
		st.close_id_ok = value
	case "shout":
		st.shout_ok = value
	}
	sync.mutex_unlock(&st.mu)
}

// u_bump increments one callback counter of a test state.
u_bump :: proc(st: ^User_State, what: string) {
	sync.mutex_lock(&st.mu)
	switch what {
	case "open":
		st.opens += 1
	case "close":
		st.closes += 1
	}
	sync.mutex_unlock(&st.mu)
}

// u_count reads one callback counter of a test state.
u_count :: proc(st: ^User_State, what: string) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	switch what {
	case "open":
		return st.opens
	case "close":
		return st.closes
	}
	return 0
}

// u_flag reads one recorded outcome of a test state.
u_flag :: proc(st: ^User_State, what: string) -> bool {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	switch what {
	case "open":
		return st.open_ok
	case "close_eq":
		return st.close_user_eq
	case "close_id":
		return st.close_id_ok
	case "shout":
		return st.shout_ok
	}
	return false
}

// u_open identifies from the open callback when the test asked for it, then may close at once.
u_open :: proc(ws: ^ono.Ws(User_State)) {
	st := ws.app
	u_bump(st, "open")
	if st.identify_open {
		ok := identify(ws, st.open_user_id)
		u_record(st, "open", ok)
		if st.close_in_open {
			ono.ws_close(ws, 4000, "bye in open")
		}
	}
}

// u_close records the user of the closing connection and tries to identify inside close.
u_close :: proc(ws: ^ono.Ws(User_State), code: u16, reason: string) {
	_ = code
	_ = reason
	st := ws.app
	u_record(st, "close_eq", len(user(ws)) > 0)
	u_record(st, "close_id", identify(ws, "zed"))
	u_bump(st, "close")
}

// u_drain identifies inside drain when the socket drains; it records nothing the tests require.
u_drain :: proc(ws: ^ono.Ws(User_State)) {
	_ = identify(ws, user(ws))
}

// u_on_identify identifies the connection and acknowledges the outcome with its current user.
u_on_identify :: proc(ws: ^ono.Ws(User_State), v: User_In) {
	ok := identify(ws, v.user)
	_ = emit(ws, "identified", User_Ack{ok = ok, user = user(ws)})
}

// u_on_ping answers with the current user of the connection.
u_on_ping :: proc(ws: ^ono.Ws(User_State), v: Rt_Move) {
	_ = v
	_ = emit(ws, "pong", User_Pong{user = user(ws)})
}

// u_on_shout publishes one note to the current user from inside a handler and acknowledges it.
u_on_shout :: proc(ws: ^ono.Ws(User_State), v: Rt_Note) {
	ok := publish_user(ws.app.app, user(ws), "note", Rt_Note{text = v.text})
	u_record(ws.app, "shout", ok)
	_ = emit(ws, "sent", User_Sent{ok = ok})
}

// u_ask_who identifies inside a question handler and answers with the current user.
u_ask_who :: proc(ws: ^ono.Ws(User_State), v: User_In) -> (User_Ack, Error) {
	ok := identify(ws, v.user)
	return User_Ack{ok = ok, user = user(ws)}, {}
}

// u_begin registers the user test route with max_user on app, starts it and returns the server.
u_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(User_State),
	max_user: int,
	opts: ono.Ws_Options,
	loops: int,
) -> (rs: ono.Running_Server(User_State), ok: bool) {
	app.state.app = app
	events(app, "/live/:id", Events(User_State) {
		on = {
			on("identify", u_on_identify),
			on("ping", u_on_ping),
			on("shout", u_on_shout),
			ask("who", u_ask_who),
		},
		open                 = u_open,
		close                = u_close,
		drain                = u_drain,
		max_user_connections = max_user,
	}, opts)
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

// u_identify_send sends one identify request for user_id.
u_identify_send :: proc(t: ^testing.T, c: ^Rt_Cli, user_id: string) {
	sent := strings.concatenate({`{"event":"identify","data":{"user":"`, user_id, `"}}`})
	defer delete(sent)
	rt_send_text(t, c, sent)
}

// u_identify_expect reads one identified acknowledgement and compares it exactly.
u_identify_expect :: proc(t: ^testing.T, c: ^Rt_Cli, ok: bool, user_id: string) {
	ok_text := "false"
	if ok {
		ok_text = "true"
	}
	want := strings.concatenate({`{"event":"identified","data":{"ok":`, ok_text, `,"user":"`, user_id, `"}}`})
	defer delete(want)
	rt_expect_text(t, c, want)
}

// u_ping_expect sends one ping and expects the pong of current.
u_ping_expect :: proc(t: ^testing.T, c: ^Rt_Cli, current: string) {
	rt_send_text(t, c, `{"event":"ping","data":{"dx":0,"dy":0}}`)
	want := strings.concatenate({`{"event":"pong","data":{"user":"`, current, `"}}`})
	defer delete(want)
	rt_expect_text(t, c, want)
}

// u_wait_online waits until the online count of user_id reaches want.
u_wait_online :: proc(t: ^testing.T, app: ^ono.App(User_State), user_id: string, want: int) {
	for _ in 0 ..< 400 {
		if online(app, user_id) == want {
			return
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, online(app, user_id), want)
}

// u_client_close_now closes the socket now but leaves the buffers to the deferred rt_close_cli.
u_client_close_now :: proc(c: ^Rt_Cli) {
	if !c.closed {
		c.closed = true
		net.close(c.sock)
	}
}

// u_set_timeout sets the receive timeout of one client socket for a short probe read.
u_set_timeout :: proc(c: ^Rt_Cli, d: time.Duration) {
	_ = net.set_option(c.sock, .Receive_Timeout, d)
}

// u_open_identified opens one client and identifies it as user_id, expecting success.
u_open_identified :: proc(t: ^testing.T, port: int, user_id: string) -> (c: Rt_Cli, ok: bool) {
	c, ok = rt_open(t, port, "/live/1")
	if !ok {
		return c, false
	}
	u_identify_send(t, &c, user_id)
	u_identify_expect(t, &c, true, user_id)
	return c, true
}

@(test)
test_realtime_user_each_connection_once :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	alice1, aok1 := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&alice1)
	alice2, aok2 := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&alice2)
	alice3, aok3 := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&alice3)
	bob1, bok1 := u_open_identified(t, rs.port, "bob")
	defer rt_close_cli(&bob1)
	bob2, bok2 := u_open_identified(t, rs.port, "bob")
	defer rt_close_cli(&bob2)
	if !(aok1 && aok2 && aok3 && bok1 && bok2) {
		return
	}
	testing.expect_value(t, online(&app, "alice"), 3)
	testing.expect_value(t, online(&app, "bob"), 2)
	testing.expect(t, publish_user(&app, "alice", "note", Rt_Note{text = "one"}), "publish to alice")
	rt_expect_text(t, &alice1, `{"event":"note","data":{"text":"one"}}`)
	rt_expect_text(t, &alice2, `{"event":"note","data":{"text":"one"}}`)
	rt_expect_text(t, &alice3, `{"event":"note","data":{"text":"one"}}`)
	rt_expect_none(t, &bob1)
	rt_expect_none(t, &bob2)
	testing.expect(t, publish_user(&app, "bob", "note", Rt_Note{text = "two"}), "publish to bob")
	rt_expect_text(t, &bob1, `{"event":"note","data":{"text":"two"}}`)
	rt_expect_text(t, &bob2, `{"event":"note","data":{"text":"two"}}`)
	rt_expect_none(t, &alice1)
	u_client_close_now(&alice3)
	u_wait_online(t, &app, "alice", 2)
	testing.expect(t, publish_user(&app, "alice", "note", Rt_Note{text = "three"}), "publish after one left")
	rt_expect_text(t, &alice1, `{"event":"note","data":{"text":"three"}}`)
	rt_expect_text(t, &alice2, `{"event":"note","data":{"text":"three"}}`)
}

@(test)
test_realtime_user_limit_exact_across_loops :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 3, ono.Ws_Options{}, 4)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	clients: [8]Rt_Cli
	opened := 0
	defer for i in 0 ..< opened {
		rt_close_cli(&clients[i])
	}
	for opened < len(clients) {
		c, cok := rt_open(t, rs.port, "/live/1")
		if !cok {
			return
		}
		clients[opened] = c
		opened += 1
	}
	for i in 0 ..< opened {
		u_identify_send(t, &clients[i], "shared")
	}
	accepted := 0
	for i in 0 ..< opened {
		frame := rt_next_text(t, &clients[i])
		if strings.contains(frame, `"ok":true`) {
			accepted += 1
			testing.expect(t, strings.contains(frame, `"user":"shared"`), "accepted frame names the user")
		} else {
			testing.expect(t, strings.contains(frame, `"ok":false`), "refused frame is honest")
		}
	}
	testing.expect_value(t, accepted, 3)
	testing.expect_value(t, online(&app, "shared"), 3)
	testing.expect(t, publish_user(&app, "shared", "note", Rt_Note{text = "cap"}), "publish at the cap")
	got := 0
	for i in 0 ..< opened {
		u_set_timeout(&clients[i], 300 * time.Millisecond)
		_, _, has := rt_read_frame(&clients[i])
		if has {
			got += 1
		}
		u_set_timeout(&clients[i], 15 * time.Second)
	}
	testing.expect_value(t, got, 3)
}

@(test)
test_realtime_user_replace_and_invalid_ids :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	u_identify_send(t, &c, "alice")
	u_identify_expect(t, &c, true, "alice")
	testing.expect_value(t, online(&app, "alice"), 1)
	u_identify_send(t, &c, "bob")
	u_identify_expect(t, &c, true, "bob")
	testing.expect_value(t, online(&app, "alice"), 0)
	testing.expect_value(t, online(&app, "bob"), 1)
	testing.expectf(t, !publish_user(&app, "alice", "note", Rt_Note{text = "old"}), "old id gets nothing")
	rt_expect_none(t, &c)
	testing.expect(t, publish_user(&app, "bob", "note", Rt_Note{text = "new"}), "new id gets the note")
	rt_expect_text(t, &c, `{"event":"note","data":{"text":"new"}}`)
	u_identify_send(t, &c, "")
	u_identify_expect(t, &c, false, "bob")
	big := strings.repeat("x", 129)
	defer delete(big)
	u_identify_send(t, &c, big)
	u_identify_expect(t, &c, false, "bob")
	u_ping_expect(t, &c, "bob")
	max_id := strings.repeat("y", 128)
	defer delete(max_id)
	u_identify_send(t, &c, max_id)
	u_identify_expect(t, &c, true, max_id)
	testing.expect_value(t, online(&app, "bob"), 0)
	testing.expect_value(t, online(&app, max_id), 1)
	u_identify_send(t, &c, "bob")
	u_identify_expect(t, &c, true, "bob")
}

@(test)
test_realtime_user_publish_to_nobody :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	testing.expectf(t, !publish_user(&app, "ghost", "note", Rt_Note{text = "boo"}), "nobody connected")
	testing.expectf(t, !publish_user(&app, "", "note", Rt_Note{text = "boo"}), "empty id refused")
	testing.expectf(t, !publish_user(&app, "ghost", "", Rt_Note{text = "boo"}), "empty event refused")
	testing.expect_value(t, online(&app, "ghost"), 0)
	testing.expect_value(t, online(&app, ""), 0)
	c, cok := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	testing.expectf(t, !publish_user(&app, "bob", "note", Rt_Note{text = "boo"}), "other user gets nothing")
	rt_expect_none(t, &c)
}

@(test)
test_realtime_user_close_inside_open :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{identify_open = true, close_in_open = true, open_user_id = "alice"})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	code := rt_expect_close(t, &c)
	testing.expect_value(t, code, 4000)
	u_client_close_now(&c)
	testing.expect(t, u_flag(&app.state, "open"), "identify in open succeeded")
	u_wait_online(t, &app, "alice", 0)
	testing.expectf(t, !publish_user(&app, "alice", "note", Rt_Note{text = "gone"}), "closed user gets nothing")
}

@(test)
test_realtime_user_identify_in_callbacks :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{identify_open = true, open_user_id = "alice"})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	testing.expect(t, u_flag(&app.state, "open"), "identify in open")
	u_ping_expect(t, &c, "alice")
	u_identify_send(t, &c, "bob")
	u_identify_expect(t, &c, true, "bob")
	rt_send_text(t, &c, `{"id":7,"event":"who","data":{"user":"carol"}}`)
	rt_expect_text(t, &c, `{"id":7,"data":{"ok":true,"user":"carol"}}`)
	rt_send_text(t, &c, `{"event":"shout","data":{"text":"hello"}}`)
	rt_expect_text(t, &c, `{"event":"sent","data":{"ok":true}}`)
	rt_expect_text(t, &c, `{"event":"note","data":{"text":"hello"}}`)
	testing.expect(t, u_flag(&app.state, "shout"), "publish from the handler was accepted")
	u_client_close_now(&c)
	for _ in 0 ..< 400 {
		if u_count(&app.state, "close") >= 1 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, u_count(&app.state, "close"), 1)
	testing.expect(t, u_flag(&app.state, "close_eq"), "close still saw the current user")
	testing.expectf(t, !u_flag(&app.state, "close_id"), "identify in close is refused")
	u_wait_online(t, &app, "carol", 0)
}

@(test)
test_realtime_user_stop_with_identified_users :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	c1, cok1 := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&c1)
	c2, cok2 := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&c2)
	if !(cok1 && cok2) {
		ono.stop(&rs)
		return
	}
	testing.expect_value(t, online(&app, "alice"), 2)
	ono.stop(&rs)
	testing.expect_value(t, online(&app, "alice"), 0)
	testing.expectf(t, !publish_user(&app, "alice", "note", Rt_Note{text = "gone"}), "stopped app publishes nowhere")
}

@(test)
test_realtime_user_max_connections_setting :: proc(t: ^testing.T) {
	{
		app := ono.app_init(User_State, User_State{})
		defer ono.app_destroy(&app)
		events(&app, "/live/:id", Events(User_State) {
			on                   = {on("ping", u_on_ping)},
			max_user_connections = -1,
		})
		testing.expect(t, len(ono.app_error(&app)) > 0, "negative limit noted")
	}
	{
		app := ono.app_init(User_State, User_State{})
		defer ono.app_destroy(&app)
		events(&app, "/live/:id", Events(User_State) {
			on                   = {on("ping", u_on_ping)},
			max_user_connections = 2,
		})
		testing.expect_value(t, ono.app_error(&app), "")
	}
}
