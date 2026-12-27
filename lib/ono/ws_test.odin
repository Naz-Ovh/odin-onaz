package ono

import "onaz:ono/middleware"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

@(private)
Ws_Basic_State :: struct {
	opens:         int,
	closes:        int,
	messages:      int,
	drains:        int,
	last_code:     u16,
	echo:          bool,
	summary:       bool,
	server_close:  bool,
	data_matches:  bool,
	open_data_set: bool,
}

@(private)
ws_basic_open :: proc(ws: ^Ws(Ws_Basic_State)) {
	st := ws.app
	st.opens += 1
	ws.data = rawptr(st)
	st.open_data_set = true
	if st.summary {
		room, _ := ws_param(ws, "room")
		value, _ := ws_value(ws, int)
		claims, _ := ws_claims(ws)
		buf: [512]u8
		text := fmt.bprintf(buf[:], "%s|%s|%s|%d|%s|%s|%s",
			room, ws_language(ws), claims.sub, value, ws.path, ws.full_path, ws.pattern)
		_ = ws_send(ws, text)
	}
}

@(private)
ws_basic_message :: proc(ws: ^Ws(Ws_Basic_State), kind: Ws_Kind, data: []u8) {
	st := ws.app
	st.messages += 1
	if ws.data == rawptr(st) && st.open_data_set {
		st.data_matches = true
	}
	if st.server_close && kind == .Text && string(data) == "close" {
		ws_close(ws, 4000, "bye")
		return
	}
	if !st.echo {
		return
	}
	switch kind {
	case .Text:
		_ = ws_send(ws, string(data))
	case .Binary:
		_ = ws_send_binary(ws, data)
	}
}

@(private)
ws_basic_close :: proc(ws: ^Ws(Ws_Basic_State), code: u16, reason: string) {
	_ = reason
	st := ws.app
	st.closes += 1
	st.last_code = code
}

@(private)
ws_basic_drain :: proc(ws: ^Ws(Ws_Basic_State)) {
	ws.app.drains += 1
}

@(private)
ws_basic_mw :: proc(c: ^Ctx(Ws_Basic_State)) -> Res {
	_ = set_value(c, 42)
	c.jwt_claims.sub = "ada"
	c.jwt_verified = true
	return next(c)
}

@(private)
ws_basic_deny :: proc(c: ^Ctx(Ws_Basic_State)) -> Res {
	return text(401, "no")
}

@(private)
ws_basic_handlers :: proc() -> Ws_Handlers(Ws_Basic_State) {
	return Ws_Handlers(Ws_Basic_State){
		open = ws_basic_open,
		message = ws_basic_message,
		close = ws_basic_close,
		drain = ws_basic_drain,
	}
}

@(private)
ws_basic_wait_closed :: proc(st: ^Ws_Basic_State, want: int) -> bool {
	for _ in 0 ..< 400 {
		if st.closes >= want {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return st.closes >= want
}

@(test)
test_ws_echo_text_binary_and_close :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/echo", ws_basic_handlers())
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/echo")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	testing.expect_value(t, app.state.opens, 1)
	buf: [256]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "hello")))
	ws_test_expect_text(t, &c, "hello")
	payload := []u8{1, 2, 3, 4}
	masked: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_binary(masked[:], payload)))
	ws_test_expect_binary(t, &c, payload)
	testing.expect_value(t, app.state.messages, 2)
	testing.expect_value(t, app.state.data_matches, true)
	// Close from the client: the server answers and calls close once.
	close_payload := []u8{0x03, 0xe8}
	close_frame: [32]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_frame(close_frame[:], .Close, close_payload)))
	testing.expect_value(t, ws_test_expect_close(t, &c), 1000)
	testing.expect(t, ws_basic_wait_closed(&app.state, 1), "close callback ran")
	testing.expect_value(t, app.state.closes, 1)
	testing.expect_value(t, app.state.last_code, u16(1000))
}

@(test)
test_ws_middleware_refuses_and_allows :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	g := group(&app, "/api")
	ws(&g, "/mine", ws_basic_handlers(), Ws_Options{}, ws_basic_deny)
	ws(&g, "/open", ws_basic_handlers(), exact_mw_marker, ws_basic_mw)
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// Middleware refuses: a normal 401 answer, no upgrade.
	req := ws_test_upgrade_request("/api/mine")
	defer delete(req)
	c, ok := ws_test_dial(t, rs.port)
	if !ok {
		return
	}
	testing.expect(t, ws_test_send_str(&c, req))
	head_buf: [1024]u8
	head, hok := ws_test_head(&c, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 401 "), "a plain 401")
	ws_test_close(&c)
	testing.expect_value(t, app.state.opens, 0)
	// Allowed: the route middleware chain runs and the connection upgrades.
	c2, head2, ok2 := ws_test_open(t, rs.port, "/api/open")
	defer delete(head2)
	if !ok2 {
		return
	}
	defer ws_test_close(&c2)
	testing.expect_value(t, app.state.opens, 1)
	buf: [128]u8
	testing.expect(t, ws_test_send(&c2, ws_test_masked_text(buf[:], "ok")))
	ws_test_expect_text(t, &c2, "ok")
}

@(private)
exact_mw_marker :: proc(c: ^Ctx(Ws_Basic_State)) -> Res {
	return next(c)
}

@(test)
test_ws_state_copy_and_headers :: proc(t: ^testing.T) {
	supported := [2]string{"en", "pt-BR"}
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true, summary = true})
	defer app_destroy(&app)
	use(&app, middleware.Language{supported = supported[:]})
	ws(&app, "/chat/:room", ws_basic_handlers(), Ws_Options{}, ws_basic_mw)
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/chat/lobby?lang=pt-BR")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	payload: [512]u8
	opcode, n, _, _, rok := ws_test_read_frame(&c, payload[:])
	testing.expect(t, rok && opcode == 1, "open summary frame")
	testing.expect_value(t, string(payload[:n]), "lobby|pt-BR|ada|42|/chat/lobby|/chat/lobby|/chat/:room")
	// The copied values still work after the request arena is gone.
	buf: [128]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "still")))
	ws_test_expect_text(t, &c, "still")
}

@(test)
test_ws_upgrade_errors_and_origin :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	origins := []string{"https://app.example"}
	ws(&app, "/ws", ws_basic_handlers(), Ws_Options{origins = origins})
	ws(&app, "/any", ws_basic_handlers(), Ws_Options{origins = []string{"*"}})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// A plain GET gets 426 with Upgrade: websocket.
	c, ok := ws_test_dial(t, rs.port)
	if !ok {
		return
	}
	testing.expect(t, ws_test_send_str(&c, "GET /ws HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"))
	head_buf: [1024]u8
	head, hok := ws_test_head(&c, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 426 "), "426 for plain request")
	testing.expect(t, strings.contains(head, "Upgrade: websocket"), "Upgrade: websocket")
	ws_test_close(&c)
	// Wrong version gets 426 with Sec-WebSocket-Version: 13.
	c2, ok2 := ws_test_dial(t, rs.port)
	if !ok2 {
		return
	}
	bad := "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + WS_TEST_KEY + "\r\nSec-WebSocket-Version: 8\r\n\r\n"
	testing.expect(t, ws_test_send_str(&c2, bad))
	head, hok = ws_test_head(&c2, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 426 "), "426 for wrong version")
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Version: 13"), "version header")
	ws_test_close(&c2)
	// A broken upgrade gets 400.
	c3, ok3 := ws_test_dial(t, rs.port)
	if !ok3 {
		return
	}
	broken := "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n\r\n"
	testing.expect(t, ws_test_send_str(&c3, broken))
	head, hok = ws_test_head(&c3, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 400 "), "400 for broken upgrade")
	ws_test_close(&c3)
	// HTTP/1.0 cannot upgrade.
	c10, ok10 := ws_test_dial(t, rs.port)
	if !ok10 {
		return
	}
	old_http := "GET /ws HTTP/1.0\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + WS_TEST_KEY + "\r\nSec-WebSocket-Version: 13\r\n\r\n"
	testing.expect(t, ws_test_send_str(&c10, old_http))
	head, hok = ws_test_head(&c10, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 400 "), "400 for HTTP/1.0 upgrade")
	ws_test_close(&c10)
	// A foreign Origin gets 403.
	evil_req := ws_test_upgrade_request("/ws", "Origin: https://evil.example\r\n")
	defer delete(evil_req)
	c_evil, ok_evil := ws_test_dial(t, rs.port)
	if !ok_evil {
		return
	}
	testing.expect(t, ws_test_send_str(&c_evil, evil_req))
	head, hok = ws_test_head(&c_evil, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 403 "), "403 for foreign origin")
	ws_test_close(&c_evil)
	// The same origin and an allowed origin pass the check.
	req := ws_test_upgrade_request("/ws", "Origin: http://x\r\n")
	defer delete(req)
	c4, ok4 := ws_test_dial(t, rs.port)
	if !ok4 {
		return
	}
	testing.expect(t, ws_test_send_str(&c4, req))
	head, hok = ws_test_head(&c4, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "same origin upgrades")
	ws_test_close(&c4)
	req2 := ws_test_upgrade_request("/ws", "Origin: https://app.example\r\n")
	defer delete(req2)
	c5, ok5 := ws_test_dial(t, rs.port)
	if !ok5 {
		return
	}
	testing.expect(t, ws_test_send_str(&c5, req2))
	head, hok = ws_test_head(&c5, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "listed origin upgrades")
	ws_test_close(&c5)
	// "*" allows every origin.
	req3 := ws_test_upgrade_request("/any", "Origin: https://evil.example\r\n")
	defer delete(req3)
	c6, ok6 := ws_test_dial(t, rs.port)
	if !ok6 {
		return
	}
	testing.expect(t, ws_test_send_str(&c6, req3))
	head, hok = ws_test_head(&c6, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "star origin upgrades")
	ws_test_close(&c6)
}

@(test)
test_ws_app_without_route_has_no_state :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{})
	defer app_destroy(&app)
	get(&app, "/health", ws_test_health)
	testing.expect(t, app._ws == nil, "no ws route: no websocket state")
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	testing.expect(t, rs.workers[0].ws == nil, "no ws server on the loop")
	status, body := ws_test_http_get(t, rs.port, "/health")
	defer delete(body)
	testing.expect_value(t, status, 200)
}

@(test)
test_ws_first_frames_in_head_packet_and_subprotocol :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	protocols := []string{"v1", "v2"}
	ws(&app, "/ws", ws_basic_handlers(), Ws_Options{protocols = protocols})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	frames: [128]u8
	n := len(ws_test_masked_text(frames[:], "one"))
	n += len(ws_test_masked_text(frames[n:], "two"))
	c, head, ok := ws_test_open(t, rs.port, "/ws", frames[:n], "Sec-WebSocket-Protocol: v2, v1\r\n")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Protocol: v1\r\n"), "the route's first offered protocol wins")
	ws_test_expect_text(t, &c, "one")
	ws_test_expect_text(t, &c, "two")
}
