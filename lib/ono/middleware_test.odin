package ono

import "onaz:ono/middleware"
import "core:testing"
import zstdpkg "onaz:compress/zstd"
import loop "onaz:net/loop"

@(private)
mw_ok_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, "ok")
}

@(private)
mw_small_compressible_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	// 128 bytes: below default ZSTD_MIN_BYTES (256), above custom min_bytes (64).
	return text(200, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
}

@(private)
mw_partner_cors :: proc(c: ^Ctx(Test_State)) -> Res {
	origins := [1]string{"https://partner.example"}
	return cors_with(c, middleware.Cors{
		allow_origins = origins[:],
		allow_methods = "GET, OPTIONS",
		allow_headers = "X-Partner-Key",
		max_age = -1,
	})
}

@(test)
test_cors_default_ships :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.cors)
	get(&app, "/ping", mw_ok_handler)

	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)

	r1 := raw_request(rs.port, "GET /ping HTTP/1.1\r\nHost: localhost\r\nOrigin: https://anywhere.example\r\nConnection: close\r\n\r\n")
	testing.expect(t, r1.ok, "default cors GET failed")
	testing.expect_value(t, r1.status, 200)
	aco, has_aco := resp_header(&r1, "Access-Control-Allow-Origin")
	testing.expect(t, has_aco && aco == "*", "expected wildcard default origin")
	_, has_cred := resp_header(&r1, "Access-Control-Allow-Credentials")
	testing.expect(t, !has_cred, "default cors must not emit Allow-Credentials")
	_, has_vary := resp_header(&r1, "Vary")
	testing.expect(t, !has_vary, "wildcard cors does not require Vary: Origin")

	r2 := raw_request(rs.port, "OPTIONS /ping HTTP/1.1\r\nHost: localhost\r\nOrigin: https://anywhere.example\r\nAccess-Control-Request-Method: GET\r\nConnection: close\r\n\r\n")
	testing.expect(t, r2.ok, "default cors OPTIONS failed")
	testing.expect_value(t, r2.status, 204)
	max_age, has_age := resp_header(&r2, "Access-Control-Max-Age")
	testing.expect(t, has_age && max_age == "86400", "expected default Max-Age 86400")
}

@(test)
test_cors_app_config :: proc(t: ^testing.T) {
	origins := [2]string{"https://app.example", "https://admin.example"}
	opts := App_Options{
		cors = middleware.Cors{
			allow_origins = origins[:],
			allow_methods = "GET, POST",
			allow_headers = "X-Token, Content-Type",
			expose_headers = "X-Request-Id",
			allow_credentials = true,
			max_age = 600,
		},
	}
	app := app_init(Test_State, Test_State{}, opts)
	defer app_destroy(&app)
	use(&app, middleware.cors)
	get(&app, "/items", mw_ok_handler)

	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)

	// Allowed origin on GET.
	r1 := raw_request(rs.port, "GET /items HTTP/1.1\r\nHost: localhost\r\nOrigin: https://app.example\r\nConnection: close\r\n\r\n")
	testing.expect(t, r1.ok, "allowed GET failed")
	testing.expect_value(t, r1.status, 200)
	aco1, has_aco1 := resp_header(&r1, "Access-Control-Allow-Origin")
	testing.expect(t, has_aco1 && aco1 == "https://app.example", "expected reflected allowed origin")
	cred1, has_cred1 := resp_header(&r1, "Access-Control-Allow-Credentials")
	testing.expect(t, has_cred1 && cred1 == "true", "expected Allow-Credentials: true")
	// The method and header lists belong to the preflight (r2), not to a plain answer.
	_, has_meth1 := resp_header(&r1, "Access-Control-Allow-Methods")
	testing.expect(t, !has_meth1, "a plain answer must not carry Allow-Methods")
	_, has_hdr1 := resp_header(&r1, "Access-Control-Allow-Headers")
	testing.expect(t, !has_hdr1, "a plain answer must not carry Allow-Headers")
	exp1, has_exp1 := resp_header(&r1, "Access-Control-Expose-Headers")
	testing.expect(t, has_exp1 && exp1 == "X-Request-Id", "expected Expose-Headers")
	vary1, has_vary1 := resp_header(&r1, "Vary")
	testing.expect(t, has_vary1 && vary1 == "Origin", "expected Vary: Origin")

	// Allowed second origin on OPTIONS preflight.
	r2 := raw_request(rs.port, "OPTIONS /items HTTP/1.1\r\nHost: localhost\r\nOrigin: https://admin.example\r\nAccess-Control-Request-Method: GET\r\nConnection: close\r\n\r\n")
	testing.expect(t, r2.ok, "allowed OPTIONS failed")
	testing.expect_value(t, r2.status, 204)
	meth2, has_meth2 := resp_header(&r2, "Access-Control-Allow-Methods")
	testing.expect(t, has_meth2 && meth2 == "GET, POST", "expected custom Allow-Methods")
	hdr2, has_hdr2 := resp_header(&r2, "Access-Control-Allow-Headers")
	testing.expect(t, has_hdr2 && hdr2 == "X-Token, Content-Type", "expected custom Allow-Headers")
	aco2, has_aco2 := resp_header(&r2, "Access-Control-Allow-Origin")
	testing.expect(t, has_aco2 && aco2 == "https://admin.example", "expected second allowed origin")
	age2, has_age2 := resp_header(&r2, "Access-Control-Max-Age")
	testing.expect(t, has_age2 && age2 == "600", "expected custom Max-Age 600")

	// Disallowed origin on GET and OPTIONS.
	r3 := raw_request(rs.port, "GET /items HTTP/1.1\r\nHost: localhost\r\nOrigin: https://evil.example\r\nConnection: close\r\n\r\n")
	testing.expect(t, r3.ok, "disallowed GET failed")
	testing.expect_value(t, r3.status, 200)
	_, has_aco3 := resp_header(&r3, "Access-Control-Allow-Origin")
	testing.expect(t, !has_aco3, "disallowed origin must not receive Allow-Origin")
	_, has_cred3 := resp_header(&r3, "Access-Control-Allow-Credentials")
	testing.expect(t, !has_cred3, "disallowed origin must not receive Allow-Credentials")
	vary3, has_vary3 := resp_header(&r3, "Vary")
	testing.expect(t, has_vary3 && vary3 == "Origin", "disallowed origin must still emit Vary: Origin")

	r4 := raw_request(rs.port, "OPTIONS /items HTTP/1.1\r\nHost: localhost\r\nOrigin: https://evil.example\r\nAccess-Control-Request-Method: GET\r\nConnection: close\r\n\r\n")
	testing.expect(t, r4.ok, "disallowed OPTIONS failed")
	testing.expect_value(t, r4.status, 204)
	_, has_aco4 := resp_header(&r4, "Access-Control-Allow-Origin")
	testing.expect(t, !has_aco4, "disallowed preflight must not receive Allow-Origin")
	_, has_age4 := resp_header(&r4, "Access-Control-Max-Age")
	testing.expect(t, !has_age4, "disallowed preflight must not receive Max-Age")
}

@(test)
test_cors_credentials_wildcard_reflects :: proc(t: ^testing.T) {
	opts := App_Options{
		cors = middleware.Cors{
			allow_credentials = true,
		},
	}
	app := app_init(Test_State, Test_State{}, opts)
	defer app_destroy(&app)
	use(&app, middleware.cors)
	get(&app, "/me", mw_ok_handler)

	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)

	r1 := raw_request(rs.port, "GET /me HTTP/1.1\r\nHost: localhost\r\nOrigin: https://client.example\r\nConnection: close\r\n\r\n")
	testing.expect(t, r1.ok, "credentials reflect GET failed")
	aco1, has_aco1 := resp_header(&r1, "Access-Control-Allow-Origin")
	testing.expect(t, has_aco1 && aco1 == "https://client.example", "credentials mode must reflect Origin instead of *")
	cred1, has_cred1 := resp_header(&r1, "Access-Control-Allow-Credentials")
	testing.expect(t, has_cred1 && cred1 == "true", "expected Allow-Credentials: true")
	vary1, has_vary1 := resp_header(&r1, "Vary")
	testing.expect(t, has_vary1 && vary1 == "Origin", "expected Vary: Origin")

	// Without Origin header, do not emit empty Allow-Origin.
	r2 := raw_request(rs.port, "GET /me HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
	testing.expect(t, r2.ok, "no-origin GET failed")
	testing.expect_value(t, r2.status, 200)
	_, has_aco2 := resp_header(&r2, "Access-Control-Allow-Origin")
	testing.expect(t, !has_aco2, "no Origin header must omit Allow-Origin in credentials mode")
}

@(test)
test_cors_per_group_override :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)

	pub := group(&app, "/public", middleware.cors)
	get(&pub, "/ping", mw_ok_handler)

	partner := group(&app, "/partner", mw_partner_cors)
	get(&partner, "/data", mw_ok_handler)
	options(&partner, "/*path", mw_ok_handler)

	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)

	r1 := raw_request(rs.port, "GET /public/ping HTTP/1.1\r\nHost: localhost\r\nOrigin: https://other.example\r\nConnection: close\r\n\r\n")
	testing.expect(t, r1.ok, "public GET failed")
	aco1, has_aco1 := resp_header(&r1, "Access-Control-Allow-Origin")
	testing.expect(t, has_aco1 && aco1 == "*", "public group expected wildcard")

	r2 := raw_request(rs.port, "OPTIONS /partner/data HTTP/1.1\r\nHost: localhost\r\nOrigin: https://partner.example\r\nAccess-Control-Request-Method: GET\r\nConnection: close\r\n\r\n")
	testing.expect(t, r2.ok, "partner OPTIONS failed")
	testing.expect_value(t, r2.status, 204)
	aco2, has_aco2 := resp_header(&r2, "Access-Control-Allow-Origin")
	testing.expect(t, has_aco2 && aco2 == "https://partner.example", "partner group expected partner origin")
	_, has_age2 := resp_header(&r2, "Access-Control-Max-Age")
	testing.expect(t, !has_age2, "negative max_age must omit Access-Control-Max-Age")

	r3 := raw_request(rs.port, "GET /partner/data HTTP/1.1\r\nHost: localhost\r\nOrigin: https://other.example\r\nConnection: close\r\n\r\n")
	testing.expect(t, r3.ok, "partner disallowed GET failed")
	testing.expect_value(t, r3.status, 200)
	_, has_aco3 := resp_header(&r3, "Access-Control-Allow-Origin")
	testing.expect(t, !has_aco3, "partner group must reject non-partner origin")
}

@(test)
test_cors_and_zstd_config_vary_merge :: proc(t: ^testing.T) {
	origins := [1]string{"https://app.example"}
	opts := App_Options{
		cors = middleware.Cors{
			allow_origins = origins[:],
		},
		zstd = middleware.Zstd{
			min_bytes = 64,
			level = 1,
		},
	}
	app := app_init(Test_State, Test_State{}, opts)
	defer app_destroy(&app)
	use(&app, middleware.cors, middleware.zstd)
	get(&app, "/small", mw_small_compressible_handler)

	rs, serr := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)

	r := raw_request(rs.port, "GET /small HTTP/1.1\r\nHost: localhost\r\nOrigin: https://app.example\r\nAccept-Encoding: zstd\r\nConnection: close\r\n\r\n")
	testing.expect(t, r.ok, "cors+zstd GET failed")
	testing.expect_value(t, r.status, 200)

	ce, has_ce := resp_header(&r, "Content-Encoding")
	testing.expect(t, has_ce && ce == "zstd", "expected zstd compression for 128-byte body with min_bytes=64")

	aco, has_aco := resp_header(&r, "Access-Control-Allow-Origin")
	testing.expect(t, has_aco && aco == "https://app.example", "expected allowed origin")

	vary, has_vary := resp_header(&r, "Vary")
	testing.expect(t, has_vary, "expected Vary header")
	testing.expect(t, contains_sub(vary, "Origin") && contains_sub(vary, "Accept-Encoding"), "Vary must preserve both Origin and Accept-Encoding")

	decompressed, derr := zstdpkg.decompress(r.body[:r.body_len], allocator = context.allocator)
	testing.expect_value(t, derr, zstdpkg.Error.None)
	if derr == .None {
		defer delete(decompressed)
		testing.expect_value(t, len(decompressed), 128)
	}
}
