package ono

import "onaz:ono/middleware"
import cache_core "onaz:ono/middleware/cache"
import "core:mem"
import "core:testing"
import "core:time"

// Tests of the response cache middleware.

@(private)
cache_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	switch c.path {
	case "/set-cookie":
		_ = set_cookie(c, Cookie{name = "sid", value = "1"})
		return text(200, "cookie")
	case "/no-store":
		_ = header(c, "Cache-Control", "no-store")
		return text(200, "no-store")
	case "/private":
		_ = header(c, "Cache-Control", "private")
		return text(200, "private")
	case "/no-cache":
		_ = header(c, "Cache-Control", "no-cache")
		return text(200, "no-cache")
	case "/vary-star":
		_ = header(c, "Vary", "*")
		return text(200, "star")
	case "/max-age-0":
		_ = header(c, "Cache-Control", "max-age=0")
		return text(200, "zero")
	case "/max-age-1":
		_ = header(c, "Cache-Control", "max-age=1")
		return text(200, "one")
	case "/missing":
		return text(404, "missing")
	case "/vary":
		return text(200, req_header(c, "X-Variant"))
	case "/custom":
		return text(200, "custom")
	case "/header":
		_ = header(c, "X-Handler", "yes")
		return text(200, "header")
	case "/stream":
		if !stream_begin(c, 200, "text/plain") {
			return Http_Error{status = 500, message = "stream"}
		}
		_, _ = write_str(c, "hello")
		_ = end(c)
		return streamed()
	case "/json":
		return compress_json(c)
	}
	data := make([]u8, 400, c.arena)
	for i in 0 ..< len(data) {
		data[i] = 'c'
	}
	return bytes(200, "text/plain; charset=utf-8", data)
}

@(private)
cache_req :: proc(port: int, method, path, extra: string) -> Test_Response {
	buf: [768]u8
	n := copy(buf[:], method)
	n += copy(buf[n:], " ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	return raw_request(port, string(buf[:n]))
}

@(private)
cache_hits :: proc(app: ^App(Test_State)) -> int {
	return app.state.hits
}

@(private)
cache_xcache :: proc(res: ^Test_Response) -> string {
	value, _ := resp_header(res, "X-Cache")
	return value
}

@(test)
test_cache_miss_hit_head_age_and_keys :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	get(&app, "/item", cache_handler)
	get(&app, "/header", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, cache_hits(&app), 1)
	res = cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, cache_hits(&app), 1)
	testing.expect_value(t, res.body_len, 400)
	_, has_age := resp_header(&res, "Age")
	testing.expect(t, has_age, "hit has Age")
	// A HEAD request is served from the GET entry with the same headers.
	head := cache_req(rs.port, "HEAD", "/item", "")
	testing.expect_value(t, cache_xcache(&head), "HIT")
	testing.expect_value(t, cache_hits(&app), 1)
	head_len, _ := resp_header(&head, "Content-Length")
	testing.expect_value(t, head_len, "400")
	// Query, path and host are part of the key.
	before := cache_hits(&app)
	res = cache_req(rs.port, "GET", "/item?x=1", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/item?x=1", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	res = cache_req(rs.port, "GET", "/item?x=2", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, cache_hits(&app), before + 2)
	res = raw_request(rs.port, "GET /item HTTP/1.1\r\nHost: y\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	// Stored headers come back on a hit.
	res = cache_req(rs.port, "GET", "/header", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/header", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	handler_header, has := resp_header(&res, "X-Handler")
	testing.expect(t, has && handler_header == "yes", "stored response headers")
}

@(test)
test_cache_vary_and_custom_key :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{vary = []string{"X-Variant"}})
	get(&app, "/vary", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/vary", "X-Variant: a\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, string(res.body[:res.body_len]), "a")
	res = cache_req(rs.port, "GET", "/vary", "X-Variant: a\r\n")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, string(res.body[:res.body_len]), "a")
	res = cache_req(rs.port, "GET", "/vary", "X-Variant: b\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, string(res.body[:res.body_len]), "b")
	res = cache_req(rs.port, "GET", "/vary", "X-Variant: b\r\n")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, string(res.body[:res.body_len]), "b")

	// A custom key procedure adds its value to the key.
	key_by_path :: proc(r: ^Request) -> string {
		return req_header(r, "X-Key")
	}
	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	use(&app2, middleware.Cache{key = key_by_path})
	get(&app2, "/custom", cache_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer stop(&rs2)
	res = cache_req(rs2.port, "GET", "/custom", "X-Key: one\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs2.port, "GET", "/custom", "X-Key: one\r\n")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	res = cache_req(rs2.port, "GET", "/custom", "X-Key: two\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
}

@(test)
test_cache_never_stores_private_answers_and_streams :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	for path in ([?]string{"/set-cookie", "/no-store", "/private", "/no-cache", "/vary-star", "/max-age-0", "/missing", "/stream"}) {
		get(&app, path, cache_handler)
	}
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	for path in ([?]string{"/set-cookie", "/no-store", "/private", "/no-cache", "/vary-star", "/max-age-0", "/missing"}) {
		before := cache_hits(&app)
		res := cache_req(rs.port, "GET", path, "")
		testing.expectf(t, res.status == 200 || (path == "/missing" && res.status == 404), "%s status", path)
		res = cache_req(rs.port, "GET", path, "")
		testing.expectf(t, cache_hits(&app) == before + 2, "%s must run twice", path)
		testing.expectf(t, cache_xcache(&res) == "MISS", "%s stays a miss", path)
	}
	before := cache_hits(&app)
	res := cache_req(rs.port, "GET", "/stream", "")
	testing.expect(t, res.ok && string(res.body[:res.body_len]) == "hello", "first stream")
	res = cache_req(rs.port, "GET", "/stream", "")
	testing.expect(t, res.ok && string(res.body[:res.body_len]) == "hello", "second stream")
	testing.expect_value(t, cache_hits(&app), before + 2)
}

@(test)
test_cache_private_requests_and_share_private :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	get(&app, "/item", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/item", "Authorization: Bearer a\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/item", "Authorization: Bearer a\r\n")
	testing.expect_value(t, cache_hits(&app), 2)
	res = cache_req(rs.port, "GET", "/item", "Cookie: sid=1\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/item", "Cookie: sid=1\r\n")
	testing.expect_value(t, cache_hits(&app), 4)

	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	use(&app2, middleware.Cache{share_private = true})
	get(&app2, "/item", cache_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer stop(&rs2)
	res = cache_req(rs2.port, "GET", "/item", "Authorization: Bearer a\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs2.port, "GET", "/item", "Authorization: Bearer a\r\n")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, cache_hits(&app2), 1)
	res = cache_req(rs2.port, "GET", "/item", "Authorization: Bearer b\r\n")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, cache_hits(&app2), 2)
}

@(test)
test_cache_max_age_response_and_config :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{max_age_seconds = 1})
	get(&app, "/item", cache_handler)
	get(&app, "/max-age-1", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	time.sleep(1100 * time.Millisecond)
	res = cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	// A response Cache-Control max-age expires the entry too.
	res = cache_req(rs.port, "GET", "/max-age-1", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/max-age-1", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	time.sleep(1100 * time.Millisecond)
	res = cache_req(rs.port, "GET", "/max-age-1", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
}

@(test)
test_cache_statuses_and_no_x_cache :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{statuses = []u16{200, 404}, no_x_cache = true})
	get(&app, "/missing", cache_handler)
	get(&app, "/item", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/missing", "")
	testing.expect_value(t, res.status, 404)
	_, has_x := resp_header(&res, "X-Cache")
	testing.expect(t, !has_x, "X-Cache off")
	res = cache_req(rs.port, "GET", "/missing", "")
	testing.expect_value(t, res.status, 404)
	testing.expect_value(t, cache_hits(&app), 1)
	res = cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_hits(&app), 2)
	res = cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_hits(&app), 2)
}

@(test)
test_cache_eviction_lru_and_max_entry_bytes :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	entry_est := size_of(cache_core.Entry) + 400 + len("text/plain; charset=utf-8") + 64
	max_bytes := 2 * entry_est + entry_est / 2
	use(&app, middleware.Cache{max_bytes = max_bytes, max_entry_bytes = max_bytes})
	for path in ([?]string{"/a", "/b", "/c"}) {
		get(&app, path, cache_handler)
	}
	get(&app, "/big", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/a", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/b", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/a", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	res = cache_req(rs.port, "GET", "/c", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	// /b was the least recently used and was evicted; /a stayed.
	res = cache_req(rs.port, "GET", "/a", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	res = cache_req(rs.port, "GET", "/b", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")

	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	use(&app2, middleware.Cache{max_entry_bytes = 100})
	get(&app2, "/a", cache_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer stop(&rs2)
	res = cache_req(rs2.port, "GET", "/a", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs2.port, "GET", "/a", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, cache_hits(&app2), 2)
}

@(test)
test_cache_purge_and_group_route_level_skip :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	g := group(&app, "/g", middleware.Cache{})
	get(&g, "/a", cache_handler)
	get(&g, "/b", cache_handler)
	get(&app, "/a/1", cache_handler)
	get(&app, "/a/2", cache_handler)
	get(&app, "/b/1", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/a/1", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/a/2", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/b/1", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	cache_purge(&app, "/a")
	res = cache_req(rs.port, "GET", "/a/1", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/a/1", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	res = cache_req(rs.port, "GET", "/b/1", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	cache_purge(&app, "")
	res = cache_req(rs.port, "GET", "/b/1", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	// Group level cache works.
	res = cache_req(rs.port, "GET", "/g/a", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/g/a", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	// A skipped route is not cached.
	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	skip_path :: proc(r: ^Request) -> bool {
		return r.path == "/free"
	}
	use(&app2, middleware.Cache{skip = skip_path})
	get(&app2, "/free", cache_handler)
	get(&app2, "/item", cache_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer stop(&rs2)
	before := cache_hits(&app2)
	res = cache_req(rs2.port, "GET", "/free", "")
	testing.expect_value(t, cache_xcache(&res), "")
	res = cache_req(rs2.port, "GET", "/free", "")
	testing.expect_value(t, cache_xcache(&res), "")
	testing.expect_value(t, cache_hits(&app2), before + 2)
	_ = cache_req(rs2.port, "GET", "/item", "")
	_ = cache_req(rs2.port, "GET", "/item", "")
	testing.expect_value(t, cache_hits(&app2), before + 3)
}

@(test)
test_cache_outside_and_inside_compression :: proc(t: ^testing.T) {
	// Cache outside compression keeps the compressed form.
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{}, middleware.Compress{min_bytes = 20})
	get(&app, "/json", compress_json)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := compress_req(rs.port, "GET", "/json", "Accept-Encoding: zstd\r\n")
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	compress_unpack_all(t, &res, "zstd", 0, 600)
	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	compress_unpack_all(t, &res, "zstd", 0, 600)
	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: gzip\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	compress_unpack_all(t, &res, "gzip", 0, 600)
	res = compress_req(rs.port, "GET", "/json", "")
	_, has := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has, "plain request gets plain answer")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = compress_req(rs.port, "GET", "/json", "")
	_, has = resp_header(&res, "Content-Encoding")
	testing.expect(t, !has, "plain answer is cached as plain")
	testing.expect_value(t, cache_xcache(&res), "HIT")

	// Compression outside the cache compresses a stored plain answer on the way out.
	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	use(&app2, middleware.Compress{min_bytes = 20}, middleware.Cache{})
	get(&app2, "/json", compress_json)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer stop(&rs2)
	res = compress_req(rs2.port, "GET", "/json", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	compress_unpack_all(t, &res, "zstd", 0, 600)
	res = compress_req(rs2.port, "GET", "/json", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	compress_unpack_all(t, &res, "zstd", 0, 600)
}

@(test)
test_cache_wrong_settings_and_leaks :: proc(t: ^testing.T) {
	bad := [?]Middleware(Test_State){
		middleware.Cache{max_age_seconds = -1},
		middleware.Cache{max_bytes = -1},
		middleware.Cache{max_entry_bytes = -1},
		middleware.Cache{vary = []string{""}},
		middleware.Cache{vary = []string{"Bad Name"}},
		middleware.Cache{vary = []string{"X-A", "x-a"}},
		middleware.Cache{statuses = []u16{99}},
		middleware.Cache{statuses = []u16{600}},
	}
	for mw, i in bad {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .Invalid && has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
	good := [?]Middleware(Test_State){
		middleware.Cache{},
		middleware.Cache{max_age_seconds = 5, max_bytes = 1024, max_entry_bytes = 512},
		middleware.Cache{vary = []string{"Accept-Language", "X-Tenant"}, statuses = []u16{200, 404}},
		middleware.Cache{share_private = true, no_x_cache = true},
	}
	for mw, i in good {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .None && !has_text, "case %d: error %v, has text %v", i, err, has_text)
	}

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	app := app_init(Test_State, Test_State{}, allocator = alloc)
	use(&app, middleware.Cache{})
	get(&app, "/item", cache_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		app_destroy(&app)
		return
	}
	_ = cache_req(rs.port, "GET", "/item", "")
	_ = cache_req(rs.port, "GET", "/item", "")
	cache_purge(&app, "/item")
	_ = cache_req(rs.port, "GET", "/item", "")
	stop(&rs)
	app_destroy(&app)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}
