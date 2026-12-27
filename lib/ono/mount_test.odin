package ono

import "onaz:ono/middleware"
import "core:fmt"
import "core:testing"

// Tests of mount: two state types, middleware order, path and pattern, values and hooks,
// setup errors, and a nested mount.

@(private)
Mount_Trace :: struct {
	buf: [128]u8,
	len: int,
}

@(private)
mt_trace :: proc(tr: ^Mount_Trace, ch: u8) {
	if tr == nil || tr.len >= len(tr.buf) {
		return
	}
	tr.buf[tr.len] = ch
	tr.len += 1
}

@(private)
Outer_State :: struct {
	name:  string,
	trace: ^Mount_Trace,
}

@(private)
Inner_State :: struct {
	name:  string,
	trace: ^Mount_Trace,
}

@(private)
Leaf_State :: struct {
	name: string,
}

@(private)
mt_ask :: proc(port: int, method, path: string) -> Test_Response {
	buf: [512]u8
	raw := fmt.bprintf(buf[:], "%s %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", method, path)
	return raw_request(port, raw)
}

@(private)
mt_expect :: proc(t: ^testing.T, port: int, method, path: string, status: int, body: string, loc := #caller_location) {
	res := mt_ask(port, method, path)
	testing.expectf(t, res.ok, "%s %s: the request failed", method, path, loc = loc)
	if res.ok {
		got := string(res.body[:res.body_len])
		testing.expectf(t, res.status == status && got == body, "%s %s: got %d %q, want %d %q", method, path, res.status, got, status, body, loc = loc)
	}
}

@(private)
mt_outer_ok :: proc(c: ^Ctx(Outer_State)) -> Res {
	return text(200, fmt.aprintf("outer:%s", c.app.name, allocator = c.arena))
}

@(private)
mt_inner_root :: proc(c: ^Ctx(Inner_State)) -> Res {
	return text(200, fmt.aprintf("%s|%s|%s|%s", c.app.name, c.path, full_path(c), route_pattern(c), allocator = c.arena))
}

@(private)
mt_inner_post :: proc(c: ^Ctx(Inner_State)) -> Res {
	id := param(c, "id") or_return
	return text(200, fmt.aprintf("%s|%s|%s|%s|%s", c.app.name, id, c.path, full_path(c), route_pattern(c), allocator = c.arena))
}

@(private)
mt_inner_urls :: proc(c: ^Ctx(Inner_State)) -> Res {
	u, ok := url_for(c, "post", "7")
	return text(200, u if ok else "!")
}

@(private)
mt_inner_shop :: proc(c: ^Ctx(Inner_State)) -> Res {
	shop := param(c, "shop") or_return
	id := param(c, "id") or_return
	u, ok := url_for(c, "item", shop, id)
	return text(200, fmt.aprintf("%s/%s|%s|%s", shop, id, u if ok else "!", route_pattern(c), allocator = c.arena))
}

@(private)
mt_inner_fail :: proc(c: ^Ctx(Inner_State)) -> Res {
	_ = c
	return err(418, "teapot")
}

@(private)
mt_outer_fail :: proc(c: ^Ctx(Outer_State)) -> Res {
	_ = c
	return err(500, "boom")
}

@(private)
mt_inner_err_handler :: proc(c: ^Ctx(Inner_State), e: Http_Error) -> Res {
	return text(e.status, fmt.aprintf("inner:%s", e.message, allocator = c.arena))
}

@(private)
mt_outer_err_handler :: proc(c: ^Ctx(Outer_State), e: Http_Error) -> Res {
	return text(e.status, fmt.aprintf("outer:%s", e.message, allocator = c.arena))
}

@(private)
mt_inner_not_found :: proc(c: ^Ctx(Inner_State)) -> Res {
	return text(404, fmt.aprintf("inner404:%s", c.path, allocator = c.arena))
}

@(private)
mt_inner_create :: proc(c: ^Ctx(Inner_State)) -> Res {
	_ = c
	return text(201, "created")
}

@(private)
mt_outer_mw :: proc(c: ^Ctx(Outer_State)) -> Res {
	mt_trace(c.app.trace, 'o')
	r := next(c)
	mt_trace(c.app.trace, 'O')
	return r
}

@(private)
mt_mount_mw :: proc(c: ^Ctx(Outer_State)) -> Res {
	mt_trace(c.app.trace, 'm')
	r := next(c)
	mt_trace(c.app.trace, 'M')
	return r
}

@(private)
mt_inner_mw_trace :: proc(c: ^Ctx(Inner_State)) -> Res {
	mt_trace(c.app.trace, 'i')
	r := next(c)
	mt_trace(c.app.trace, 'I')
	return r
}

@(private)
mt_route_mw_trace :: proc(c: ^Ctx(Inner_State)) -> Res {
	mt_trace(c.app.trace, 'r')
	r := next(c)
	mt_trace(c.app.trace, 'R')
	return r
}

@(private)
mt_inner_x :: proc(c: ^Ctx(Inner_State)) -> Res {
	mt_trace(c.app.trace, 'h')
	return text(200, "x")
}

@(private)
mt_outer_values_mw :: proc(c: ^Ctx(Outer_State)) -> Res {
	_ = set_value(c, "from-outer")
	_ = set_value(c, 99)
	_ = on_answer(c, mt_outer_answer, c.app)
	return next(c)
}

@(private)
mt_outer_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	_ = data
	_ = header(r, "X-Outer-Hook", "yes")
}

@(private)
mt_inner_values_mw :: proc(c: ^Ctx(Inner_State)) -> Res {
	_ = on_answer(c, mt_inner_answer, c.app)
	return next(c)
}

@(private)
mt_inner_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	_ = data
	_ = header(r, "X-Inner-Hook", "yes")
}

@(private)
mt_inner_values_handler :: proc(c: ^Ctx(Inner_State)) -> Res {
	s, sok := value(c, string)
	n, nok := value(c, int)
	second := set_value(c, 100) // The outer value of int stays.
	_ = header(c, "X-Inner", "1")
	return text(200, fmt.aprintf("%v|%s|%v|%d|%v", sok, s, nok, n, second, allocator = c.arena))
}

@(private)
mt_leaf_x :: proc(c: ^Ctx(Leaf_State)) -> Res {
	u, ok := url_for(c, "leaf_x")
	return text(200, fmt.aprintf("leaf:%s|%s|%s|%s", c.app.name, c.path, route_pattern(c), u if ok else "!", allocator = c.arena))
}

@(private)
mt_inner_leaf_handler :: proc(c: ^Ctx(Inner_State)) -> Res {
	_ = c
	return text(200, "should not run")
}

@(test)
test_mount_basic_paths_and_alone :: proc(t: ^testing.T) {
	inner := app_init(Inner_State, Inner_State{name = "blog"})
	defer app_destroy(&inner)
	get(&inner, "/", mt_inner_root)
	get(&inner, "/posts/:id", mt_inner_post, name = "post")
	get(&inner, "/urls", mt_inner_urls)
	testing.expect_value(t, app_error(&inner), "")

	// The same app works alone before it is mounted.
	rs1, err1 := start(&inner, "127.0.0.1", 0, 1)
	testing.expectf(t, err1 == .None, "inner start failed: %v", err1)
	if err1 == .None {
		mt_expect(t, rs1.port, "GET", "/", 200, "blog|/|/|/")
		mt_expect(t, rs1.port, "GET", "/posts/7", 200, "blog|7|/posts/7|/posts/7|/posts/:id")
		mt_expect(t, rs1.port, "GET", "/urls", 200, "/posts/7")
		stop(&rs1)
	}

	outer := app_init(Outer_State, Outer_State{name = "main"})
	defer app_destroy(&outer)
	get(&outer, "/outer/:id", mt_outer_ok, name = "post")
	get(&outer, "/ofail", mt_outer_fail)
	testing.expect(t, mount(&outer, "/blog", &inner), "mount")
	testing.expect_value(t, app_error(&outer), "")

	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "outer start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	mt_expect(t, rs.port, "GET", "/blog", 200, "blog|/|/blog|/blog/")
	mt_expect(t, rs.port, "GET", "/blog/", 200, "blog|/|/blog/|/blog/")
	mt_expect(t, rs.port, "GET", "/blog/posts/7", 200, "blog|7|/posts/7|/blog/posts/7|/blog/posts/:id")
	mt_expect(t, rs.port, "GET", "/blog/urls", 200, "/blog/posts/7")
	mt_expect(t, rs.port, "GET", "/outer/1", 200, "outer:main")
	mt_expect(t, rs.port, "GET", "/missing", 404, NOT_FOUND_BODY)
}

@(test)
test_mount_middleware_order :: proc(t: ^testing.T) {
	trace: Mount_Trace
	inner := app_init(Inner_State, Inner_State{name = "in", trace = &trace})
	defer app_destroy(&inner)
	use(&inner, mt_inner_mw_trace)
	get(&inner, "/x", mt_inner_x, mt_route_mw_trace)

	outer := app_init(Outer_State, Outer_State{name = "out", trace = &trace})
	defer app_destroy(&outer)
	use(&outer, mt_outer_mw)
	testing.expect(t, mount(&outer, "/blog", &inner, mt_mount_mw), "mount")
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	mt_expect(t, rs.port, "GET", "/blog/x", 200, "x")
	testing.expect_value(t, string(trace.buf[:trace.len]), "omirhRIMO")
}

@(test)
test_mount_prefix_values_and_group_prefix :: proc(t: ^testing.T) {
	trace: Mount_Trace
	inner := app_init(Inner_State, Inner_State{name = "shop"})
	defer app_destroy(&inner)
	get(&inner, "/items/:id", mt_inner_shop, name = "item")

	outer := app_init(Outer_State, Outer_State{name = "main", trace = &trace})
	defer app_destroy(&outer)
	api := group(&outer, "/api", mt_mount_mw)
	testing.expect(t, mount(&api, "/shops/:shop", &inner), "mount on a group")
	testing.expect_value(t, app_error(&outer), "")
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	mt_expect(t, rs.port, "GET", "/api/shops/acme/items/9", 200, "acme/9|/api/shops/acme/items/9|/api/shops/:shop/items/:id")
	testing.expect_value(t, string(trace.buf[:trace.len]), "mM")
	trace.len = 0
	mt_expect(t, rs.port, "GET", "/api/shops/acme/nope", 404, NOT_FOUND_BODY)
	testing.expect_value(t, string(trace.buf[:trace.len]), "mM")
	trace.len = 0
	mt_expect(t, rs.port, "GET", "/api/nope", 404, NOT_FOUND_BODY)
	testing.expect_value(t, string(trace.buf[:trace.len]), "mM")
}

@(test)
test_mount_handlers_errors_and_fallbacks :: proc(t: ^testing.T) {
	trace: Mount_Trace
	inner := app_init(Inner_State, Inner_State{name = "in", trace = &trace})
	defer app_destroy(&inner)
	use(&inner, mt_inner_mw_trace)
	on_error(&inner, mt_inner_err_handler)
	on_not_found(&inner, mt_inner_not_found)
	get(&inner, "/fail", mt_inner_fail)
	post(&inner, "/only", mt_inner_create)

	outer := app_init(Outer_State, Outer_State{name = "out"})
	defer app_destroy(&outer)
	on_error(&outer, mt_outer_err_handler)
	get(&outer, "/ofail", mt_outer_fail)
	testing.expect(t, mount(&outer, "/blog", &inner), "mount")
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	mt_expect(t, rs.port, "GET", "/blog/fail", 418, "inner:teapot")
	mt_expect(t, rs.port, "GET", "/ofail", 500, "outer:boom")
	mt_expect(t, rs.port, "GET", "/blog/nope", 404, "inner404:/nope")
	trace.len = 0
	res := mt_ask(rs.port, "GET", "/blog/only")
	testing.expect_value(t, res.status, 405)
	allow, _ := resp_header(&res, "allow")
	testing.expect_value(t, allow, "POST")
	testing.expect_value(t, string(trace.buf[:trace.len]), "iI")
}

@(test)
test_mount_shares_request_values_and_hooks :: proc(t: ^testing.T) {
	inner := app_init(Inner_State, Inner_State{name = "in"})
	defer app_destroy(&inner)
	use(&inner, mt_inner_values_mw)
	get(&inner, "/v", mt_inner_values_handler)
	outer := app_init(Outer_State, Outer_State{name = "out"})
	defer app_destroy(&outer)
	use(&outer, mt_outer_values_mw)
	testing.expect(t, mount(&outer, "/blog", &inner), "mount")
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	res := mt_ask(rs.port, "GET", "/blog/v")
	testing.expectf(t, res.ok, "request failed")
	got := string(res.body[:res.body_len])
	testing.expect_value(t, got, "true|from-outer|true|99|false")
	outer_hook, _ := resp_header(&res, "X-Outer-Hook")
	inner_hook, _ := resp_header(&res, "X-Inner-Hook")
	inner_hd, _ := resp_header(&res, "X-Inner")
	testing.expect_value(t, outer_hook, "yes")
	testing.expect_value(t, inner_hook, "yes")
	testing.expect_value(t, inner_hd, "1")
}

@(test)
test_mount_setup_errors :: proc(t: ^testing.T) {
	// An app cannot be mounted into itself.
	self := app_init(Outer_State, Outer_State{})
	self_ok := mount(&self, "/x", &self)
	testing.expect(t, !self_ok, "self mount must fail")
	testing.expect(t, len(app_error(&self)) > 0, "self mount must note a problem")
	app_destroy(&self)

	// The same place cannot be mounted twice.
	a := app_init(Outer_State, Outer_State{})
	b := app_init(Inner_State, Inner_State{})
	c := app_init(Inner_State, Inner_State{})
	testing.expect(t, mount(&a, "/blog", &b), "first mount")
	dup := mount(&a, "/blog/", &c)
	testing.expect(t, !dup, "second mount at the same place must fail")
	testing.expect(t, len(app_error(&a)) > 0, "duplicate mount must note a problem")
	app_destroy(&a)
	app_destroy(&b)
	app_destroy(&c)

	// A cycle between two apps is refused.
	x := app_init(Outer_State, Outer_State{})
	y := app_init(Inner_State, Inner_State{})
	testing.expect(t, mount(&x, "/y", &y), "x mounts y")
	back := mount(&y, "/x", &x)
	testing.expect(t, !back, "a cycle must fail")
	testing.expect(t, len(app_error(&y)) > 0, "a cycle must note a problem")
	app_destroy(&x)
	app_destroy(&y)

	// Bad prefixes are refused.
	bad := app_init(Outer_State, Outer_State{})
	d := app_init(Inner_State, Inner_State{})
	for prefix in ([]string{"", "blog", "/a/:x?", "/a/*"}) {
		ok := mount(&bad, prefix, &d)
		testing.expectf(t, !ok, "prefix %q must be refused", prefix)
	}
	testing.expect(t, len(app_error(&bad)) > 0, "bad prefix must note a problem")
	app_destroy(&bad)
	app_destroy(&d)
}

@(test)
test_mount_refuses_changes_after_start :: proc(t: ^testing.T) {
	inner := app_init(Inner_State, Inner_State{name = "in"})
	defer app_destroy(&inner)
	get(&inner, "/x", mt_inner_x)
	outer := app_init(Outer_State, Outer_State{name = "out"})
	defer app_destroy(&outer)
	testing.expect(t, mount(&outer, "/blog", &inner), "mount")
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	other := app_init(Inner_State, Inner_State{name = "other"})
	defer app_destroy(&other)
	late_mount := mount(&outer, "/late", &other)
	testing.expect(t, !late_mount, "mount after start must fail")
	testing.expectf(t, len(app_error(&outer)) > 0, "mount after start must note a problem")
	get(&inner, "/late", mt_inner_leaf_handler)
	testing.expectf(t, len(app_error(&inner)) > 0, "change of a mounted app after start must note a problem")
	mt_expect(t, rs.port, "GET", "/blog/x", 200, "x")
	mt_expect(t, rs.port, "GET", "/blog/late", 404, "Not Found\n")
}

@(test)
test_mount_nested_apps :: proc(t: ^testing.T) {
	leaf := app_init(Leaf_State, Leaf_State{name = "leaf"})
	defer app_destroy(&leaf)
	get(&leaf, "/x", mt_leaf_x, name = "leaf_x")

	mid := app_init(Inner_State, Inner_State{name = "mid"})
	defer app_destroy(&mid)
	testing.expect(t, mount(&mid, "/leaf", &leaf), "mid mounts leaf")

	outer := app_init(Outer_State, Outer_State{name = "out"})
	defer app_destroy(&outer)
	testing.expect(t, mount(&outer, "/mid", &mid), "outer mounts mid")
	testing.expect_value(t, app_error(&outer), "")
	testing.expect_value(t, app_error(&mid), "")
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	mt_expect(t, rs.port, "GET", "/mid/leaf/x", 200, "leaf:leaf|/x|/mid/leaf/x|/mid/leaf/x")
}

@(test)
test_mount_late_routes_two_mounts_and_recompile :: proc(t: ^testing.T) {
	one := app_init(Inner_State, Inner_State{name = "one"})
	defer app_destroy(&one)
	get(&one, "/x", mt_inner_root)
	two := app_init(Inner_State, Inner_State{name = "two"})
	defer app_destroy(&two)
	get(&two, "/y", mt_inner_root)

	outer := app_init(Outer_State, Outer_State{name = "out"})
	defer app_destroy(&outer)
	testing.expect(t, mount(&outer, "/one", &one), "mount one")
	testing.expect(t, mount(&outer, "/two", &two), "mount two")
	get(&one, "/late", mt_inner_x) // Added after the mount call, before start.
	get(&outer, "/direct", mt_outer_ok) // Added after the mount calls.
	testing.expect_value(t, app_error(&outer), "")

	for round in 0 ..< 2 {
		rs, err := start(&outer, "127.0.0.1", 0, 1)
		testing.expectf(t, err == .None, "round %d start failed: %v (%s)", round, err, app_error(&outer))
		if err != .None {
			return
		}
		mt_expect(t, rs.port, "GET", "/one/late", 200, "x")
		mt_expect(t, rs.port, "GET", "/two/y", 200, "two|/y|/two/y|/two/y")
		mt_expect(t, rs.port, "GET", "/direct", 200, "outer:out")
		mt_expect(t, rs.port, "GET", "/one/missing", 404, NOT_FOUND_BODY)
		stop(&rs)
	}
}

@(private)
mt_outer_reports :: proc(c: ^Ctx(Outer_State)) -> Res {
	res := next(c)
	_ = header(c, "X-Seen", fmt.aprintf("%s %s", middleware.language(c), c.path, allocator = c.arena))
	return res
}

@(test)
test_mount_hands_the_request_state_back :: proc(t: ^testing.T) {
	inner := app_init(Inner_State, Inner_State{name = "in"})
	defer app_destroy(&inner)
	use(&inner, middleware.Language{supported = []string{"en", "bn"}})
	get(&inner, "/x", mt_inner_root)
	outer := app_init(Outer_State, Outer_State{name = "out"})
	defer app_destroy(&outer)
	use(&outer, mt_outer_reports)
	testing.expect(t, mount(&outer, "/in", &inner), "mount")
	rs, err := start(&outer, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&outer))
	if err != .None {
		return
	}
	defer stop(&rs)
	res := mt_ask(rs.port, "GET", "/in/x?lang=bn")
	seen, has_seen := resp_header(&res, "X-Seen")
	testing.expect(t, has_seen, "the header of the outer middleware")
	testing.expect_value(t, seen, "bn /in/x")
}
