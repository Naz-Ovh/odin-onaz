package ono

import "core:strings"
import "core:testing"

// Routes_Test_State is the app state of the routes tests.
Routes_Test_State :: struct {}

// Inner_Routes_State is the state of the mounted app in the routes tests.
Inner_Routes_State :: struct {
	tag: string,
}

// rt_hello answers a fixed text.
@(private)
rt_hello :: proc(c: ^Ctx(Routes_Test_State)) -> Res {
	_ = c
	return text(200, "ok")
}

// rt_mw passes a request on.
@(private)
rt_mw :: proc(c: ^Ctx(Routes_Test_State)) -> Res {
	return next(c)
}

// rt_inner_mw passes an inner request on.
@(private)
rt_inner_mw :: proc(c: ^Ctx(Inner_Routes_State)) -> Res {
	return next(c)
}

// rt_inner answers with the inner app tag.
@(private)
rt_inner :: proc(c: ^Ctx(Inner_Routes_State)) -> Res {
	return text(200, c.app.tag)
}

// rt_find finds one route by method, pattern and host.
@(private)
rt_find :: proc(list: []Route_Info, method, pattern, host: string) -> (Route_Info, bool) {
	for r in list {
		if r.method == method && r.pattern == pattern && r.host == host {
			return r, true
		}
	}
	return {}, false
}

@(test)
test_routes_list_and_print :: proc(t: ^testing.T) {
	outer := app_init(Routes_Test_State, Routes_Test_State{})
	defer app_destroy(&outer)
	use(&outer, rt_mw)
	get(&outer, "/hello", rt_hello, name = "hello")
	g := group(&outer, "/api", rt_mw)
	get(&g, "/users/:id", rt_hello, name = "user")
	all(&outer, "/any", rt_hello, name = "any")
	on(&outer, {"PURGE"}, {"/cache"}, rt_hello)
	hv := host(&outer, "api.example.com")
	get(&hv, "/ping", rt_hello, name = "ping")

	inner := app_init(Inner_Routes_State, Inner_Routes_State{tag = "inner"})
	defer app_destroy(&inner)
	use(&inner, rt_inner_mw)
	get(&inner, "/posts/:id", rt_inner, name = "post")
	testing.expect(t, mount(&outer, "/blog", &inner, rt_mw))

	list := routes(&outer)
	defer delete(list)
	testing.expect_value(t, len(list), 6)

	hello, hok := rt_find(list, "GET", "/hello", "")
	testing.expect(t, hok)
	testing.expect_value(t, hello.name, "hello")
	testing.expect_value(t, hello.middleware, 1)

	user, uok := rt_find(list, "GET", "/api/users/:id", "")
	testing.expect(t, uok)
	testing.expect_value(t, user.name, "user")
	testing.expect_value(t, user.middleware, 2)

	any, aok := rt_find(list, "ALL", "/any", "")
	testing.expect(t, aok)
	testing.expect_value(t, any.name, "any")
	testing.expect_value(t, any.middleware, 1)

	cache, cok := rt_find(list, "PURGE", "/cache", "")
	testing.expect(t, cok)
	testing.expect_value(t, cache.middleware, 1)

	post, pok := rt_find(list, "GET", "/blog/posts/:id", "")
	testing.expect(t, pok)
	testing.expect_value(t, post.name, "post")
	testing.expect_value(t, post.middleware, 3)

	ping, gok := rt_find(list, "GET", "/ping", "api.example.com")
	testing.expect(t, gok)
	testing.expect_value(t, ping.name, "ping")
	testing.expect_value(t, ping.middleware, 1)

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	werr := routes_print(&outer, strings.to_writer(&b))
	testing.expect(t, werr == nil)
	out := strings.to_string(b)
	testing.expect(t, strings.contains(out, "METHOD"))
	testing.expect(t, strings.contains(out, "api.example.com"))
	patterns := [?]string{"/any", "/api/users/:id", "/blog/posts/:id", "/cache", "/hello", "/ping"}
	last := -1
	for pattern in patterns {
		at := strings.index(out, pattern)
		testing.expectf(t, at > last, "pattern %s is out of order in:\n%s", pattern, out)
		last = at
	}
}

@(test)
test_routes_same_pattern_two_names :: proc(t: ^testing.T) {
	app := app_init(Routes_Test_State, Routes_Test_State{})
	defer app_destroy(&app)
	get(&app, "/users", rt_hello, name = "list_users")
	post(&app, "/users", rt_hello, name = "create_user")
	list := routes(&app)
	defer delete(list)
	testing.expect_value(t, len(list), 2)
	got, gok := rt_find(list, "GET", "/users", "")
	testing.expect(t, gok)
	testing.expect_value(t, got.name, "list_users")
	post_route, pok := rt_find(list, "POST", "/users", "")
	testing.expect(t, pok)
	testing.expect_value(t, post_route.name, "create_user")
}

@(test)
test_routes_without_routes :: proc(t: ^testing.T) {
	app := app_init(Routes_Test_State, Routes_Test_State{})
	defer app_destroy(&app)
	list := routes(&app)
	testing.expect_value(t, len(list), 0)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	werr := routes_print(&app, strings.to_writer(&b))
	testing.expect(t, werr == nil)
	testing.expect(t, strings.contains(strings.to_string(b), "PATTERN"))
}
