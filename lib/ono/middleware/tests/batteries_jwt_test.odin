package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:strings"
import "core:testing"
import jwt "onaz:crypto/jwt"

// The JWT part of batteries_test.odin, moved with the other middleware tests.

JWT_TEST_SECRET :: "ono-batteries-jwt-secret-key-0123456789"
JWT_TEST_NOW :: i64(1_700_000_000)

@(private)
batteries_secret :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private)
batteries_jwt_config :: proc() -> middleware.Jwt {
	opts := jwt.Verify_Options{
		now_unix = JWT_TEST_NOW,
		validate_exp = true,
		validate_nbf = true,
		issuer = "issuer",
	}
	key := jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET)))
	return middleware.Jwt{algorithm = .HS256, key = key, verify_options = opts}
}

@(private)
batteries_auth_req :: proc(port: int, path, scheme, tok: string) -> Test_Response {
	req := strings.concatenate([]string{
		"GET ", path, " HTTP/1.1\r\nHost: x\r\nAuthorization: ", scheme, " ", tok,
		"\r\nConnection: close\r\n\r\n",
	}, context.allocator)
	defer delete(req, context.allocator)
	return raw_request(port, req)
}

@(private)
batteries_jwt_mw :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.jwt_auth_middleware(c, batteries_jwt_config())
}

@(private)
Batteries_Jwt_Body :: struct {
	sub:      string `json:"sub"`,
	iss:      string `json:"iss"`,
	verified: bool   `json:"verified"`,
	payload:  string `json:"payload"`,
}

@(private)
batteries_jwt_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.json(c, 200, Batteries_Jwt_Body{
		c.jwt_claims.sub, c.jwt_claims.iss, c.jwt_verified, string(c.jwt_payload),
	})
}

@(test)
test_batteries_jwt_auth :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/protected", batteries_jwt_handler, batteries_jwt_mw)
	rs, err := ono.start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer ono.stop(&rs)
	key := jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET)))
	valid_tok, verr := jwt.sign_claims(.HS256, key, jwt.Claims{
		iss = "issuer",
		sub = "user-1",
		exp = JWT_TEST_NOW + 60,
		has_exp = true,
	}, "kid-1")
	testing.expect_value(t, verr, jwt.Error.None)
	defer delete(valid_tok)
	expired_tok, eerr := jwt.sign_claims(.HS256, key, jwt.Claims{
		iss = "issuer",
		sub = "expired",
		exp = JWT_TEST_NOW - 10,
		has_exp = true,
	}, "kid-1")
	testing.expect_value(t, eerr, jwt.Error.None)
	defer delete(expired_tok)
	other_key := jwt.Key(jwt.hmac_key_prepare(batteries_secret("wrong-secret-key-0123456789")))
	tampered_tok, terr := jwt.sign_claims(.HS256, other_key, jwt.Claims{
		iss = "issuer",
		sub = "user-1",
		exp = JWT_TEST_NOW + 60,
		has_exp = true,
	}, "kid-1")
	testing.expect_value(t, terr, jwt.Error.None)
	defer delete(tampered_tok)

	res := raw_request(rs.port, "GET /protected HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 401, "missing token status=%d", res.status)

	res = batteries_auth_req(rs.port, "/protected", "Basic", valid_tok)
	testing.expectf(t, res.ok && res.status == 401, "bad scheme status=%d", res.status)

	cases := [3]struct{ label, tok: string }{
		{"valid", valid_tok}, {"expired", expired_tok}, {"tampered", tampered_tok},
	}
	for tc in cases {
		res = batteries_auth_req(rs.port, "/protected", "Bearer", tc.tok)
		if tc.label == "valid" {
			testing.expectf(t, res.ok && res.status == 200, "valid token status=%d", res.status)
			if res.ok && res.status == 200 {
				body := string(res.body[:res.body_len])
				testing.expect(t, contains_sub(body, `"sub":"user-1"`), "claims sub")
				testing.expect(t, contains_sub(body, `"iss":"issuer"`), "claims iss")
				testing.expect(t, contains_sub(body, `"verified":true`), "claims verified")
				testing.expect(t, contains_sub(body, `"payload":`), "payload")
			}
		} else {
			testing.expectf(t, res.ok && res.status == 401, "%s token status=%d", tc.label, res.status)
		}
	}
}
