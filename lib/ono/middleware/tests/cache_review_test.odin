package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import secure_headers_core "onaz:ono/middleware/secure_headers"
import "core:testing"

// Review tests for the response cache: outer headers, purge during a request, mounted apps,
// replacing a key, random seeds and the bounded sweep.

@(private)
cache_fresh_outer :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "X-Fresh", ono.req_header(c, "X-Fresh"))
	return ono.next(c)
}

@(test)
test_cache_keeps_fresh_outer_headers :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, cache_fresh_outer, middleware.Cache{})
	ono.get(&app, "/item", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cache_req(rs.port, "GET", "/item", "X-Fresh: one\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	value, _ := resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "one")
	res = cache_req(rs.port, "GET", "/item", "X-Fresh: two\r\n")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	value, _ = resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "two")
}

@(private)
cache_inner_full_path :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	c.app.hits += 1
	return ono.text(200, ono.full_path(c))
}

@(test)
test_cache_mounted_app_uses_full_path :: proc(t: ^testing.T) {
	inner := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&inner)
	ono.use(&inner, middleware.Cache{})
	ono.get(&inner, "/x", cache_inner_full_path)

	outer := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&outer)
	if !ono.mount(&outer, "/a", &inner) || !ono.mount(&outer, "/b", &inner) {
		testing.expect(t, false, "mount failed")
		return
	}
	rs, ok := core_start(t, &outer)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cache_req(rs.port, "GET", "/a/x", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, string(res.body[:res.body_len]), "/a/x")
	res = cache_req(rs.port, "GET", "/b/x", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, string(res.body[:res.body_len]), "/b/x")
	res = cache_req(rs.port, "GET", "/a/x", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, string(res.body[:res.body_len]), "/a/x")
	res = cache_req(rs.port, "GET", "/b/x", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, string(res.body[:res.body_len]), "/b/x")
	testing.expect_value(t, inner.state.hits, 2)
	ono.cache_purge(&inner, "/a")
	res = cache_req(rs.port, "GET", "/a/x", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, inner.state.hits, 3)
	res = cache_req(rs.port, "GET", "/b/x", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, inner.state.hits, 3)
	ono.cache_purge(&outer, "/b")
	res = cache_req(rs.port, "GET", "/b/x", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, inner.state.hits, 4)
}

@(private)
cache_nonce_page :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	c.app.hits += 1
	return ono.html(200, secure_headers_core.nonce(c))
}

@(test)
test_cache_never_keeps_a_page_with_a_nonce :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	csp := secure_headers_core.Csp{script_src = []string{secure_headers_core.CSP_NONCE}}
	ono.use(&app, middleware.Secure_Headers{content_security_policy = csp}, middleware.Cache{})
	ono.get(&app, "/page", cache_nonce_page)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	first := cache_req(rs.port, "GET", "/page", "")
	second := cache_req(rs.port, "GET", "/page", "")
	testing.expect_value(t, cache_xcache(&second), "MISS")
	testing.expect_value(t, app.state.hits, 2)
	testing.expect(t, len(first.body) > 0 && string(first.body[:]) != string(second.body[:]), "each page has its own nonce")
}
