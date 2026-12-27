package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:testing"
import "core:mem"
import "core:encoding/base64"
import "core:strings"
import "core:thread"
import jwt "onaz:crypto/jwt"

@(test)
test_jwt_keys_and_optional :: proc(t: ^testing.T) {
	keys: middleware.Jwt_Keys
	defer middleware.jwt_keys_destroy(&keys)
	json := `{"keys":[{"kty":"oct","kid":"one","alg":"HS256","k":"b25vLWJhdHRlcmllcy1qd3Qtc2VjcmV0LWtleS0wMTIzNDU2Nzg5"}]}`
	testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)json), jwt.Error.None)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Jwt{keys = &keys, optional = true, verify_options = {now_unix = JWT_TEST_NOW, validate_exp = true}})
	ono.get(&app, "/x", batteries_jwt_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	token, err := jwt.sign_claims(.HS256, jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET))), jwt.Claims{sub = "alice"}, "one")
	if !testing.expect_value(t, err, jwt.Error.None) {
		return
	}
	defer delete(token)
	res := batteries_auth_req(rs.port, "/x", "Bearer", token)
	testing.expect_value(t, res.status, 200)
	testing.expect(t, contains_sub(string(res.body[:res.body_len]), `"sub":"alice"`), "verified claims")
	res = cors_req(rs.port, "GET", "/x", "")
	testing.expect_value(t, res.status, 200)
	testing.expect(t, contains_sub(string(res.body[:res.body_len]), `"verified":false`), "optional request has no claims")
	res = batteries_auth_req(rs.port, "/x", "Bearer", "bad")
	testing.expect_value(t, res.status, 401)
	invalid := `{"keys":[{"kty":"oct","kid":"one","k":"YQ"},{"kty":"oct","kid":"one","k":"Yg"}]}`
	testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)invalid), jwt.Error.Invalid_Key)
	res = batteries_auth_req(rs.port, "/x", "Bearer", token)
	testing.expect_value(t, res.status, 200)
	json2 := `{"keys":[{"kty":"oct","kid":"two","alg":"HS256","k":"b25vLWJhdHRlcmllcy1qd3Qtc2VjcmV0LWtleS0wMTIzNDU2Nzg5"}]}`
	testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)json2), jwt.Error.None)
	res = batteries_auth_req(rs.port, "/x", "Bearer", token)
	testing.expect_value(t, res.status, 401)
}

@(test)
test_jwt_key_set_rejects_duplicate_kid :: proc(t: ^testing.T) {
	keys: middleware.Jwt_Keys
	defer middleware.jwt_keys_destroy(&keys)
	json := `{"keys":[{"kty":"oct","kid":"one","k":"YQ"},{"kty":"oct","kid":"one","k":"Yg"}]}`
	testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)json), jwt.Error.Invalid_Key)
}

@(test)
test_jwt_rejects_algorithm_confusion :: proc(t: ^testing.T) {
	keys: middleware.Jwt_Keys
	defer middleware.jwt_keys_destroy(&keys)
	json := `{"keys":[{"kty":"OKP","crv":"Ed25519","kid":"public","alg":"EdDSA","x":"11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"}]}`
	if !testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)json), jwt.Error.None) {
		return
	}
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, middleware.Jwt{keys = &keys})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	public_bytes, err := base64.decode("11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo", base64.DEC_URL_TABLE, options = {.Strict, .No_Padding})
	if !testing.expect(t, err == nil, "decode public key") {
		return
	}
	defer delete(public_bytes)
	forged, sign_err := jwt.sign_claims(.HS256, jwt.Key(jwt.hmac_key_prepare(public_bytes)), jwt.Claims{sub = "attacker"}, "public")
	if !testing.expect_value(t, sign_err, jwt.Error.None) {
		return
	}
	defer delete(forged)
	res := batteries_auth_req(rs.port, "/x", "Bearer", forged)
	testing.expect_value(t, res.status, 401)
	res = batteries_auth_req(rs.port, "/x", "Bearer", "eyJhbGciOiJub25lIiwia2lkIjoicHVibGljIn0.e30.signature")
	testing.expect_value(t, res.status, 401)
}

@(private)
jwt_test_check :: proc(r: ^ono.Request, claims: jwt.Claims) -> bool {
	return r.path == "/x" && claims.sub == "accepted"
}

@(test)
test_jwt_cookie_check_and_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	cfg := batteries_jwt_config()
	cfg.from = {cookie = "auth"}
	cfg.check = jwt_test_check
	cfg.skip = cors_never_skip_health
	ono.use(&app, cfg)
	ono.get(&app, "/x", core_ok)
	ono.get(&app, "/health", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	token, err := jwt.sign_claims(.HS256, cfg.key, jwt.Claims{iss = "issuer", sub = "accepted"}, "one")
	if !testing.expect_value(t, err, jwt.Error.None) {
		return
	}
	defer delete(token)
	line, alloc_err := strings.concatenate({"Cookie: auth=", token, "\r\n"})
	if !testing.expect(t, alloc_err == nil, "build cookie") {
		return
	}
	defer delete(line)
	res := cors_req(rs.port, "GET", "/x", line)
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/health", "")
	expect_ok(t, &res, 200, "ok")
}

@(private)
Jwt_Rotation_Worker :: struct {
	port:   int,
	token:  string,
	failed: int,
}

@(private)
jwt_rotation_worker :: proc(data: rawptr) {
	w := (^Jwt_Rotation_Worker)(data)
	for _ in 0 ..< 30 {
		res := batteries_auth_req(w.port, "/x", "Bearer", w.token)
		if !res.ok || (res.status != 200 && res.status != 401) {
			w.failed += 1
		}
	}
}

@(test)
test_jwt_rotation_during_requests :: proc(t: ^testing.T) {
	keys: middleware.Jwt_Keys
	defer middleware.jwt_keys_destroy(&keys)
	first := `{"keys":[{"kty":"oct","kid":"one","alg":"HS256","k":"b25vLWJhdHRlcmllcy1qd3Qtc2VjcmV0LWtleS0wMTIzNDU2Nzg5"}]}`
	second := `{"keys":[{"kty":"oct","kid":"two","alg":"HS256","k":"b25vLWJhdHRlcmllcy1qd3Qtc2VjcmV0LWtleS0wMTIzNDU2Nzg5"}]}`
	if !testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)first), jwt.Error.None) {
		return
	}
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, middleware.Jwt{keys = &keys})
	loops := 1
	when ODIN_OS == .Linux {
		loops = 2
	}
	rs, start_err := ono.start(&app, "127.0.0.1", 0, loops)
	if !testing.expect_value(t, start_err, .None) {
		return
	}
	defer ono.stop(&rs)
	token, err := jwt.sign_claims(.HS256, jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET))), jwt.Claims{sub = "alice"}, "one")
	if !testing.expect_value(t, err, jwt.Error.None) {
		return
	}
	defer delete(token)
	workers := [2]Jwt_Rotation_Worker{{port = rs.port, token = token}, {port = rs.port, token = token}}
	threads: [2]^thread.Thread
	for &worker, i in workers {
		threads[i] = thread.create_and_start_with_data(&worker, jwt_rotation_worker)
	}
	for i in 0 ..< 80 {
		json := first if i % 2 == 0 else second
		testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)json), jwt.Error.None)
	}
	for th, i in threads {
		if th == nil {
			testing.expect(t, false, "start rotation worker")
			continue
		}
		thread.join(th)
		thread.destroy(th)
		testing.expect_value(t, workers[i].failed, 0)
	}
}

@(test)
test_jwt_invalid_settings :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, middleware.Jwt{from = {header = "X-Token", query = "token"}})
	ono.app_compile(&app)
	testing.expect(t, ono.app_error(&app) != "", "a JWT without a key must fail preparation")
}

@(test)
test_jwt_query_group_and_answer_kinds :: proc(t: ^testing.T) {
	cfg := batteries_jwt_config()
	cfg.from = {query = "token"}
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	g := ono.group(&app, "", cfg)
	ono.get(&g, "/error", cors_boom)
	ono.get(&g, "/stream", stream_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	token, err := jwt.sign_claims(.HS256, cfg.key, jwt.Claims{iss = "issuer", sub = "accepted"}, "one")
	if !testing.expect_value(t, err, jwt.Error.None) { return }
	defer delete(token)
	if !testing.expect(t, len(token) > 1 && token[0] == 'e', "expected JWT header encoding") { return }
	path, alloc_err := strings.concatenate({"/error?token=%65", token[1:]})
	if !testing.expect(t, alloc_err == nil, "build query") { return }
	defer delete(path)
	res := cors_req(rs.port, "GET", path, "")
	expect_ok(t, &res, 500, "boom")
	stream_path, stream_err := strings.concatenate({"/stream?token=", token})
	if !testing.expect(t, stream_err == nil, "build stream query") { return }
	defer delete(stream_path)
	res = cors_req(rs.port, "GET", stream_path, "")
	expect_ok(t, &res, 200, "hello stream")
	res = cors_req(rs.port, "GET", "/error?token=%ZZ", "")
	testing.expect_value(t, res.status, 401)
}

@(test)
test_jwt_legacy_header_scheme_and_claim_check :: proc(t: ^testing.T) {
	cfg := batteries_jwt_config()
	cfg.header_name, cfg.scheme, cfg.check = "X-Auth", "Token", jwt_test_check
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, cfg)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer ono.stop(&rs)
	accepted, err := jwt.sign_claims(.HS256, cfg.key, jwt.Claims{iss = "issuer", sub = "accepted"}, "")
	if !testing.expect_value(t, err, jwt.Error.None) { return }
	defer delete(accepted)
	denied, sign_err := jwt.sign_claims(.HS256, cfg.key, jwt.Claims{iss = "issuer", sub = "denied"}, "")
	if !testing.expect_value(t, sign_err, jwt.Error.None) { return }
	defer delete(denied)
	line, alloc_err := strings.concatenate({"X-Auth: Token ", accepted, "\r\n"})
	if !testing.expect(t, alloc_err == nil, "build accepted header") { return }
	defer delete(line)
	res := cors_req(rs.port, "GET", "/x", line)
	expect_ok(t, &res, 200, "ok")
	bad_line, bad_err := strings.concatenate({"X-Auth: Token ", denied, "\r\n"})
	if !testing.expect(t, bad_err == nil, "build denied header") { return }
	defer delete(bad_line)
	res = cors_req(rs.port, "GET", "/x", bad_line)
	testing.expect_value(t, res.status, 401)
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Token")
}

@(test)
test_jwt_keys_custom_allocator_and_failed_update :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	keys: middleware.Jwt_Keys
	json := `{"keys":[{"kty":"oct","kid":"one","alg":"HS256","k":"YQ"}]}`
	testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)json, alloc), jwt.Error.None)
	failure := Fail_Alloc{backing = context.allocator, limit = 0}
	fail_alloc := mem.Allocator{procedure = oa_fail_alloc_proc, data = &failure}
	testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)json, fail_alloc), jwt.Error.Out_Of_Memory)
	_, found := jwt.jwks_find_kid(&keys._set, "one")
	testing.expect(t, found, "failed replacement keeps the previous set")
	middleware.jwt_keys_destroy(&keys)
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(private)
jwt_setup_stack :: #force_no_inline proc(a: ^ono.App(Test_State)) {
	secret_buf: [len(JWT_TEST_SECRET)]u8
	copy(secret_buf[:], JWT_TEST_SECRET)
	issuer_buf: [6]u8
	copy(issuer_buf[:], "issuer")
	query_buf: [5]u8
	copy(query_buf[:], "token")
	key := jwt.Key(jwt.hmac_key_prepare(secret_buf[:]))
	ono.use(a, middleware.Jwt{
		algorithm = .HS256,
		key = key,
		verify_options = {
			now_unix = JWT_TEST_NOW,
			validate_exp = true,
			issuer = string(issuer_buf[:]),
		},
		from = {query = string(query_buf[:])},
	})
}

@(test)
test_jwt_settings_on_a_setup_stack :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	jwt_setup_stack(&app)
	testing.expect(t, core_overwrite_stack() > 0)
	ono.get(&app, "/x", batteries_jwt_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	key := jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET)))
	token, err := jwt.sign_claims(.HS256, key, jwt.Claims{iss = "issuer", sub = "alice"}, "one")
	if !testing.expect_value(t, err, jwt.Error.None) {
		return
	}
	defer delete(token)
	path, perr := strings.concatenate({"/x?token=", token})
	if !testing.expect(t, perr == nil, "build path") {
		return
	}
	defer delete(path)
	res := cors_req(rs.port, "GET", path, "")
	testing.expect_value(t, res.status, 200)
	testing.expect(t, contains_sub(string(res.body[:res.body_len]), `"sub":"alice"`), "verified claims")
}

@(test)
test_jwt_rejects_alg_none :: proc(t: ^testing.T) {
	cfg := batteries_jwt_config()
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, cfg)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	forged := [?]string{
		"eyJhbGciOiJub25lIn0.e30.signature",
		"eyJhbGciOiJub25lIiwia2lkIjoib25lIn0.e30.signature",
	}
	for token in forged {
		res := batteries_auth_req(rs.port, "/x", "Bearer", token)
		testing.expect_value(t, res.status, 401)
	}
}

@(private)
Jwt_Key_Set_Worker :: struct {
	keys:   ^middleware.Jwt_Keys,
	first:  string,
	second: string,
	failed: bool,
}

@(private)
jwt_key_set_worker :: proc(data: rawptr) {
	w := (^Jwt_Key_Set_Worker)(data)
	for i in 0 ..< 80 {
		document := w.first if i % 2 == 0 else w.second
		if middleware.jwt_keys_set(w.keys, transmute([]u8)document) != .None {
			w.failed = true
			return
		}
	}
}

@(test)
test_jwt_keys_set_from_second_thread :: proc(t: ^testing.T) {
	keys: middleware.Jwt_Keys
	defer middleware.jwt_keys_destroy(&keys)
	first := `{"keys":[{"kty":"oct","kid":"one","alg":"HS256","k":"b25vLWJhdHRlcmllcy1qd3Qtc2VjcmV0LWtleS0wMTIzNDU2Nzg5"}]}`
	second := `{"keys":[{"kty":"oct","kid":"two","alg":"HS256","k":"b25vLWJhdHRlcmllcy1qd3Qtc2VjcmV0LWtleS0wMTIzNDU2Nzg5"}]}`
	if !testing.expect_value(t, middleware.jwt_keys_set(&keys, transmute([]u8)first), jwt.Error.None) {
		return
	}
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/x", core_ok, middleware.Jwt{keys = &keys})
	loops := 1
	when ODIN_OS == .Linux {
		loops = 2
	}
	rs, start_err := ono.start(&app, "127.0.0.1", 0, loops)
	if !testing.expect_value(t, start_err, .None) {
		return
	}
	defer ono.stop(&rs)
	token, err := jwt.sign_claims(.HS256, jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET))), jwt.Claims{sub = "alice"}, "one")
	if !testing.expect_value(t, err, jwt.Error.None) {
		return
	}
	defer delete(token)
	requests := [2]Jwt_Rotation_Worker{{port = rs.port, token = token}, {port = rs.port, token = token}}
	rotator := Jwt_Key_Set_Worker{keys = &keys, first = first, second = second}
	threads: [3]^thread.Thread
	for &worker, i in requests {
		threads[i] = thread.create_and_start_with_data(&worker, jwt_rotation_worker)
	}
	threads[2] = thread.create_and_start_with_data(&rotator, jwt_key_set_worker)
	for th, i in threads {
		if th == nil {
			testing.expect(t, false, "start rotation thread")
			continue
		}
		thread.join(th)
		thread.destroy(th)
		if i < 2 {
			testing.expect_value(t, requests[i].failed, 0)
		}
	}
	testing.expect(t, !rotator.failed, "key set replacement works from another thread")
}

@(test)
test_jwt_in_mounted_app_with_outer_login :: proc(t: ^testing.T) {
	cfg := batteries_jwt_config()
	inner := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&inner)
	ono.get(&inner, "/x", batteries_jwt_handler)
	outer := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&outer)
	ono.use(&outer, cfg)
	if !testing.expect(t, ono.mount(&outer, "/sub", &inner), "mount") {
		return
	}
	rs, ok := core_start(t, &outer)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	token, err := jwt.sign_claims(.HS256, cfg.key, jwt.Claims{iss = "issuer", sub = "alice"}, "one")
	if !testing.expect_value(t, err, jwt.Error.None) {
		return
	}
	defer delete(token)
	res := batteries_auth_req(rs.port, "/sub/x", "Bearer", token)
	testing.expect_value(t, res.status, 200)
	testing.expect(t, contains_sub(string(res.body[:res.body_len]), `"sub":"alice"`), "inner claims")
}
