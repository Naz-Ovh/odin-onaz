package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"
import "core:encoding/endian"
import "core:strings"
import "core:testing"

@(test)
test_session_set_after_destroy_starts_new_session :: proc(t: ^testing.T) {
	secret: [32]u8
	keys := [1][32]u8{secret}
	for store in ([2]session_core.Store{.Cookie, .Memory}) {
		app := ono.app_init(Test_State, Test_State{})
		ono.use(&app, middleware.Session{
			store = store, secret = secret[:], lifetime_seconds = 100,
			max_sessions = 4, max_bytes = 4096,
		})
		ono.get(&app, "/set", session_test_handler)
		ono.get(&app, "/destroy-set", session_test_handler)
		ono.get(&app, "/get", session_test_handler)
		rs, ok := core_start(t, &app)
		if !ok {
			ono.app_destroy(&app)
			continue
		}
		payload: [64]u8
		payload_len := 0
		if store == .Memory {
			res := cors_req(rs.port, "GET", "/set", "")
			real_buf: [4096]u8
			real_ck := session_test_cookie(&res, real_buf[:])
			eq := strings.index_byte(real_ck, '=')
			opened: [4096]u8
			n, opened_ok := session_core.cookie_open("session", real_ck[eq + 1:], keys[:], session_core.now(), opened[:])
			if !testing.expect(t, opened_ok && n >= 48, "open old memory cookie") {
				ono.stop(&rs)
				ono.app_destroy(&app)
				continue
			}
			copy(payload[:32], opened[16:48])
			payload_len = 32
		} else {
			testing.expect(t, endian.put_u16(payload[:2], .Big, 4), "write name length")
			testing.expect(t, endian.put_u16(payload[2:4], .Big, 5), "write value length")
			copy(payload[4:8], "name")
			copy(payload[8:13], "alice")
			payload_len = 13
		}
		old_abs := session_core.now() + 10
		plain: [64]u8
		testing.expect(t, endian.put_u64(plain[:8], .Big, old_abs), "write old absolute")
		testing.expect(t, endian.put_u64(plain[8:16], .Big, old_abs), "write old expiry")
		copy(plain[16:], payload[:payload_len])
		cookie_buf: [4096]u8
		n, sealed := session_core.cookie_seal("session", secret, old_abs, plain[:16 + payload_len], cookie_buf[8:])
		if !testing.expect(t, sealed, "seal old cookie") {
			ono.stop(&rs)
			ono.app_destroy(&app)
			continue
		}
		copy(cookie_buf[:8], "session=")
		old_ck := string(cookie_buf[:8 + n])
		res := session_test_get(rs.port, "/destroy-set", old_ck)
		expect_ok(t, &res, 200, "destroy-set")
		new_buf: [4096]u8
		new_ck := session_test_cookie(&res, new_buf[:])
		testing.expect(t, new_ck != "" && new_ck != old_ck, "new session cookie")
		if new_ck != "" {
			eq := strings.index_byte(new_ck, '=')
			opened: [4096]u8
			n2, opened_ok := session_core.cookie_open("session", new_ck[eq + 1:], keys[:], session_core.now(), opened[:])
			if testing.expect(t, opened_ok && n2 >= 16, "open new cookie") {
				new_abs, _ := endian.get_u64(opened[:8], .Big)
				testing.expect(t, new_abs > old_abs + 50, "new session has a new lifetime")
			}
		}
		res = session_test_get(rs.port, "/get", new_ck)
		expect_ok(t, &res, 200, "bob")
		if store == .Memory {
			res = session_test_get(rs.port, "/get", old_ck)
			expect_ok(t, &res, 200, "empty")
		}
		ono.stop(&rs)
		ono.app_destroy(&app)
	}
}

// session_reset_twice destroys the session, fills a new one and destroys that one too.
@(private = "file")
session_reset_twice :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	session_core.destroy(c)
	if !session_core.set(c, "name", "bob") {
		return ono.text(500, "set")
	}
	session_core.destroy(c)
	return ono.text(200, "out")
}

// A logout after a reset in the same request must also end the session that the client came with.
@(test)
test_session_destroy_after_reset_ends_the_old_session :: proc(t: ^testing.T) {
	secret: [32]u8
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Memory, secret = secret[:]})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/twice", session_reset_twice)
	client, err := ono.test_client(&app)
	if !testing.expect(t, err == .None) {
		return
	}
	defer ono.test_end(client)
	a := ono.test_send(client, "GET", "/set")
	set, found := ono.test_header(&a, "Set-Cookie")
	if !testing.expect(t, found, "no session cookie") {
		return
	}
	old := strings.clone(set[:strings.index_byte(set, ';')])
	defer delete(old)
	cookie_header := []ono.Header_Pair{{name = "Cookie", value = old}}
	a = ono.test_send(client, "GET", "/get", nil, cookie_header)
	testing.expect(t, string(a.body) != "empty", "the session works before the logout")
	a = ono.test_send(client, "GET", "/twice", nil, cookie_header)
	testing.expect_value(t, string(a.body), "out")
	a = ono.test_send(client, "GET", "/get", nil, cookie_header)
	testing.expect_value(t, string(a.body), "empty")
}
