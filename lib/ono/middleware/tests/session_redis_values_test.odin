package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"
import "core:encoding/endian"
import "core:strconv"
import "core:strings"
import "core:testing"

@(test)
test_session_redis_idle_extend_only_expire :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:], lifetime_seconds = 100, idle_seconds = 10})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	eq := strings.index_byte(ck, '=')
	keys := [1][32]u8{secret}
	opened: [4096]u8
	on, opened_ok := session_core.cookie_open("session", ck[eq + 1:], keys[:], session_core.now(), opened[:])
	if !testing.expect(t, opened_ok && on >= 48, "open real cookie") {
		return
	}
	now := session_core.now()
	plain: [48]u8
	copy(plain[:8], opened[:8])
	testing.expect(t, endian.put_u64(plain[8:16], .Big, now + 4), "write idle expiry")
	copy(plain[16:], opened[16:48])
	cookie_buf: [4096]u8
	n, sealed := session_core.cookie_seal("session", secret, now + 4, plain[:], cookie_buf[8:])
	if !testing.expect(t, sealed, "seal near-expiry cookie") {
		return
	}
	copy(cookie_buf[:8], "session=")
	near_buf: [4096]u8
	near := string(cookie_buf[:8 + n])
	copy(near_buf[:], transmute([]u8)near)
	near = string(near_buf[:8 + n])
	before := srs_fake_counts(&fake)
	res = session_test_get(rs.port, "/get", near)
	expect_ok(t, &res, 200, "alice")
	after := srs_fake_counts(&fake)
	testing.expect_value(t, after.expires, before.expires + 1)
	testing.expect_value(t, after.sets, before.sets)
	testing.expect(t, srs_fake_first_ttl(&fake) > 0, "expiry extended")
	_, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, has, "refreshed cookie")
}

@(test)
test_session_redis_wrong_settings_are_startup_errors :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	bad := [3]middleware.Session{
		{store = .Redis, secret = secret[:]},
		{store = .Cookie, redis = &store, secret = secret[:]},
		{store = .Memory, redis = &store, secret = secret[:]},
	}
	for cfg in bad {
		app := ono.app_init(Test_State, Test_State{})
		ono.use(&app, cfg)
		ono.get(&app, "/x", core_ok)
		ono.app_compile(&app)
		testing.expect(t, ono.app_error(&app) != "", "wrong redis settings must fail")
		ono.app_destroy(&app)
	}
	good := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&good)
	ono.use(&good, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&good, "/x", core_ok)
	ono.app_compile(&good)
	testing.expect_value(t, ono.app_error(&good), "")
}

@(test)
test_session_redis_broken_values_are_empty :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:], max_bytes = 64})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	val_buf: [1024]u8
	good_n := srs_fake_first_value(&fake, val_buf[:])
	if !testing.expect(t, good_n >= 17, "stored value") {
		return
	}
	good: [1024]u8
	copy(good[:], val_buf[:good_n])
	bads := [3][]u8{}
	bad_ver: [64]u8
	copy(bad_ver[:], good[:good_n])
	bad_ver[0] = 9
	bads[0] = bad_ver[:good_n]
	bad_cut: [8]u8
	copy(bad_cut[:], "tiny")
	bads[1] = bad_cut[:4]
	big: [256]u8
	bn := copy(big[:], good[:17])
	bn += copy(big[bn:], transmute([]u8)string("\x00\x04\x00e"))
	bn += copy(big[bn:], "name")
	for _ in 0 ..< 100 {
		big[bn] = 'x'
		bn += 1
	}
	bads[2] = big[:bn]
	for bad in bads {
		testing.expect(t, srs_fake_replace_value(&fake, bad), "corrupt value")
		res = session_test_get(rs.port, "/get", ck)
		expect_ok(t, &res, 200, "empty")
	}
	testing.expect(t, srs_fake_replace_value(&fake, good[:good_n]), "restore value")
	res = session_test_get(rs.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
}

@(private = "file")
Srs_Wide_State :: struct {
	filler: [40]u64,
}

@(test)
test_session_redis_error_mounted_and_stream :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	inner := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&inner)
	ono.use(&inner, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&inner, "/set", session_test_handler)
	ono.get(&inner, "/get", session_test_handler)
	ono.get(&inner, "/error", session_test_handler)
	ono.get(&inner, "/stream", session_test_handler)
	// The outer State has another size, so using the wrong app type cannot stay unseen.
	outer := ono.app_init(Srs_Wide_State, Srs_Wide_State{})
	defer ono.app_destroy(&outer)
	if !testing.expect(t, ono.mount(&outer, "/sub", &inner), "mount") {
		return
	}
	rs, serr := ono.start(&outer, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/sub/error", "")
	testing.expect_value(t, res.status, 418)
	err_buf: [4096]u8
	err_ck := srs_cookie_of(&res, err_buf[:])
	testing.expect(t, err_ck != "", "error answer saves the session")
	res = session_test_get(rs.port, "/sub/get", err_ck)
	expect_ok(t, &res, 200, "alice")
	res = cors_req(rs.port, "GET", "/sub/stream", "")
	testing.expect_value(t, res.status, 500)
	_, has_stream_cookie := resp_header(&res, "Set-Cookie")
	testing.expect(t, has_stream_cookie, "refused stream stores through the error answer")
}

@(test)
test_session_redis_stream_go_on :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Go_On)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/stream", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/stream", "")
	expect_ok(t, &res, 200, "stream")
	_, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, !has, "a streamed change cannot be stored without a cookie")
	testing.expect_value(t, srs_fake_kv_count(&fake), 0)
	res = cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	res = session_test_get(rs.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
}

@(test)
test_session_redis_ttl_is_the_lifetime :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:], lifetime_seconds = 7, idle_seconds = 3})
	ono.get(&app, "/set", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ttl := srs_fake_first_ttl(&fake)
	testing.expectf(t, ttl >= 2 && ttl <= 3, "key ttl %d want the idle lifetime", ttl)
}

@(test)
test_session_redis_renew_and_destroy :: proc(t: ^testing.T) {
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
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/renew", session_test_handler)
	ono.get(&app, "/destroy", session_test_handler)
	ono.get(&app, "/destroy-set", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	old_buf, new_buf, third_buf: [4096]u8
	old_ck := srs_cookie_of(&res, old_buf[:])
	res = session_test_get(rs.port, "/renew", old_ck)
	expect_ok(t, &res, 200, "renewed")
	new_ck := srs_cookie_of(&res, new_buf[:])
	testing.expect(t, new_ck != "" && new_ck != old_ck, "renew changes cookie")
	testing.expect_value(t, srs_fake_counts(&fake).evals, 1)
	testing.expect_value(t, srs_fake_kv_count(&fake), 1)
	res = session_test_get(rs.port, "/get", old_ck)
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/get", new_ck)
	expect_ok(t, &res, 200, "alice")
	res = session_test_get(rs.port, "/destroy", new_ck)
	expect_ok(t, &res, 200, "destroyed")
	line, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, has && strings.contains(line, "Max-Age=0"), "destroy expires cookie")
	testing.expect_value(t, srs_fake_kv_count(&fake), 0)
	res = session_test_get(rs.port, "/get", new_ck)
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/destroy-set", new_ck)
	expect_ok(t, &res, 200, "destroy-set")
	third_ck := srs_cookie_of(&res, third_buf[:])
	testing.expect(t, third_ck != "" && third_ck != new_ck, "new session cookie")
	testing.expect_value(t, srs_fake_kv_count(&fake), 1)
	res = session_test_get(rs.port, "/get", third_ck)
	expect_ok(t, &res, 200, "bob")
	res = session_test_get(rs.port, "/get", new_ck)
	expect_ok(t, &res, 200, "empty")
}

@(private)
Srs_Line_Status :: enum u8 {
	Need_More,
	Ok,
	Bad,
}

// srs_line returns the bytes before the next CRLF and the position after it.
@(private)
srs_line :: proc(buf: []u8, pos: int) -> (line: []u8, next: int, status: Srs_Line_Status) {
	for i := pos; i + 1 < len(buf); i += 1 {
		if buf[i] == '\r' && buf[i + 1] == '\n' {
			return buf[pos:i], i + 2, .Ok
		}
	}
	return nil, pos, .Need_More
}

// srs_int parses a short decimal integer.
@(private)
srs_int :: proc(s: []u8) -> (int, bool) {
	if len(s) == 0 || len(s) > 9 {
		return 0, false
	}
	v := 0
	neg := false
	start := 0
	if s[0] == '-' {
		neg = true
		start = 1
	}
	for i := start; i < len(s); i += 1 {
		d := int(s[i]) - int('0')
		if d < 0 || d > 9 {
			return 0, false
		}
		v = v * 10 + d
	}
	if neg {
		v = -v
	}
	return v, true
}

// srs_put copies a literal reply into out.
@(private)
srs_put :: proc(out: []u8, pos: int, s: string) -> int {
	return pos + copy(out[pos:], transmute([]u8)s)
}

// srs_bulk writes one bulk string reply into out.
@(private)
srs_bulk :: proc(out: []u8, data: []u8) -> int {
	pos := srs_put(out, 0, "$")
	tmp: [32]u8
	pos = srs_put(out, pos, strconv.write_int(tmp[:], i64(len(data)), 10))
	pos = srs_put(out, pos, "\r\n")
	pos += copy(out[pos:], data)
	pos = srs_put(out, pos, "\r\n")
	return pos
}

// srs_int_reply writes one integer reply into out.
@(private)
srs_int_reply :: proc(out: []u8, v: int) -> int {
	pos := srs_put(out, 0, ":")
	tmp: [32]u8
	pos = srs_put(out, pos, strconv.write_int(tmp[:], i64(v), 10))
	pos = srs_put(out, pos, "\r\n")
	return pos
}

// srs_bytes_eq compares two byte slices for equality.
@(private)
srs_bytes_eq :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
