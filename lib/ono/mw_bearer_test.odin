package ono

import "core:testing"
import "core:strings"

@(test)
test_bearer_credentials :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Bearer_Config{tokens = []string{"secret"}})
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "Authorization: Bearer secret\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "")
	testing.expect_value(t, res.status, 401)
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer")
	res = cors_req(rs.port, "GET", "/x", "Authorization: Bearer wrong\r\n")
	testing.expect_value(t, res.status, 401)
	challenge, _ = resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer error=\"invalid_token\"")
	res = cors_req(rs.port, "GET", "/x", "Authorization: Bearer\r\n")
	testing.expect_value(t, res.status, 400)
	res = cors_req(rs.port, "GET", "/x", "Authorization: Bearer secret\r\nAuthorization: Bearer secret\r\n")
	testing.expect_value(t, res.status, 400)
}

@(test)
test_bearer_api_key_and_bad_config :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/x", core_ok, Bearer_Config{tokens = []string{"key"}, from = {header = "X-Api-Key"}})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "X-Api-Key: key\r\n")
	expect_ok(t, &res, 200, "ok")
	bad := app_init(Test_State, Test_State{})
	defer app_destroy(&bad)
	use(&bad, Bearer_Config{from = {header = "X-Key", query = "token"}})
	get(&bad, "/x", core_ok)
	app_compile(&bad)
	testing.expect(t, len(app_error(&bad)) > 0, "multiple sources must fail preparation")
}

@(test)
test_bearer_needs_tokens_or_check :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Bearer_Config{realm = "members"})
	get(&app, "/x", core_ok)
	app_compile(&app)
	testing.expect(t, len(app_error(&app)) > 0, "Bearer without tokens or check must fail preparation")
}

@(test)
test_token_bytes_printable :: proc(t: ^testing.T) {
	good := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~+/="
	testing.expect(t, token_bytes_printable(good), "all printable token lengths")
	testing.expect(t, token_bytes_printable(""), "empty token bytes")
	bad_chars := [?]string{"\x00", "\x20", "\x7f", "\xff"}
	prefixes := [?]string{"", "a", "ab", "abc", "abcd", "abcde", "abcdef", "abcdefg", "abcdefgh", "abcdefghi"}
	for prefix in prefixes {
		for bad in bad_chars {
			probe, err := strings.concatenate({prefix, bad, "token"})
			if !testing.expect(t, err == nil, "build probe") {
				return
			}
			testing.expect(t, !token_bytes_printable(probe), "invalid byte is refused")
			delete(probe)
		}
	}
}

@(private)
bearer_test_check :: proc(r: ^Request, token: string) -> bool {
	return r.path == "/x" && token == "valid"
}

@(test)
test_bearer_other_sources_and_skip :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	g := group(&app, "/query", Bearer_Config{tokens = []string{"valid"}, from = {query = "token"}, skip = cors_never_skip_health})
	get(&g, "/x", core_ok)
	get(&app, "/x", core_ok, Bearer_Config{from = {cookie = "auth"}, check = bearer_test_check})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/query/x?token=valid", "")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "Cookie: auth=valid\r\n")
	expect_ok(t, &res, 200, "ok")
}

@(test)
test_bearer_skip :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Bearer_Config{tokens = []string{"valid"}, skip = cors_never_skip_health})
	get(&app, "/health", core_ok)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/health", "")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "")
	testing.expect_value(t, res.status, 401)
}

@(test)
test_bearer_short_and_long_token_lengths :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	long := "123456789012345678901234567890123"
	get(&app, "/short", core_ok, Bearer_Config{tokens = []string{"x", "longer"}})
	get(&app, "/long", core_ok, Bearer_Config{tokens = []string{long}})
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/short", "Authorization: Bearer x\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/short", "Authorization: Bearer xx\r\n")
	testing.expect_value(t, res.status, 401)
	res = cors_req(rs.port, "GET", "/long", "Authorization: Bearer 123456789012345678901234567890123\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/long", "Authorization: Bearer 12345678901234567890123456789012\r\n")
	testing.expect_value(t, res.status, 401)
}

@(test)
test_bearer_query_decodes_and_rejects_bad_escapes :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/x", core_ok, Bearer_Config{tokens = []string{"a+b"}, from = {query = "token"}})
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/x?token=a%2Bb", "")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x?token=a%ZZ", "")
	testing.expect_value(t, res.status, 400)
	res = cors_req(rs.port, "GET", "/x?token=a+b", "")
	testing.expect_value(t, res.status, 400)
}

@(test)
test_bearer_error_and_stream_answers :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Bearer_Config{tokens = []string{"valid"}, realm = "members"})
	get(&app, "/error", cors_boom)
	get(&app, "/stream", stream_handler)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/error", "Authorization: Bearer valid\r\n")
	expect_ok(t, &res, 500, "boom")
	res = cors_req(rs.port, "GET", "/stream", "Authorization: Bearer valid\r\n")
	expect_ok(t, &res, 200, "hello stream")
	res = cors_req(rs.port, "GET", "/error", "Authorization: Bearer wrong\r\n")
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer realm=\"members\", error=\"invalid_token\"")
}

@(test)
test_bearer_custom_scheme_and_invalid_realm :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	cfg := Bearer_Config{tokens = []string{"valid"}, from = {header = "X-Auth", scheme = "Token"}}
	get(&app, "/x", core_ok, cfg)
	rs, ok := core_start(t, &app)
	if !ok { return }
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "X-Auth: Token valid\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "X-Auth: Bearer valid\r\n")
	testing.expect_value(t, res.status, 400)
	bad := app_init(Test_State, Test_State{})
	defer app_destroy(&bad)
	use(&bad, Bearer_Config{realm = "bad\rrealm"})
	get(&bad, "/x", core_ok)
	app_compile(&bad)
	testing.expect(t, app_error(&bad) != "", "invalid challenge realm is rejected")
}

@(private)
bearer_setup_stack :: #force_no_inline proc(a: ^App(Test_State)) {
	header_buf: [9]u8
	copy(header_buf[:], "X-Api-Key")
	realm_buf: [7]u8
	copy(realm_buf[:], "members")
	tokens := [1]string{"secret"}
	use(a, Bearer_Config{
		tokens = tokens[:],
		realm = string(realm_buf[:]),
		from = {header = string(header_buf[:])},
	})
}

@(test)
test_bearer_settings_on_a_setup_stack :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	bearer_setup_stack(&app)
	testing.expect(t, core_overwrite_stack() > 0)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cors_req(rs.port, "GET", "/x", "X-Api-Key: secret\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "GET", "/x", "X-Api-Key: wrong\r\n")
	testing.expect_value(t, res.status, 401)
	challenge, _ := resp_header(&res, "WWW-Authenticate")
	testing.expect_value(t, challenge, "Bearer realm=\"members\", error=\"invalid_token\"")
}
