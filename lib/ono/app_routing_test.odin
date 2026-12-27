package ono

import "core:fmt"
import "core:strings"
import "core:testing"

// App-level tests of the routing features: the routes are registered on an App and requests go over
// a socket. The router itself is tested in router_routing_test.odin and the random tests.

ar_tag_a :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "A")
}

ar_tag_b :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "B")
}

ar_tag_c :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "C")
}

// ar_show answers with the parameters of the route: "key=value,key=value".
ar_show :: proc(c: ^Ctx(Test_State)) -> Res {
	b := strings.builder_make(c.arena)
	for i in 0 ..< c.param_count {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, c.params[i].key)
		strings.write_byte(&b, '=')
		strings.write_string(&b, c.params[i].value)
	}
	return text(200, strings.to_string(b))
}

// ar_who answers with the method that the handler saw.
ar_who :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, strings.concatenate({"M:", method(c)}, c.arena))
}

// ask sends one request with a Host header and returns the answer.
ask :: proc(port: int, method, path: string, host := "x") -> Test_Response {
	buf: [512]u8
	raw := fmt.bprintf(buf[:], "%s %s HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", method, path, host)
	return raw_request(port, raw)
}

// expect_answer checks the status and the body of one request.
expect_answer :: proc(t: ^testing.T, port: int, method, path: string, status: int, body: string, host := "x", loc := #caller_location) {
	res := ask(port, method, path, host)
	testing.expectf(t, res.ok, "%s %s (host %s): the request failed", method, path, host, loc = loc)
	if res.ok {
		got := string(res.body[:res.body_len])
		testing.expectf(t, res.status == status && got == body, "%s %s (host %s): got %d %q, want %d %q", method, path, host, res.status, got, status, body, loc = loc)
	}
}

// expect_head checks the status of a HEAD request. The answer has no body, which raw_request does not expect.
expect_head :: proc(t: ^testing.T, port: int, path: string, status: int, loc := #caller_location) {
	res := ask(port, "HEAD", path)
	testing.expectf(t, res.status == status, "HEAD %s: got %d, want %d", path, res.status, status, loc = loc)
}

NOT_FOUND_BODY :: "Not Found\n"

@(test)
test_app_all_and_on :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	all(&app, "/any", ar_who)
	get(&app, "/any", ar_tag_b)
	on(&app, {"PUT", "PURGE"}, {"/m1", "/m2"}, ar_tag_c)
	all(&app, "/only", ar_who)
	get(&app, "/only/deep", ar_tag_a)
	testing.expectf(t, app_error(&app) == "", "unexpected problem: %s", app_error(&app))

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)

	expect_answer(t, rs.port, "GET", "/any", 200, "B") // The exact method wins over `all`.
	expect_answer(t, rs.port, "POST", "/any", 200, "M:POST")
	expect_answer(t, rs.port, "PURGE", "/any", 200, "M:PURGE") // A method no other route names.
	expect_head(t, rs.port, "/any", 200) // HEAD takes the GET route before `all`.
	expect_head(t, rs.port, "/only", 200) // No GET route there: `all` answers HEAD.
	expect_head(t, rs.port, "/nothing", 404)
	expect_answer(t, rs.port, "PUT", "/m2", 200, "C")
	expect_answer(t, rs.port, "PURGE", "/m1", 200, "C")
	res := ask(rs.port, "POST", "/m1")
	testing.expect_value(t, res.status, 405)
	allow, _ := resp_header(&res, "allow")
	testing.expect_value(t, allow, "PUT, PURGE") // The custom method is in the allow list.
}

@(test)
test_app_optional_and_rule_and_star :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/posts/:type?", ar_show)
	get(&app, "/n/:id{[0-9]+}", ar_show)
	get(&app, "/n/:slug", ar_show)
	get(&app, "/wild/*/card", ar_tag_a)
	get(&app, "/wild/*/card/:k", ar_show)
	testing.expectf(t, app_error(&app) == "", "unexpected problem: %s", app_error(&app))

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)

	expect_answer(t, rs.port, "GET", "/posts", 200, "") // The parameter is missing.
	expect_answer(t, rs.port, "GET", "/posts/news", 200, "type=news")
	expect_answer(t, rs.port, "GET", "/n/42", 200, "id=42")
	expect_answer(t, rs.port, "GET", "/n/4x", 200, "slug=4x") // No rule matches: the search goes on.
	expect_answer(t, rs.port, "GET", "/wild/anything/card", 200, "A")
	expect_answer(t, rs.port, "GET", "/wild/anything/card/z", 200, "k=z") // The middle `*` stores nothing.
	expect_answer(t, rs.port, "GET", "/wild//card", 404, NOT_FOUND_BODY)
	expect_answer(t, rs.port, "GET", "/wild/a/b/card", 404, NOT_FOUND_BODY)
}

@(test)
test_app_trailing_slash_option :: proc(t: ^testing.T) {
	for ignore in ([2]bool{false, true}) {
		app := app_init(Test_State, Test_State{}, App_Options{trailing_slash = .Ignore if ignore else .Strict})
		defer app_destroy(&app)
		get(&app, "/a", ar_tag_a)
		get(&app, "/b/", ar_tag_b)
		rs, err := start(&app, "127.0.0.1", 0, 1)
		testing.expectf(t, err == .None, "start failed: %v", err)
		if err != .None {
			return
		}
		defer stop(&rs)
		expect_answer(t, rs.port, "GET", "/a", 200, "A")
		expect_answer(t, rs.port, "GET", "/a/", 200 if ignore else 404, "A" if ignore else NOT_FOUND_BODY)
		expect_answer(t, rs.port, "GET", "/b/", 200, "B")
		expect_answer(t, rs.port, "GET", "/b", 200 if ignore else 404, "B" if ignore else NOT_FOUND_BODY)
	}
}

// ar_urls builds some urls of the named routes and joins the answers.
ar_urls :: proc(c: ^Ctx(Test_State)) -> Res {
	b := strings.builder_make(c.arena)
	add :: proc(b: ^strings.Builder, u: string, ok: bool) {
		strings.write_string(b, u if ok else "!")
		strings.write_byte(b, ' ')
	}
	u, ok := url_for(c, "user", "a b/é")
	add(&b, u, ok)
	u, ok = url_for(c, "user") // Too few values.
	add(&b, u, ok)
	u, ok = url_for(c, "user", "1", "2") // Too many values.
	add(&b, u, ok)
	u, ok = url_for(c, "nope", "1")
	add(&b, u, ok)
	u, ok = url_for(c, "user", "")
	add(&b, u, ok) // An empty segment cannot be built.
	u, ok = url_for(c, "post", "7")
	add(&b, u, ok)
	u, ok = url_for(c, "post", "7", "news") // The optional parameter given.
	add(&b, u, ok)
	u, ok = url_for(c, "file", "a/b c.txt") // A trailing `*` keeps its slashes.
	add(&b, u, ok)
	u, ok = url_for(c, "card", "x", "y") // A middle `*` takes a value too.
	add(&b, u, ok)
	u, ok = url_for(c, "home")
	add(&b, u, ok)
	return text(200, strings.to_string(b))
}

@(test)
test_app_named_routes_and_url_for :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/users/:id", ar_tag_a, name = "user")
	get(&app, "/p/:id{[0-9]+}/:type?", ar_tag_a, name = "post")
	get(&app, "/files/*", ar_tag_a, name = "file")
	get(&app, "/c/*/:k", ar_tag_a, name = "card")
	get(&app, "/", ar_tag_a, name = "home")
	get(&app, "/urls", ar_urls)
	testing.expectf(t, app_error(&app) == "", "unexpected problem: %s", app_error(&app))

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	want := "/users/a%20b%2F%C3%A9 ! ! ! ! /p/7 /p/7/news /files/a/b%20c.txt /c/x/y / "
	expect_answer(t, rs.port, "GET", "/urls", 200, want)
}

Ar_User :: struct {
	id:   int,
	name: string,
}

ar_set_mw :: proc(c: ^Ctx(Test_State)) -> Res {
	first := set_value(c, Ar_User{id = 7, name = "ada"})
	second := set_value(c, Ar_User{id = 8, name = "eve"}) // One value for each type.
	_ = set_value(c, 99)
	if !first || second {
		return text(500, "set_value broke")
	}
	return next(c)
}

ar_get_value :: proc(c: ^Ctx(Test_State)) -> Res {
	user, uok := value(c, Ar_User)
	n, nok := value(c, int)
	_, fok := value(c, f64) // Never set.
	return text(200, fmt.aprintf("%v %s %v %d %v", uok, user.name, nok, n, fok, allocator = c.arena))
}

@(test)
test_app_request_values :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, ar_set_mw)
	get(&app, "/v", ar_get_value)
	get(&app, "/plain", ar_tag_a)
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	expect_answer(t, rs.port, "GET", "/v", 200, "true ada true 99 false")
	expect_answer(t, rs.port, "GET", "/v", 200, "true ada true 99 false") // A new request starts with no values.
}

@(test)
test_app_registration_problems :: proc(t: ^testing.T) {
	Case :: struct {
		what: string,
		fill: proc(a: ^App(Test_State)),
	}
	cases := [?]Case{
		{"empty parameter name", proc(a: ^App(Test_State)) {get(a, "/a/:", ar_tag_a)}},
		{"nil handler", proc(a: ^App(Test_State)) {get(a, "/a", nil)}},
		{"not absolute", proc(a: ^App(Test_State)) {get(a, "a", ar_tag_a)}},
		{"bad rule", proc(a: ^App(Test_State)) {get(a, "/a/:id{[}", ar_tag_a)}},
		{"star not last", proc(a: ^App(Test_State)) {get(a, "/a/*x/b", ar_tag_a)}},
		{"optional not last", proc(a: ^App(Test_State)) {get(a, "/a/:x?/b", ar_tag_a)}},
		{"two names the same", proc(a: ^App(Test_State)) {
			get(a, "/a", ar_tag_a, name = "x")
			get(a, "/b", ar_tag_a, name = "x")
		}},
		{"bad method name", proc(a: ^App(Test_State)) {on(a, {"BAD METHOD"}, {"/a"}, ar_tag_a)}},
		{"no method", proc(a: ^App(Test_State)) {on(a, {}, {"/a"}, ar_tag_a)}},
		{"too many methods", proc(a: ^App(Test_State)) {
			for i in 0 ..< MAX_CUSTOM_METHODS + 1 {
				name := fmt.aprintf("M%d", i)
				defer delete(name)
				on(a, {name}, {"/a"}, ar_tag_a)
			}
		}},
		{"bad host", proc(a: ^App(Test_State)) {_ = host(a, "exa mple.com")}},
		{"too many values with the host", proc(a: ^App(Test_State)) {
			view := host(a, ":a.:b.example.com")
			get(&view, "/:1/:2/:3/:4/:5/:6/:7", ar_tag_a)
		}},
		{"bad group prefix", proc(a: ^App(Test_State)) {_ = group(a, "/g/:id{(}")}},
	}
	for c in cases {
		app := app_init(Test_State, Test_State{})
		c.fill(&app)
		msg := app_error(&app)
		testing.expectf(t, len(msg) > 0, "%s: app_error is empty", c.what)
		_, err := start(&app, "127.0.0.1", 0, 1)
		testing.expectf(t, err == .Invalid, "%s: start returned %v, want Invalid", c.what, err)
		app_destroy(&app)
	}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/ok", ar_tag_a)
	testing.expect_value(t, app_error(&app), "")
}
