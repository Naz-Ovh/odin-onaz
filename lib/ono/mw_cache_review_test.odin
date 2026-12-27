package ono

import "core:testing"
import "core:time"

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
	use(&app, cache_fresh_outer, Cache_Config{})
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
	use(&app, Cache_Config{})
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
	use(&inner, Cache_Config{})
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
cache_live_entries :: proc(store: ^Cache_Store) -> int {
	count := 0
	for entry in store.entries {
		if entry.live {
			count += 1
		}
	}
	return count
}

@(private)
cache_test_saved :: proc(body: string) -> Saved_Response {
	copy, _ := saved_copy_slice(transmute([]u8)body, context.allocator)
	return Saved_Response{status = 200, body = copy}
}

@(test)
test_cache_store_replaces_key_seeds_and_sweeps :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Cache_Config{max_bytes = 100 * 1024, max_entry_bytes = 100 * 1024})
	data := app.mw_items[0].entries[0].data
	d := (^Cache_Data)(data)
	store := (^Cache_Store)(cache_store_make(data, context.allocator))
	if !testing.expect(t, store != nil, "store make") {
		return
	}
	defer cache_store_destroy(data, store, context.allocator)
	other := (^Cache_Store)(cache_store_make(data, context.allocator))
	if other != nil {
		testing.expect(t, store.hash_seed != other.hash_seed, "random seeds differ")
		cache_store_destroy(data, other, context.allocator)
	}
	key := transmute([]u8)string("same-key")
	info := Cache_Key_Info{key = key, path_off = 0, path_len = len(key)}
	testing.expect(t, cache_store_insert(store, d, info, cache_test_saved("one"), 60), "insert one")
	testing.expect(t, cache_store_insert(store, d, info, cache_test_saved("two"), 60), "replace key")
	handle, hit := cache_store_lookup(store, info, time.tick_now())
	testing.expect(t, hit && handle != 0, "lookup replaced key")
	if hit {
		entry := cache_entry_at(store, handle)
		testing.expect_value(t, string(entry.saved.body), "two")
		testing.expect_value(t, store.bytes_used, entry.size)
	}
	testing.expect_value(t, cache_live_entries(store), 1)

	for i in 0 ..< 10 {
		k := [16]u8{}
		k[0] = 'k'
		k[1] = u8('0' + i)
		ki := Cache_Key_Info{key = k[:2], path_off = 0, path_len = 2}
		testing.expect(t, cache_store_insert(store, d, ki, cache_test_saved(""), 0), "expired insert")
	}
	testing.expect_value(t, cache_live_entries(store), 11)
	cache_store_sweep(store)
	testing.expect(t, cache_live_entries(store) >= 1, "sweep is bounded")
	testing.expect(t, cache_live_entries(store) <= 11 - CACHE_SWEEP_BUDGET + 1, "sweep keeps a bounded step")
	cache_store_sweep(store)
	testing.expect_value(t, cache_live_entries(store), 1)
}

@(private)
cache_scratch_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	data := c._root.mw_items[0].entries[0].data
	d := (^Cache_Data)(data)
	if store := (^Cache_Store)(loop_state(c, d.loop_slot)); store != nil {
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
	use(&app, Cache_Config{})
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
	return html(200, csp_nonce(c))
}

@(test)
test_cache_never_keeps_a_page_with_a_nonce :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	csp := Csp{script_src = []string{CSP_NONCE}}
	use(&app, Secure_Headers_Config{content_security_policy = csp}, Cache_Config{})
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
