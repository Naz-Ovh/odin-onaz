package ono

import "onaz:ono/middleware"
import cache_core "onaz:ono/middleware/cache"
import secure_headers_core "onaz:ono/middleware/secure_headers"
import "core:testing"

// Review tests for the response cache: outer headers, purge during a request, mounted apps,
// replacing a key, random seeds and the bounded sweep.

@(private)
cache_fresh_outer :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = header(c, "X-Fresh", req_header(c, "X-Fresh"))
	return next(c)
}

@(test)
test_cache_keeps_fresh_outer_headers :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, cache_fresh_outer, middleware.Cache{})
	get(&app, "/item", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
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
cache_purge_during_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	cache_purge(c._root, "/purge")
	return text(200, "purged")
}

@(test)
test_cache_does_not_store_after_a_purge_in_the_handler :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	get(&app, "/purge", cache_purge_during_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/purge", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/purge", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, app.state.hits, 2)
}

@(private)
cache_inner_full_path :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	return text(200, full_path(c))
}

@(test)
test_cache_mounted_app_uses_full_path :: proc(t: ^testing.T) {
	inner := app_init(Test_State, Test_State{})
	defer app_destroy(&inner)
	use(&inner, middleware.Cache{})
	get(&inner, "/x", cache_inner_full_path)

	outer := app_init(Test_State, Test_State{})
	defer app_destroy(&outer)
	if !mount(&outer, "/a", &inner) || !mount(&outer, "/b", &inner) {
		testing.expect(t, false, "mount failed")
		return
	}
	rs, ok := core_start(t, &outer)
	if !ok {
		return
	}
	defer stop(&rs)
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
	cache_purge(&inner, "/a")
	res = cache_req(rs.port, "GET", "/a/x", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, inner.state.hits, 3)
	res = cache_req(rs.port, "GET", "/b/x", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, inner.state.hits, 3)
	cache_purge(&outer, "/b")
	res = cache_req(rs.port, "GET", "/b/x", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, inner.state.hits, 4)
}

@(private)
cache_scratch_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	data := c._root.mw_items[0].entries[0].data
	d := (^cache_core.Data)(data)
	if store := (^cache_core.Store)(loop_state(c, d.loop_slot)); store != nil {
		for i in 0 ..< len(store.key_buf) {
			store.key_buf[i] = 'x'
		}
	}
	return text(200, "scratch")
}

@(test)
test_cache_miss_key_survives_scratch_overwrite :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	get(&app, "/item", cache_scratch_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, app.state.hits, 1)
}

@(private)
cache_nonce_page :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	return html(200, secure_headers_core.nonce(c))
}

@(test)
test_cache_never_keeps_a_page_with_a_nonce :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	csp := secure_headers_core.Csp{script_src = []string{secure_headers_core.CSP_NONCE}}
	use(&app, middleware.Secure_Headers{content_security_policy = csp}, middleware.Cache{})
	get(&app, "/page", cache_nonce_page)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	first := cache_req(rs.port, "GET", "/page", "")
	second := cache_req(rs.port, "GET", "/page", "")
	testing.expect_value(t, cache_xcache(&second), "MISS")
	testing.expect_value(t, app.state.hits, 2)
	testing.expect(t, len(first.body) > 0 && string(first.body[:]) != string(second.body[:]), "each page has its own nonce")
}
