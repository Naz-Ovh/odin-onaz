package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:fmt"
import "core:testing"

// Review tests for idempotency: kept statuses, missing scope, fresh outer headers, hook memory
// failure, oldest-entry eviction across shards, bounded sweep and random seeds.

@(private)
idem_status_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	c.app.hits += 1
	switch c.path {
	case "/401":
		return ono.Http_Error{status = 401, message = "unauthorized"}
	case "/403":
		return ono.Http_Error{status = 403, message = "forbidden"}
	case "/408":
		return ono.Http_Error{status = 408, message = "timeout"}
	case "/409":
		return ono.Http_Error{status = 409, message = "conflict"}
	case "/425":
		return ono.Http_Error{status = 425, message = "too early"}
	case "/429":
		return ono.Http_Error{status = 429, message = "slow down"}
	}
	return ono.text(200, "ok")
}

@(test)
test_idempotency_does_not_keep_error_statuses :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{})
	for path in ([?]string{"/401", "/403", "/408", "/409", "/425", "/429"}) {
		ono.post(&app, path, idem_status_handler)
	}
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for path in ([?]string{"/401", "/403", "/408", "/409", "/425", "/429"}) {
		before := app.state.hits
		key := fmt.tprintf("Idempotency-Key: %s\r\n", path)
		res := idem_req(rs.port, "POST", path, "", key)
		testing.expect_value(t, res.status, 401 if path == "/401" else
			403 if path == "/403" else
			408 if path == "/408" else
			409 if path == "/409" else
			425 if path == "/425" else 429)
		_, has := resp_header(&res, "Idempotency-Replayed")
		testing.expect(t, !has, "first error is not replayed")
		res = idem_req(rs.port, "POST", path, "", key)
		_, has = resp_header(&res, "Idempotency-Replayed")
		testing.expectf(t, !has, "%s must run again", path)
		testing.expect_value(t, app.state.hits, before + 2)
	}
}

@(private)
idem_fresh_outer :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "X-Fresh", ono.req_header(c, "X-Fresh"))
	return ono.next(c)
}

@(test)
test_idempotency_keeps_fresh_outer_headers :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, idem_fresh_outer, middleware.Idempotency{})
	ono.post(&app, "/cached", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: fresh\r\nX-Fresh: one\r\n")
	testing.expect_value(t, res.status, 200)
	value, _ := resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "one")
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: fresh\r\nX-Fresh: two\r\n")
	value, _ = resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "two")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	custom, _ := resp_header(&res, "X-Custom")
	testing.expect_value(t, custom, "value")
}

@(test)
test_idempotency_without_scope_separates_users :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{})
	ono.post(&app, "/cached", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nAuthorization: Bearer a\r\n")
	testing.expect_value(t, res.status, 200)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nAuthorization: Bearer b\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nCookie: sid=a\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nAuthorization: Bearer a\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 1)
}

@(test)
test_idempotency_compress_outside_serves_both_encodings :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Compress{min_bytes = 100}, middleware.Idempotency{})
	ono.post(&app, "/large", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/large", "body", "Idempotency-Key: enc\r\nAccept-Encoding: zstd\r\n")
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	compress_unpack_all(t, &res, "zstd", 0, 2000)
	res = idem_req(rs.port, "POST", "/large", "body", "Idempotency-Key: enc\r\nAccept-Encoding: gzip\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	compress_unpack_all(t, &res, "gzip", 0, 2000)
	testing.expect_value(t, app.state.hits, 1)
}

