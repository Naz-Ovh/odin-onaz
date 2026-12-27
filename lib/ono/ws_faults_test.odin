package ono

import "onaz:ono/middleware"
import "onaz:ono/middleware/session"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import jwt "onaz:crypto/jwt"
import ws_server "onaz:net/ws/server"

@(private)
ws_track_current :: proc(track: ^mem.Tracking_Allocator) -> i64 {
	sync.mutex_lock(&track.mutex)
	value := track.current_memory_allocated
	sync.mutex_unlock(&track.mutex)
	return value
}

// ws_test_noise sends one plain HTTP request with a long header so the shared receive buffer is
// overwritten with new bytes.
@(private)
ws_test_noise :: proc(t: ^testing.T, port: int) {
	c, ok := ws_test_dial(t, port)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	pad := strings.repeat("X", 300)
	defer delete(pad)
	req := strings.concatenate({"GET /health HTTP/1.1\r\nHost: x\r\nX-Pad: ", pad, "\r\nConnection: close\r\n\r\n"})
	defer delete(req)
	testing.expect(t, ws_test_send_str(&c, req))
	buf: [1024]u8
	_, hok := ws_test_head(&c, buf[:])
	testing.expect(t, hok, "noise answer head")
}

@(private)
ws_health_handler :: proc(c: ^Ctx($S)) -> Res {
	return text(200, "ok")
}

// ---------------- fault 3: path values decoded once, ws_arena is a real arena ----------------

@(private)
Ws_Param_State :: struct {
	track:     ^mem.Tracking_Allocator,
	param_ok:  bool,
	arena_ok:  bool,
	mark_ok:   bool,
	mark_a:    i64,
	mark_b:    i64,
	messages:  int,
	closes:    int,
}

@(private)
ws_param_open :: proc(ws: ^Ws(Ws_Param_State)) {
	st := ws.app
	v, ok := ws_param(ws, "name")
	st.param_ok = ok && v == "hello world"
	st.arena_ok = true
}

@(private)
ws_param_message :: proc(ws: ^Ws(Ws_Param_State), kind: Ws_Kind, data: []u8) {
	st := ws.app
	st.messages += 1
	for _ in 0 ..< 50 {
		v, ok := ws_param(ws, "name")
		if !ok || v != "hello world" {
			st.param_ok = false
		}
	}
	if ws_arena(ws).procedure == nil {
		st.arena_ok = false
	}
	if st.messages == 2 {
		st.mark_a = ws_track_current(st.track)
	}
	if st.messages == 20 {
		st.mark_b = ws_track_current(st.track)
		st.mark_ok = st.mark_a == st.mark_b
	}
	if kind == .Text {
		_ = ws_send(ws, string(data))
	}
}

@(private)
ws_param_close :: proc(ws: ^Ws(Ws_Param_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

@(test)
test_ws_param_decoded_once_and_arena :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	state := Ws_Param_State{track = &track, param_ok = true, arena_ok = true}
	app := app_init(Ws_Param_State, state, App_Options{}, alloc)
	ws(&app, "/p/:name", Ws_Handlers(Ws_Param_State){
		open = ws_param_open, message = ws_param_message, close = ws_param_close,
	})
	get(&app, "/health", ws_health_handler)
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		app_destroy(&app)
		return
	}
	c, head, ok := ws_test_open(t, rs.port, "/p/hello%20world")
	defer delete(head)
	if ok {
		defer ws_test_close(&c)
		testing.expect(t, app.state.param_ok, "decoded param in open")
		text_buf: [64]u8
		frame_buf: [128]u8
		for i in 0 ..< 20 {
			text := fmt.bprintf(text_buf[:], "m%d", i)
			testing.expect(t, ws_test_send(&c, ws_test_masked_text(frame_buf[:], text)))
			ws_test_expect_text(t, &c, text)
		}
		testing.expect(t, app.state.param_ok, "decoded param in every message")
		testing.expect(t, app.state.arena_ok, "ws_arena is an arena")
		testing.expect_value(t, app.state.messages, 20)
		testing.expect(t, app.state.mark_a == app.state.mark_b, "memory grew between messages")
	}
	stop(&rs)
	app_destroy(&app)
	testing.expect_value(t, len(track.allocation_map), 0)
}

// ---------------- fault 4: values and login data outlive the upgrade ----------------

@(private)
Ws_Tag :: struct {
	name: string,
}

@(private)
Ws_Value_State :: struct {
	closes: int,
}

@(private)
ws_tag_mw :: proc(c: ^Ctx(Ws_Value_State)) -> Res {
	_ = set_value(c, Ws_Tag{name = req_header(c, "X-User")})
	return next(c)
}

@(private)
ws_value_message :: proc(ws: ^Ws(Ws_Value_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	_ = data
	tag, ok := ws_value(ws, Ws_Tag)
	buf: [256]u8
	text := fmt.bprintf(buf[:], "%s|%s|%v", tag.name, ws_basic_user(ws), ok)
	_ = ws_send(ws, text)
}

@(private)
ws_value_close :: proc(ws: ^Ws(Ws_Value_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

@(test)
test_ws_values_and_basic_user_survive_upgrade :: proc(t: ^testing.T) {
	app := app_init(Ws_Value_State, Ws_Value_State{})
	defer app_destroy(&app)
	use(&app, middleware.Basic{users = []middleware.Basic_User{{name = "alice", password = "pass"}}, realm = "members"}, ws_tag_mw)
	ws(&app, "/ws", Ws_Handlers(Ws_Value_State){message = ws_value_message, close = ws_value_close})
	get(&app, "/health", ws_health_handler)
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	extra := "Authorization: Basic YWxpY2U6cGFzcw==\r\nX-User: Ada Lovelace\r\n"
	c, head, ok := ws_test_open(t, rs.port, "/ws", nil, extra)
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	// A later request reuses the loop's receive buffer.
	ws_test_noise(t, rs.port)
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "ping")))
	ws_test_expect_text(t, &c, "Ada Lovelace|alice|true")
}

// ---------------- session middleware before and after the socket ----------------

@(private)
Ws_Session_State :: struct {
	closes: int,
}

@(private)
ws_session_login :: proc(c: ^Ctx(Ws_Session_State)) -> Res {
	if !session.set(c, "name", "alice") {
		return err(500, "session set failed")
	}
	return text(200, "in")
}

@(private)
ws_session_message :: proc(ws: ^Ws(Ws_Session_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	_ = data
	name, ok := ws_session_get(ws, "name")
	buf: [128]u8
	text := fmt.bprintf(buf[:], "sess:%s:%v", name, ok)
	_ = ws_send(ws, text)
}

@(private)
ws_session_close :: proc(ws: ^Ws(Ws_Session_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

// ws_test_login posts to path and returns the session cookie as a Cookie header line.
@(private)
ws_test_login :: proc(t: ^testing.T, port: int, path: string) -> (cookie: string, ok: bool) {
	c, dial_ok := ws_test_dial(t, port)
	if !dial_ok {
		return "", false
	}
	defer ws_test_close(&c)
	req := fmt.aprintf("POST %s HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", path)
	defer delete(req)
	testing.expect(t, ws_test_send_str(&c, req))
	buf: [2048]u8
	head, hok := ws_test_head(&c, buf[:])
	if !testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 200 "), "login answer") {
		return "", false
	}
	for line in strings.split_lines_iterator(&head) {
		if strings.has_prefix(line, "Set-Cookie: ") {
			value := line[len("Set-Cookie: "):]
			semi := strings.index_byte(value, ';')
			if semi >= 0 {
				value = value[:semi]
			}
			return fmt.aprintf("Cookie: %s\r\n", value), true
		}
	}
	testing.expect(t, false, "login answer has no Set-Cookie")
	return "", false
}

@(test)
test_ws_session_get_works_for_a_socket :: proc(t: ^testing.T) {
	secret: [32]u8
	secret[0], secret[1] = 7, 9
	for store in ([2]session.Store{.Cookie, .Memory}) {
		app := app_init(Ws_Session_State, Ws_Session_State{})
		use(&app, middleware.Session{store = store, secret = secret[:], max_sessions = 8, max_bytes = 4096})
		post(&app, "/login", ws_session_login)
		ws(&app, "/ws", Ws_Handlers(Ws_Session_State){message = ws_session_message, close = ws_session_close})
		get(&app, "/health", ws_health_handler)
		testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
		rs, err := start(&app, "127.0.0.1", 0, 1)
		if !testing.expectf(t, err == .None, "start failed: %v", err) {
			app_destroy(&app)
			continue
		}
		cookie, cookie_ok := ws_test_login(t, rs.port, "/login")
		if cookie_ok {
			c, head, ok := ws_test_open(t, rs.port, "/ws", nil, cookie)
			delete(head)
			if ok {
				ws_test_noise(t, rs.port)
				buf: [64]u8
				testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "ping")))
				ws_test_expect_text(t, &c, "sess:alice:true")
				ws_test_close(&c)
			}
			delete(cookie)
		}
		stop(&rs)
		app_destroy(&app)
	}
}

// ---------------- JWT middleware before the socket ----------------

@(private)
Ws_Jwt_State :: struct {
	closes: int,
}

@(private)
ws_jwt_message :: proc(ws: ^Ws(Ws_Jwt_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	_ = data
	claims, cok := ws_claims(ws)
	hdr, hok := ws_jwt_header(ws)
	buf: [512]u8
	text := fmt.bprintf(buf[:], "%s|%s|%v|%v|%s|%s", claims.sub, claims.iss,
		ws_jwt_verified(ws), cok && hok, hdr.kid, string(ws_jwt_payload(ws)))
	_ = ws_send(ws, text)
}

@(private)
ws_jwt_close :: proc(ws: ^Ws(Ws_Jwt_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

@(test)
test_ws_jwt_claims_survive_upgrade :: proc(t: ^testing.T) {
	app := app_init(Ws_Jwt_State, Ws_Jwt_State{})
	defer app_destroy(&app)
	use(&app, batteries_jwt_config())
	ws(&app, "/ws", Ws_Handlers(Ws_Jwt_State){message = ws_jwt_message, close = ws_jwt_close})
	get(&app, "/health", ws_health_handler)
	token, terr := jwt.sign_claims(.HS256, jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET))),
		jwt.Claims{sub = "alice", iss = "issuer", exp = JWT_TEST_NOW + 1000, has_exp = true}, "kid1")
	if !testing.expect_value(t, terr, jwt.Error.None) {
		return
	}
	defer delete(token)
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	extra := fmt.aprintf("Authorization: Bearer %s\r\n", token)
	defer delete(extra)
	c, head, ok := ws_test_open(t, rs.port, "/ws", nil, extra)
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	ws_test_noise(t, rs.port)
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "ping")))
	payload: [512]u8
	opcode, n, _, _, rok := ws_test_read_frame(&c, payload[:])
	testing.expect(t, rok && opcode == 1, "jwt frame")
	got := string(payload[:n])
	testing.expect(t, strings.has_prefix(got, "alice|issuer|true|true|kid1|"), "claims kept")
	testing.expect(t, strings.contains(got, `"sub":"alice"`), "payload kept")
}

// ---------------- fault 5: close runs exactly once for each open ----------------

@(test)
test_ws_close_never_runs_when_open_never_ran :: proc(t: ^testing.T) {
	state := Ws_Basic_State{}
	route: Ws_Route(Ws_Basic_State)
	route.handlers = ws_basic_handlers()
	ws: Ws(Ws_Basic_State)
	ws.app = &state
	ws._route = rawptr(&route)
	ws._slot = -1
	dummy: ws_server.Conn
	ws_conn_on_close(&ws, &dummy, 1002, nil)
	testing.expect_value(t, state.closes, 0)
	ws_conn_on_open(&ws, &dummy)
	testing.expect_value(t, state.opens, 1)
	ws_conn_on_close(&ws, &dummy, 1000, nil)
	testing.expect_value(t, state.closes, 1)
}

// ---------------- fault 7: late middleware in front of a ws route ----------------

@(private)
Ws_Late_State :: struct {
	closes: int,
}

@(private)
ws_late_mw :: proc(c: ^Ctx(Ws_Late_State)) -> Res {
	late, ok := defer_reply(c, 2)
	if !ok {
		return err(503, "busy")
	}
	if !late_run(late, proc(c: ^Ctx(Ws_Late_State), data: rawptr) -> Res {
		_ = data
		_ = set_value(c, 7)
		return next(c)
	}) {
		return err(500, "late_run")
	}
	return later()
}

@(private)
ws_late_message :: proc(ws: ^Ws(Ws_Late_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	n, vok := ws_value(ws, int)
	buf: [64]u8
	text := fmt.bprintf(buf[:], "%s|%d|%v", string(data), n, vok)
	_ = ws_send(ws, text)
}

@(private)
ws_late_close :: proc(ws: ^Ws(Ws_Late_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

@(test)
test_ws_route_behind_late_middleware :: proc(t: ^testing.T) {
	app := app_init(Ws_Late_State, Ws_Late_State{})
	defer app_destroy(&app)
	use(&app, ws_late_mw)
	ws(&app, "/late", Ws_Handlers(Ws_Late_State){message = ws_late_message, close = ws_late_close})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/late")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "hi")))
	ws_test_expect_text(t, &c, "hi|7|true")
	ws_test_close(&c)
	wait_closed: for _ in 0 ..< 200 {
		if app.state.closes >= 1 {
			break wait_closed
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, app.state.closes, 1)
}
