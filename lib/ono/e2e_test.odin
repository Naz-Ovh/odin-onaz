package ono

import "onaz:ono/middleware"
import zstdpkg "onaz:compress/zstd"
import "core:strconv"
import "core:sync"
import "core:testing"
import "core:thread"

mw_outer :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'A')
	_ = header(c, "X-Order", "before")
	r := next(c)
	log_add(c.app, 'a')
	_ = header(c, "X-Order", "after")
	return r
}
mw_inner :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'B')
	r := next(c)
	log_add(c.app, 'b')
	return r
}
mw_group :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'G')
	r := next(c)
	log_add(c.app, 'g')
	return r
}
mw_route :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'R')
	r := next(c)
	log_add(c.app, 'r')
	return r
}
mw_short :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'S')
	return text(403, "stopped")
}
onion_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	log_add(c.app, 'H')
	return text(200, "onion")
}

BIG_TEXT :: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef"
big_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, BIG_TEXT)
}
small_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "short")
}
@(test)
test_e2e_middleware_onion_cors_timing_zstd :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, mw_outer, mw_inner, middleware.cors, middleware.timing, middleware.zstd)
	g := group(&app, "/g", mw_group)
	g1 := group(&app, "/api", mw_group)
	g2 := group(&g1, "/v1", mw_route)
	get(&g2, "/items", onion_handler)
	get(&app, "/short", onion_handler, mw_short)
	put(&g, "/unused", onion_handler)
	get(&g, "/onion", onion_handler, mw_route)
	get(&app, "/big", big_handler)
	get(&app, "/small", small_handler)

	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)

	res := raw_request(rs.port, "GET /g/onion HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "onion")
	order, has_order := resp_header(&res, "X-Order")
	testing.expect(t, has_order && order == "after", "header after next must win")
	cors_origin, has_cors := resp_header(&res, "Access-Control-Allow-Origin")
	testing.expect(t, has_cors && cors_origin == "*", "CORS origin header")
	timing_val, has_timing := resp_header(&res, "X-Response-Time-Us")
	testing.expect(t, has_timing, "timing header")
	if has_timing {
		us, pok := strconv.parse_i64_of_base(timing_val, 10)
		testing.expect(t, pok && us >= 0, "timing value")
	}
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "ABGRHrgba")

	app.state.log_len = 0
	res = raw_request(rs.port, "GET /api/v1/items HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "onion")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "ABGRHrgba")

	app.state.log_len = 0
	res = raw_request(rs.port, "GET /short HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 403, "stopped")
	testing.expect_value(t, string(app.state.log[:app.state.log_len]), "ABSba")

	app.state.log_len = 0
	res = raw_request(rs.port, "OPTIONS /g/onion HTTP/1.1\r\nHost: x\r\nAccess-Control-Request-Method: GET\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 204, "preflight status %d", res.status)
	allow_methods, has_methods := resp_header(&res, "Access-Control-Allow-Methods")
	testing.expect(t, has_methods && contains_sub(allow_methods, "GET"), "CORS methods header")

	res = raw_request(rs.port, "GET /big HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, BIG_TEXT)
	_, has_ce_plain := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_ce_plain, "no compression without Accept-Encoding")

	zreq := "GET /big HTTP/1.1\r\nHost: x\r\nAccept-Encoding: zstd\r\nConnection: close\r\n\r\n"
	res = raw_request(rs.port, zreq)
	testing.expectf(t, res.ok && res.status == 200, "compressed request failed")
	ce, has_ce := resp_header(&res, "Content-Encoding")
	testing.expect(t, has_ce && ce == "zstd", "compressed Content-Encoding")
	plain, zerr := zstdpkg.decompress(res.body[:res.body_len], context.allocator)
	if zerr != .None {
		testing.expectf(t, false, "zstd decompress failed: %v", zerr)
	} else {
		defer delete(plain, context.allocator)
		testing.expect(t, string(plain) == BIG_TEXT, "zstd roundtrip mismatch")
	}

	sreq := "GET /small HTTP/1.1\r\nHost: x\r\nAccept-Encoding: zstd\r\nConnection: close\r\n\r\n"
	res = raw_request(rs.port, sreq)
	expect_ok(t, &res, 200, "short")
	_, small_ce := resp_header(&res, "Content-Encoding")
	testing.expect(t, !small_ce, "small body must not be compressed")
}
login_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = set_cookie(c, Cookie{
		name = "sid",
		value = "abc",
		path = "/",
		domain = "example.com",
		max_age = 3600,
		http_only = true,
		secure = true,
		same_site = "Lax",
	})
	_ = set_cookie(c, Cookie{name = "theme", value = "dark", max_age = -1})
	return text(200, "ok")
}
cookie_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, cookie(c, "sid"))
}
redirect_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return redirect(302, "/login")
}
stream_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	if !stream_begin(c, 200, "text/plain") {
		return err(500, "begin failed")
	}
	_, _ = write_str(c, "hello ")
	_, _ = write(c, transmute([]u8)string("stream"))
	_ = end(c)
	return streamed()
}
stream_auto_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	if !stream_begin(c, 200, "text/plain") {
		return err(500, "begin failed")
	}
	_, _ = write_str(c, "auto")
	return streamed()
}
@(test)
test_e2e_cookies_redirect_streaming :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/login", login_handler)
	get(&app, "/cookie", cookie_handler)
	get(&app, "/redirect", redirect_handler)
	get(&app, "/stream", stream_handler)
	get(&app, "/stream-auto", stream_auto_handler)

	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)

	res := raw_request(rs.port, "GET /login HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, resp_header_count(&res, "Set-Cookie"), 2)
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "sid=abc"), "sid cookie")
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "Path=/"), "cookie path")
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "Domain=example.com"), "cookie domain")
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "Max-Age=3600"), "cookie max age")
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "HttpOnly"), "cookie httponly")
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "Secure"), "cookie secure")
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "SameSite=Lax"), "cookie samesite")
	testing.expect(t, resp_any_header_contains(&res, "Set-Cookie", "Max-Age=0"), "negative cookie max age")

	res = raw_request(rs.port, "GET /cookie HTTP/1.1\r\nHost: x\r\nCookie: a=1; sid=hello; b=2\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "hello")
	res = raw_request(rs.port, "GET /cookie HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "")

	res = raw_request(rs.port, "GET /redirect HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 302, "redirect status %d", res.status)
	loc, has_loc := resp_header(&res, "Location")
	testing.expect(t, has_loc && loc == "/login", "redirect Location")

	res = raw_request(rs.port, "GET /stream HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "hello stream")
	sct, has_sct := resp_header(&res, "Content-Type")
	testing.expect(t, has_sct && sct == "text/plain", "stream content type")

	res = raw_request(rs.port, "GET /stream-auto HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "auto")
}

boom_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return err(409, "conflict")
}

num_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	n := query_i64(c, "n") or_return
	_ = n
	return text(200, "ok")
}

custom_error :: proc(c: ^Ctx(Test_State), e: Http_Error) -> Res {
	_ = c
	return text(e.status, e.message)
}

custom_not_found :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(404, "custom-not-found")
}

atomic_ping :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = sync.atomic_add(&c.app.counter, 1)
	return text(200, "pong")
}

CONC_WORKERS :: 6
CONC_LOOPS :: 8

Conc_Worker :: struct {
	port:   int,
	loops:  int,
	ok:     int,
	failed: int,
}

conc_worker_main :: proc(data: rawptr) {
	w := cast(^Conc_Worker)data
	for _ in 0 ..< w.loops {
		res := raw_request(w.port, "GET /ping HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
		if res.ok && res.status == 200 && string(res.body[:res.body_len]) == "pong" {
			w.ok += 1
		} else {
			w.failed += 1
		}
	}
}

@(test)
test_e2e_errors_not_found_and_multiloop :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	on_error(&app, custom_error)
	on_not_found(&app, custom_not_found)
	get(&app, "/boom", boom_handler)
	get(&app, "/num", num_handler)
	get(&app, "/only-get", boom_handler)
	get(&app, "/ping", atomic_ping)

	rs, err := start(&app, "127.0.0.1", 0, 4)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	testing.expect(t, rs.port > 0, "port missing")
	when ODIN_OS == .Linux {
		testing.expect_value(t, rs.loop_count, 4)
	} else {
		testing.expect_value(t, rs.loop_count, 1)
	}

	res := raw_request(rs.port, "GET /boom HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 409, "conflict")
	res = raw_request(rs.port, "GET /num?n=bad HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 400, "invalid integer query")
	res = raw_request(rs.port, "GET /nope HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 404, "custom-not-found")
	res = raw_request(rs.port, "POST /only-get HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 405, "405 status")
	allow, has_allow := resp_header(&res, "Allow")
	testing.expect(t, has_allow && contains_sub(allow, "GET"), "405 Allow header")

	workers: [CONC_WORKERS]Conc_Worker
	threads: [CONC_WORKERS]^thread.Thread
	for i in 0 ..< CONC_WORKERS {
		workers[i] = Conc_Worker{port = rs.port, loops = CONC_LOOPS}
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&workers[i], conc_worker_main)
	}
	for i in 0 ..< CONC_WORKERS {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
	}
	for i in 0 ..< CONC_WORKERS {
		testing.expectf(t, workers[i].failed == 0, "worker %d failed %d", i, workers[i].failed)
		testing.expect_value(t, workers[i].ok, CONC_LOOPS)
	}
	count := sync.atomic_load(&app.state.counter)
	testing.expect_value(t, count, CONC_WORKERS * CONC_LOOPS)
}
