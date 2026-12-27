package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"

// srs_cookie_of returns the session cookie pair of a response into dst.
@(private)
srs_cookie_of :: proc(res: ^Test_Response, dst: []u8) -> string {
	return session_test_cookie(res, dst)
}

@(test)
test_session_redis_two_servers_share_a_session :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store_a := srs_store(&fake, .Refuse)
	store_b := srs_store(&fake, .Refuse)
	app_a := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_a)
	ono.use(&app_a, middleware.Session{store = .Redis, redis = &store_a, secret = secret[:]})
	ono.get(&app_a, "/set", session_test_handler)
	ono.get(&app_a, "/get", session_test_handler)
	app_b := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_b)
	ono.use(&app_b, middleware.Session{store = .Redis, redis = &store_b, secret = secret[:]})
	ono.get(&app_b, "/set", session_test_handler)
	ono.get(&app_b, "/get", session_test_handler)
	rs_a, oka := srs_start(t, &app_a, 1)
	if !oka {
		return
	}
	defer ono.stop(&rs_a)
	rs_b, okb := srs_start(t, &app_b, 1)
	if !okb {
		return
	}
	defer ono.stop(&rs_b)
	res := cors_req(rs_a.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	testing.expect_value(t, srs_fake_counts(&fake).sets, 1)
	res = session_test_get(rs_b.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
	testing.expect_value(t, srs_fake_counts(&fake).gets, 1)
	before := srs_fake_counts(&fake)
	res = session_test_get(rs_b.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
	after := srs_fake_counts(&fake)
	testing.expect_value(t, after.sets, before.sets)
	testing.expect_value(t, after.evals, before.evals)
	testing.expect_value(t, after.expires, before.expires)
	testing.expect_value(t, after.gets, before.gets + 1)
	_, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, !has, "unchanged session sets no cookie")
}

@(test)
test_session_redis_no_cookie_and_bad_cookie_never_ask :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/set", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/get", "")
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/get", "session=!!!bad!!!")
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/get", "session=short")
	expect_ok(t, &res, 200, "empty")
	testing.expect_value(t, srs_fake_counts(&fake).total, 0)
	res = cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	testing.expect_value(t, srs_fake_counts(&fake).gets, 0)
	testing.expect_value(t, srs_fake_counts(&fake).sets, 1)
}
