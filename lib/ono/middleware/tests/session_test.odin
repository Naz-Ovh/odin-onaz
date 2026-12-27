package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"
import "core:strings"
import "core:encoding/endian"
import "core:testing"

@(private)
session_test_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	switch c.path {
	case "/set", "/stream":
		if !session_core.set(c, "name", "alice") { return ono.text(500, "set failed") }
		if c.path == "/stream" {
			if !ono.stream_begin(c, 200, "text/plain") { return ono.text(500, "stream failed") }
			_, err := ono.write_str(c, "stream")
			if err != .None || !ono.end(c) { return nil }
			return ono.streamed()
		}
		return ono.text(200, "set")
	case "/nil":
		if !session_core.set(c, "name", "alice") { return ono.text(500, "set failed") }
		return nil
	case "/error":
		if !session_core.set(c, "name", "alice") { return ono.text(500, "set failed") }
		return ono.Http_Error{status = 418, message = "error"}
	case "/get":
		v, ok := session_core.get(c, "name")
		return ono.text(200, v if ok else "empty")
	case "/renew":
		session_core.renew(c)
		return ono.text(200, "renewed")
	case "/remove":
		session_core.remove(c, "name")
		return ono.text(200, "removed")
	case "/destroy":
		session_core.destroy(c)
		return ono.text(200, "destroyed")
	case "/destroy-set":
		session_core.destroy(c)
		if !session_core.set(c, "name", "bob") { return ono.text(500, "set failed") }
		return ono.text(200, "destroy-set")
	case:
		return ono.text(404, "missing")
	}
}

@(private)
session_test_cookie :: proc(res: ^Test_Response, dst: []u8) -> string {
	ck, ok := resp_header(res, "Set-Cookie")
	if !ok { return "" }
	end := strings.index_byte(ck, ';')
	if end < 0 { end = len(ck) }
	n := copy(dst, ck[:end])
	return string(dst[:n])
}

@(private)
session_test_get :: proc(port: int, path, ck: string) -> Test_Response {
	line, err := strings.concatenate({"Cookie: ", ck, "\r\n"})
	if err != nil { return {} }
	defer delete(line)
	return cors_req(port, "GET", path, line)
}

@(test)
test_session_stores_and_stream :: proc(t: ^testing.T) {
	secret: [32]u8
	secret[0], secret[1], secret[2] = 1, 2, 3
	stores := [?]session_core.Store{.Cookie, .Memory}
	for store in stores {
		app := ono.app_init(Test_State, Test_State{})
		ono.use(&app, middleware.Session{store = store, secret = secret[:], max_sessions = 4, max_bytes = 4096})
		paths := [?]string{"/set", "/get", "/renew", "/remove", "/destroy", "/stream"}
		for path in paths {
			ono.get(&app, path, session_test_handler)
		}
		rs, ok := core_start(t, &app)
		if !ok { ono.app_destroy(&app); return }
		res := cors_req(rs.port, "GET", "/get", "")
		expect_ok(t, &res, 200, "empty")
		_, has := resp_header(&res, "Set-Cookie")
		testing.expect(t, !has, "a read of an empty session sets no cookie")
		res = cors_req(rs.port, "GET", "/set", "")
		expect_ok(t, &res, 200, "set")
		line, _ := resp_header(&res, "Set-Cookie")
		testing.expect(t, strings.contains(line, "HttpOnly") && strings.contains(line, "Secure") && strings.contains(line, "SameSite=Lax"), "secure defaults")
		cookie_buf: [4096]u8
		ck := session_test_cookie(&res, cookie_buf[:])
		res = session_test_get(rs.port, "/get", ck)
		expect_ok(t, &res, 200, "alice")
		_, has = resp_header(&res, "Set-Cookie")
		testing.expect(t, !has, "unchanged session sets no cookie")
		res = session_test_get(rs.port, "/renew", ck)
		renewed_buf: [4096]u8
		renewed := session_test_cookie(&res, renewed_buf[:])
		testing.expect(t, renewed != "" && renewed != ck, "renew changes cookie")
		res = session_test_get(rs.port, "/get", renewed)
		expect_ok(t, &res, 200, "alice")
		res = session_test_get(rs.port, "/destroy", renewed)
		line, _ = resp_header(&res, "Set-Cookie")
		testing.expect(t, strings.contains(line, "Max-Age=0"), "destroy expires cookie")
		res = cors_req(rs.port, "GET", "/stream", "")
		expect_ok(t, &res, 200, "stream")
		stream_buf: [4096]u8
		stream_cookie := session_test_cookie(&res, stream_buf[:])
		testing.expect(t, stream_cookie != "", "stream includes session cookie")
		res = session_test_get(rs.port, "/get", stream_cookie)
		expect_ok(t, &res, 200, "alice")
		ono.stop(&rs)
		ono.app_destroy(&app)
	}
}

@(test)
test_session_invalid_and_skipped :: proc(t: ^testing.T) {
	bad := ono.app_init(Test_State, Test_State{})
	ono.use(&bad, middleware.Session{secret = []u8{1, 2}})
	ono.get(&bad, "/x", core_ok)
	ono.app_compile(&bad)
	testing.expect(t, ono.app_error(&bad) != "", "invalid secret is rejected")
	ono.app_destroy(&bad)
	secret: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	grouped := ono.group(&app, "/", middleware.Session{secret = secret[:], skip = cors_never_skip_health, insecure = true, same_site = "Strict"})
	ono.get(&grouped, "/health", core_ok)
	ono.get(&grouped, "/set", session_test_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/health", "")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/set", "")
	line, _ := resp_header(&res, "Set-Cookie")
	testing.expect(t, strings.contains(line, "SameSite=Strict") && !strings.contains(line, "; Secure"), "cookie settings")
}

@(test)
test_session_rejects_repeated_cookie :: proc(t: ^testing.T) {
	secret: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	cfg := middleware.Session{secret = secret[:]}
	ono.get(&app, "/set", session_test_handler, cfg)
	ono.get(&app, "/get", session_test_handler, cfg)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	buf: [4096]u8
	ck := session_test_cookie(&res, buf[:])
	line, err := strings.concatenate({"Cookie: ", ck, "; ", ck, "\r\n"})
	if !testing.expect(t, err == nil, "make repeated cookie") { return }
	defer delete(line)
	res = cors_req(rs.port, "GET", "/get", line)
	expect_ok(t, &res, 200, "empty")
}

@(test)
test_session_cookie_rotation_and_tampering :: proc(t: ^testing.T) {
	old_key, new_key: [32]u8
	old_key[0], new_key[0] = 1, 2
	first := ono.app_init(Test_State, Test_State{})
	ono.use(&first, middleware.Session{secret = old_key[:]})
	ono.get(&first, "/set", session_test_handler)
	rs, ok := core_start(t, &first)
	if !ok { ono.app_destroy(&first); return }
	res := cors_req(rs.port, "GET", "/set", "")
	buf: [4096]u8
	ck := session_test_cookie(&res, buf[:])
	ono.stop(&rs)
	ono.app_destroy(&first)
	second := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&second)
	keys := [2][]u8{new_key[:], old_key[:]}
	ono.use(&second, middleware.Session{secrets = keys[:]})
	ono.get(&second, "/get", session_test_handler)
	rs2, ok2 := core_start(t, &second)
	if !ok2 { return }
	defer ono.stop(&rs2)
	res = session_test_get(rs2.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
	buf[len(ck) / 2] = 'A' if buf[len(ck) / 2] != 'A' else 'B'
	res = session_test_get(rs2.port, "/get", ck)
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs2.port, "/get", ck[:len(ck) - 1])
	expect_ok(t, &res, 200, "empty")
}

@(test)
test_session_memory_revokes_old_id :: proc(t: ^testing.T) {
	secret: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Memory, secret = secret[:], max_sessions = 2, max_bytes = 4096})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/renew", session_test_handler)
	ono.get(&app, "/destroy", session_test_handler)
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, err, .None) { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	old_buf, new_buf: [4096]u8
	old := session_test_cookie(&res, old_buf[:])
	res = session_test_get(rs.port, "/renew", old)
	fresh := session_test_cookie(&res, new_buf[:])
	res = session_test_get(rs.port, "/get", old)
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/get", fresh)
	expect_ok(t, &res, 200, "alice")
	res = session_test_get(rs.port, "/destroy", fresh)
	res = session_test_get(rs.port, "/get", fresh)
	expect_ok(t, &res, 200, "empty")
}

@(test)
test_session_memory_limit_and_remove :: proc(t: ^testing.T) {
	secret: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Memory, secret = secret[:], max_sessions = 1, max_bytes = 4096})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/remove", session_test_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	first_buf, second_buf: [4096]u8
	first := session_test_cookie(&res, first_buf[:])
	res = cors_req(rs.port, "GET", "/set", "")
	second := session_test_cookie(&res, second_buf[:])
	res = session_test_get(rs.port, "/get", first)
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/remove", second)
	new_buf: [4096]u8
	updated := session_test_cookie(&res, new_buf[:])
	res = session_test_get(rs.port, "/get", updated)
	expect_ok(t, &res, 200, "empty")
}

@(test)
test_session_settings_validation :: proc(t: ^testing.T) {
	key: [32]u8
	bad := [?]middleware.Session{
		{},
		{secret = key[:], cookie_name = "bad name"},
		{secret = key[:], path = "/bad;path"},
		{secret = key[:], domain = "bad\rname"},
		{secret = key[:], same_site = "wrong"},
		{secret = key[:], same_site = "None", insecure = true},
		{secret = key[:], lifetime_seconds = -1},
		{secret = key[:], idle_seconds = -1},
		{secret = key[:], max_sessions = -1},
		{secret = key[:], max_bytes = -1},
	}
	for cfg in bad {
		app := ono.app_init(Test_State, Test_State{})
		ono.use(&app, cfg)
		ono.get(&app, "/x", core_ok)
		ono.app_compile(&app)
		testing.expect(t, ono.app_error(&app) != "", "bad session settings must fail")
		ono.app_destroy(&app)
	}
}

@(test)
test_session_idle_refresh_and_error_answer :: proc(t: ^testing.T) {
	key: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{secret = key[:], idle_seconds = 10, lifetime_seconds = 100})
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/error", session_test_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	now := session_core.now()
	plain: [64]u8
	testing.expect(t, endian.put_u64(plain[:8], .Big, now + 100), "write absolute expiry")
	testing.expect(t, endian.put_u64(plain[8:16], .Big, now + 4), "write idle expiry")
	testing.expect(t, endian.put_u16(plain[16:18], .Big, 4), "write name length")
	testing.expect(t, endian.put_u16(plain[18:20], .Big, 5), "write value length")
	copy(plain[20:24], "name")
	copy(plain[24:29], "alice")
	cookie_buf: [4096]u8
	n, sealed := session_core.cookie_seal("session", key, now + 4, plain[:29], cookie_buf[8:])
	if !testing.expect(t, sealed, "seal near-expiry session") { return }
	copy(cookie_buf[:8], "session=")
	res := session_test_get(rs.port, "/get", string(cookie_buf[:8 + n]))
	expect_ok(t, &res, 200, "alice")
	_, refreshed := resp_header(&res, "Set-Cookie")
	testing.expect(t, refreshed, "near-expiry session is refreshed")
	res = cors_req(rs.port, "GET", "/error", "")
	testing.expect_value(t, res.status, 418)
	_, has_cookie := resp_header(&res, "Set-Cookie")
	testing.expect(t, has_cookie, "error answers save a changed session")
}

@(test)
test_session_cookie_scope_and_limits :: proc(t: ^testing.T) {
	key: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{
		secret = key[:], cookie_name = "sid", path = "/scope", domain = "example.com",
		same_site = "None", lifetime_seconds = 7, idle_seconds = 3,
	})
	ono.get(&app, "/set", session_test_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	line, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, has && strings.has_prefix(line, "sid=") && strings.contains(line, "; Path=/scope") && strings.contains(line, "; Domain=example.com"), "cookie scope")
	testing.expect(t, strings.contains(line, "; Max-Age=3") && strings.contains(line, "; Secure") && strings.contains(line, "; SameSite=None"), "idle and SameSite settings")
}

@(test)
test_session_memory_byte_limit :: proc(t: ^testing.T) {
	key: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Memory, secret = key[:], max_sessions = 1, max_bytes = 4})
	ono.get(&app, "/set", session_test_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 500, "set failed")
	_, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, !has, "failed set does not issue a cookie")
}

@(test)
test_session_nil_answer_saves :: proc(t: ^testing.T) {
	key: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{secret = key[:]})
	ono.get(&app, "/nil", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/nil", "")
	testing.expect_value(t, res.status, 204)
	buf: [4096]u8
	ck := session_test_cookie(&res, buf[:])
	testing.expect(t, ck != "", "nil answer includes cookie")
	res = session_test_get(rs.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
}

@(private)
session_setup_stack :: #force_no_inline proc(a: ^ono.App(Test_State)) {
	secret: [32]u8
	secret[0], secret[1] = 3, 4
	name_buf: [3]u8
	copy(name_buf[:], "sid")
	path_buf: [4]u8
	copy(path_buf[:], "/app")
	domain_buf: [11]u8
	copy(domain_buf[:], "example.com")
	same_buf: [6]u8
	copy(same_buf[:], "Strict")
	ono.use(a, middleware.Session{
		secret = secret[:],
		cookie_name = string(name_buf[:]),
		path = string(path_buf[:]),
		domain = string(domain_buf[:]),
		same_site = string(same_buf[:]),
	})
}

@(test)
test_session_settings_on_a_setup_stack :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	session_setup_stack(&app)
	testing.expect(t, core_overwrite_stack() > 0)
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	line, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, has && strings.has_prefix(line, "sid="), "copied cookie name")
	testing.expect(t, strings.contains(line, "; Path=/app") && strings.contains(line, "; Domain=example.com"), "copied cookie scope")
	testing.expect(t, strings.contains(line, "; SameSite=Strict"), "copied SameSite")
	buf: [4096]u8
	ck := session_test_cookie(&res, buf[:])
	res = session_test_get(rs.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
}

@(test)
test_session_in_mounted_app :: proc(t: ^testing.T) {
	with_outer_options := [2]bool{false, true}
	for with_outer in with_outer_options {
		secret: [32]u8
		inner := ono.app_init(Test_State, Test_State{})
		ono.use(&inner, middleware.Session{secret = secret[:], cookie_name = "inner"})
		ono.get(&inner, "/set", session_test_handler)
		ono.get(&inner, "/get", session_test_handler)
		outer := ono.app_init(Test_State, Test_State{})
		if with_outer {
			ono.use(&outer, middleware.Session{secret = secret[:], cookie_name = "outer"})
			ono.get(&outer, "/set", session_test_handler)
			ono.get(&outer, "/get", session_test_handler)
		}
		if !testing.expect(t, ono.mount(&outer, "/sub", &inner), "mount") {
			ono.app_destroy(&outer)
			ono.app_destroy(&inner)
			continue
		}
		rs, ok := core_start(t, &outer)
		if !ok {
			ono.app_destroy(&outer)
			ono.app_destroy(&inner)
			continue
		}
		res := cors_req(rs.port, "GET", "/sub/set", "")
		inner_line, has := resp_header(&res, "Set-Cookie")
		testing.expect(t, has && strings.has_prefix(inner_line, "inner="), "inner session cookie")
		buf: [4096]u8
		inner_ck := session_test_cookie(&res, buf[:])
		res = session_test_get(rs.port, "/sub/get", inner_ck)
		expect_ok(t, &res, 200, "alice")
		if with_outer {
			res = cors_req(rs.port, "GET", "/set", "")
			outer_line, outer_has := resp_header(&res, "Set-Cookie")
			testing.expect(t, outer_has && strings.has_prefix(outer_line, "outer="), "outer session cookie")
			outer_buf: [4096]u8
			outer_ck := session_test_cookie(&res, outer_buf[:])
			res = session_test_get(rs.port, "/get", outer_ck)
			expect_ok(t, &res, 200, "alice")
		}
		ono.stop(&rs)
		ono.app_destroy(&outer)
		ono.app_destroy(&inner)
	}
}

@(test)
test_session_memory_shared_by_two_loops :: proc(t: ^testing.T) {
	secret: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Memory, secret = secret[:], max_sessions = 16, max_bytes = 4096})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	loops := 1
	when ODIN_OS == .Linux {
		loops = 2
	}
	rs, err := ono.start(&app, "127.0.0.1", 0, loops)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	buf: [4096]u8
	ck := session_test_cookie(&res, buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	for _ in 0 ..< 20 {
		res = session_test_get(rs.port, "/get", ck)
		expect_ok(t, &res, 200, "alice")
	}
}

@(test)
test_session_secrets_first_key_signs_and_all_verify :: proc(t: ^testing.T) {
	old_key, new_key: [32]u8
	old_key[0], new_key[0] = 1, 2
	first := ono.app_init(Test_State, Test_State{})
	ono.use(&first, middleware.Session{secret = old_key[:]})
	ono.get(&first, "/set", session_test_handler)
	rs1, ok1 := core_start(t, &first)
	if !ok1 {
		ono.app_destroy(&first)
		return
	}
	res := cors_req(rs1.port, "GET", "/set", "")
	old_buf: [4096]u8
	old_cookie := session_test_cookie(&res, old_buf[:])
	ono.stop(&rs1)
	ono.app_destroy(&first)
	keys := [2][]u8{new_key[:], old_key[:]}
	second := ono.app_init(Test_State, Test_State{})
	ono.use(&second, middleware.Session{secrets = keys[:]})
	ono.get(&second, "/get", session_test_handler)
	ono.get(&second, "/set", session_test_handler)
	rs2, ok2 := core_start(t, &second)
	if !ok2 {
		ono.app_destroy(&second)
		return
	}
	res = session_test_get(rs2.port, "/get", old_cookie)
	expect_ok(t, &res, 200, "alice")
	res = cors_req(rs2.port, "GET", "/set", "")
	new_buf: [4096]u8
	new_cookie := session_test_cookie(&res, new_buf[:])
	ono.stop(&rs2)
	ono.app_destroy(&second)
	third := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&third)
	ono.use(&third, middleware.Session{secret = old_key[:]})
	ono.get(&third, "/get", session_test_handler)
	rs3, ok3 := core_start(t, &third)
	if !ok3 {
		return
	}
	defer ono.stop(&rs3)
	res = session_test_get(rs3.port, "/get", new_cookie)
	expect_ok(t, &res, 200, "empty")
}

