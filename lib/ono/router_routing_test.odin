package ono

import "core:testing"

// expect_params matches and checks the names and values of the parameters of a found route.
@(private)
expect_params :: proc(t: ^testing.T, r: ^Router, method, path: string, route: int, want: []Param) {
	params: [MAX_PARAMS]Param
	allow: [ALLOW_BUF_BYTES]u8
	res := router_match(r, method, path, &params, allow[:])
	testing.expectf(t, res.status == .Found, "%s %s: status %v", method, path, res.status)
	if res.status != .Found {
		return
	}
	testing.expectf(t, res.route_index == route, "%s %s: route %d want %d", method, path, res.route_index, route)
	testing.expectf(t, res.param_count == len(want), "%s %s: %d params want %d", method, path, res.param_count, len(want))
	for i in 0 ..< min(res.param_count, len(want)) {
		testing.expectf(t, params[i] == want[i], "%s %s: param %d is %v want %v", method, path, i, params[i], want[i])
	}
}

@(private)
new_router :: proc(ignore_slash := false) -> Router {
	r: Router
	router_init(&r)
	r.ignore_slash = ignore_slash
	return r
}

@(test)
test_optional_param_matches_with_and_without :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	posts := add_route(&r, "GET", "/posts/:type?")
	user := add_route(&r, "GET", "/u/:id/posts/:kind?")
	two := add_route(&r, "GET", "/a/:x?/:y?")
	root := add_route(&r, "GET", "/:name?")
	router_compile(&r)
	expect_params(t, &r, "GET", "/posts", posts, {})
	expect_params(t, &r, "GET", "/posts/draft", posts, {{"type", "draft"}})
	_ = expect_route(t, &r, "GET", "/posts/", .Not_Found) // An empty segment is never a value.
	_ = expect_route(t, &r, "GET", "/posts/a/b", .Not_Found)
	expect_params(t, &r, "GET", "/u/7/posts", user, {{"id", "7"}})
	expect_params(t, &r, "GET", "/u/7/posts/new", user, {{"id", "7"}, {"kind", "new"}})
	expect_params(t, &r, "GET", "/a", two, {})
	expect_params(t, &r, "GET", "/a/1", two, {{"x", "1"}})
	expect_params(t, &r, "GET", "/a/1/2", two, {{"x", "1"}, {"y", "2"}})
	_ = expect_route(t, &r, "GET", "/a/1/2/3", .Not_Found)
	expect_params(t, &r, "GET", "/", root, {})
	expect_params(t, &r, "GET", "/zed", root, {{"name", "zed"}})
	// Other methods on the shorter path are a 405 with the right allow.
	_ = expect_route(t, &r, "POST", "/posts", .Method_Not_Allowed)
	_ = expect_route(t, &r, "POST", "/a/1", .Method_Not_Allowed)
}

@(test)
test_optional_loses_to_real_routes :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	opt := add_route(&r, "GET", "/posts/:type?")
	plain := add_route(&r, "GET", "/posts") // Registered later, still wins on its own path.
	other := add_route(&r, "GET", "/posts/:kind?") // Equal to the first: the first wins.
	static := add_route(&r, "GET", "/posts/new")
	router_compile(&r)
	_ = expect_route(t, &r, "GET", "/posts", .Found, plain)
	expect_params(t, &r, "GET", "/posts/draft", opt, {{"type", "draft"}})
	expect_params(t, &r, "GET", "/posts/new", static, {})
	testing.expect(t, other > opt, "order")

	// A `*` that matches nothing and an optional parameter that is left out: the route that
	// was registered first wins.
	r2 := new_router()
	defer router_destroy(&r2)
	wild := add_route(&r2, "GET", "/files/*")
	opt2 := add_route(&r2, "GET", "/files/:name?")
	router_compile(&r2)
	_ = expect_route(t, &r2, "GET", "/files", .Found, wild)
	expect_params(t, &r2, "GET", "/files/x", opt2, {{"name", "x"}}) // The `:param` comes before `*`.
}

@(test)
test_optional_with_rule_and_methods :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	get_idx := add_route(&r, "GET", "/n/:id{[0-9]+}?")
	any_idx := add_route(&r, "*", "/n/:id{[0-9]+}?")
	router_compile(&r)
	expect_params(t, &r, "GET", "/n", get_idx, {})
	expect_params(t, &r, "GET", "/n/12", get_idx, {{"id", "12"}})
	_ = expect_route(t, &r, "GET", "/n/x", .Not_Found)
	expect_params(t, &r, "POST", "/n", any_idx, {})
	expect_params(t, &r, "PURGE", "/n/3", any_idx, {{"id", "3"}})
}

@(test)
test_optional_must_be_last :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	for bad in ([]string{"/a/:x?/b", "/a/:x?/*", "/a/:x?/", "/a/:x?/:y", "/:x?/*rest", "/a/:?", "/a/:{[0-9]+}?"}) {
		_, err := router_add_bit(&r, 0, bad)
		testing.expectf(t, err != .None, "%q must be refused", bad)
	}
	_, err := router_add_bit(&r, 0, "/a/:x?/b")
	testing.expect_value(t, err, Pattern_Error.Optional_Not_Last)
	_, err = router_add_bit(&r, 0, "/a/:?")
	testing.expect_value(t, err, Pattern_Error.Empty_Name)
	for good in ([]string{"/a/:x?", "/a/:x?/:y?", "/:x?", "/a/:x{[0-9]+}?", "/q/:x?y"}) {
		_, gerr := router_add_bit(&r, 0, good)
		testing.expectf(t, gerr == .None, "%q must be accepted", good)
	}
}

@(test)
test_rule_edges_order_and_fallthrough :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	new_idx := add_route(&r, "GET", "/p/new")
	letters := add_route(&r, "GET", "/p/:slug{[a-z]+}")
	digits := add_route(&r, "GET", "/p/:id{[0-9]+}")
	plain := add_route(&r, "GET", "/p/:other")
	star := add_route(&r, "GET", "/p/*/extra")
	wild := add_route(&r, "GET", "/p/*rest")
	router_compile(&r)
	expect_params(t, &r, "GET", "/p/new", new_idx, {})
	expect_params(t, &r, "GET", "/p/news", letters, {{"slug", "news"}})
	expect_params(t, &r, "GET", "/p/42", digits, {{"id", "42"}})
	expect_params(t, &r, "GET", "/p/A1", plain, {{"other", "A1"}})
	expect_params(t, &r, "GET", "/p/a1", plain, {{"other", "a1"}}) // Neither rule matches the whole segment.
	expect_params(t, &r, "GET", "/p/Q/extra", star, {})
	expect_params(t, &r, "GET", "/p/42/more/x", wild, {{"rest", "42/more/x"}})
}

@(test)
test_rules_try_in_order_of_registration :: proc(t: ^testing.T) {
	// Both rules match "abc": the one registered first wins, whatever its text.
	for first_letters in ([]bool{true, false}) {
		r := new_router()
		defer router_destroy(&r)
		a, b: int
		if first_letters {
			a = add_route(&r, "GET", "/w/:x{[a-z]+}")
			b = add_route(&r, "GET", "/w/:y{\\w+}")
		} else {
			b = add_route(&r, "GET", "/w/:y{\\w+}")
			a = add_route(&r, "GET", "/w/:x{[a-z]+}")
		}
		router_compile(&r)
		if first_letters {
			expect_params(t, &r, "GET", "/w/abc", a, {{"x", "abc"}})
		} else {
			expect_params(t, &r, "GET", "/w/abc", b, {{"y", "abc"}})
		}
		expect_params(t, &r, "GET", "/w/ab9", b, {{"y", "ab9"}})
	}
}

@(test)
test_rule_that_fails_later_goes_back :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	_ = add_route(&r, "GET", "/p/:id{[0-9]+}/x")
	by_name := add_route(&r, "GET", "/p/:name/y")
	deep := add_route(&r, "GET", "/p/:id{[0-9]+}/:sub{[a-z]+}/end")
	any_sub := add_route(&r, "GET", "/p/:id/:sub/other")
	router_compile(&r)
	// The rule matches "12" but its child has no "/y": the search goes on at the plain `:name`.
	expect_params(t, &r, "GET", "/p/12/y", by_name, {{"name", "12"}})
	expect_params(t, &r, "GET", "/p/12/ab/end", deep, {{"id", "12"}, {"sub", "ab"}})
	expect_params(t, &r, "GET", "/p/12/ab/other", any_sub, {{"id", "12"}, {"sub", "ab"}})
	_ = expect_route(t, &r, "GET", "/p/ab/x", .Not_Found)
	_ = expect_route(t, &r, "GET", "/p/12/ab/zzz", .Not_Found)
}

@(test)
test_rule_edge_methods_and_405 :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	get_idx := add_route(&r, "GET", "/e/:id{[0-9]+}")
	post_idx := add_route(&r, "POST", "/e/:id{[0-9]+}")
	put_other := add_route(&r, "PUT", "/e/:name")
	router_compile(&r)
	expect_params(t, &r, "GET", "/e/5", get_idx, {{"id", "5"}})
	expect_params(t, &r, "POST", "/e/5", post_idx, {{"id", "5"}})
	// PUT is not on the rule edge: the plain edge has it.
	expect_params(t, &r, "PUT", "/e/5", put_other, {{"name", "5"}})
	buf: [ALLOW_BUF_BYTES]u8
	res := match_allow(&r, "DELETE", "/e/5", buf[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, res.allow, "GET, HEAD, POST, PUT")
	res = match_allow(&r, "GET", "/e/x", buf[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, res.allow, "PUT")
}

@(test)
test_rule_is_tested_on_the_whole_segment :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	one := add_route(&r, "GET", "/d/:c{[0-9]}")
	file := add_route(&r, "GET", "/f/:name{[a-z]+\\.(png|jpg)}/raw")
	router_compile(&r)
	expect_params(t, &r, "GET", "/d/7", one, {{"c", "7"}})
	_ = expect_route(t, &r, "GET", "/d/77", .Not_Found)
	_ = expect_route(t, &r, "GET", "/d/7/", .Not_Found)
	expect_params(t, &r, "GET", "/f/cat.png/raw", file, {{"name", "cat.png"}})
	_ = expect_route(t, &r, "GET", "/f/cat.gif/raw", .Not_Found)
	_ = expect_route(t, &r, "GET", "/f/cat.png.x/raw", .Not_Found)
	_ = expect_route(t, &r, "GET", "/f//raw", .Not_Found)
}

@(test)
test_pattern_errors_for_rules :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	Case :: struct {
		pattern: string,
		err:     Pattern_Error,
	}
	cases := [?]Case{
		{"/a/:id{[0-9]+", .Rule_Open},
		{"/a/:id{[0-9]+/x}", .Rule_Open}, // A slash splits the segment, so the brace is never closed.
		{"/a/:id{[0-9]+}x", .Rule_Tail},
		{"/a/:id{}", .Bad_Rule},
		{"/a/:id{[0-9}", .Rule_Open},
		{"/a/:id{(}", .Bad_Rule},
		{"/a/:{[0-9]+}", .Empty_Name},
		{"/a/:id{a{256}}", .Bad_Rule},
		{"/a/:id{((a{16}){16}){16}}", .Rule_Too_Complex},
		{"no-slash", .Not_Absolute},
		{"", .Not_Absolute},
		{"/x/:", .Empty_Name},
		{"/x/*name/y", .Star_Not_Last},
		{"/x/*/y/*", .None},
		{"/a/:a/:b/:c/:d/:e/:f/:g/:h/:i", .Too_Many_Params},
		{"/a/:a/:b/:c/:d/:e/:f/:g/*/*", .Too_Many_Params},
		{"/a/:a/:b/:c/:d/:e/:f/:g/*", .None},
	}
	for c in cases {
		_, err := router_add_bit(&r, 0, c.pattern)
		testing.expectf(t, err == c.err, "%q: got %v want %v", c.pattern, err, c.err)
	}
	// Braces and slashes may be inside a class and need no escape there.
	_, err := router_add_bit(&r, 0, "/b/:id{[{}]+}")
	testing.expect_value(t, err, Pattern_Error.None)
	_, err = router_add_bit(&r, 0, "/b/:id{a{2,3}}")
	testing.expect_value(t, err, Pattern_Error.None)
	// The same rule text is one rule.
	before := len(r.rules)
	_, _ = router_add_bit(&r, 0, "/c/:id{[0-9]+}")
	_, _ = router_add_bit(&r, 0, "/d/:other{[0-9]+}")
	testing.expect_value(t, len(r.rules), before + 1)
}

@(test)
test_middle_star_takes_one_segment_and_stores_nothing :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	card := add_route(&r, "GET", "/wild/*/card")
	tail := add_route(&r, "GET", "/wild/*/card/:id")
	two := add_route(&r, "GET", "/two/*/*/x")
	router_compile(&r)
	expect_params(t, &r, "GET", "/wild/anything/card", card, {})
	expect_params(t, &r, "GET", "/wild/a%20b/card", card, {})
	expect_params(t, &r, "GET", "/wild/x/card/9", tail, {{"id", "9"}})
	expect_params(t, &r, "GET", "/two/a/b/x", two, {})
	_ = expect_route(t, &r, "GET", "/wild//card", .Not_Found) // One non-empty segment.
	_ = expect_route(t, &r, "GET", "/wild/card", .Not_Found)
	_ = expect_route(t, &r, "GET", "/wild/a/b/card", .Not_Found)
	_ = expect_route(t, &r, "GET", "/two/a/x", .Not_Found)
	_ = expect_route(t, &r, "POST", "/wild/a/card", .Method_Not_Allowed)
}

@(test)
test_order_static_rule_param_star_wild :: proc(t: ^testing.T) {
	// Registered in the worst order for the search: the last choice first.
	r := new_router()
	defer router_destroy(&r)
	wild := add_route(&r, "GET", "/o/*")
	star := add_route(&r, "GET", "/o/*/x")
	param := add_route(&r, "GET", "/o/:p/x")
	rule := add_route(&r, "GET", "/o/:r{[0-9]+}/x")
	static := add_route(&r, "GET", "/o/7/x")
	router_compile(&r)
	_ = expect_route(t, &r, "GET", "/o/7/x", .Found, static)
	expect_params(t, &r, "GET", "/o/8/x", rule, {{"r", "8"}})
	expect_params(t, &r, "GET", "/o/z/x", param, {{"p", "z"}})
	// With no `:param` below, the middle `*` is next.
	r2 := new_router()
	defer router_destroy(&r2)
	wild2 := add_route(&r2, "GET", "/o/*")
	star2 := add_route(&r2, "GET", "/o/*/x")
	router_compile(&r2)
	_ = expect_route(t, &r2, "GET", "/o/z/x", .Found, star2)
	expect_params(t, &r2, "GET", "/o/z/y", wild2, {{"*", "z/y"}})
	expect_params(t, &r, "GET", "/o/q/y/z", wild, {{"*", "q/y/z"}})
	_ = star // Behind the `:param` of the same segment, it is never reached.
}

@(test)
test_middle_star_backs_off_and_comes_after_param :: proc(t: ^testing.T) {
	r := new_router()
	defer router_destroy(&r)
	by_param := add_route(&r, "GET", "/a/:x/c")
	by_star := add_route(&r, "GET", "/a/*/d")
	router_compile(&r)
	expect_params(t, &r, "GET", "/a/z/c", by_param, {{"x", "z"}})
	// The `:param` child has no "/d": the search goes back and takes the `*`.
	expect_params(t, &r, "GET", "/a/z/d", by_star, {})
	_ = expect_route(t, &r, "GET", "/a/z/e", .Not_Found)
}

@(test)
test_trailing_slash_ignore :: proc(t: ^testing.T) {
	r := new_router(true)
	defer router_destroy(&r)
	users := add_route(&r, "GET", "/users")
	slash := add_route(&r, "GET", "/files/")
	item := add_route(&r, "GET", "/items/:id")
	deep := add_route(&r, "GET", "/d/:a/e/")
	opt := add_route(&r, "GET", "/o/:x?")
	rule := add_route(&r, "GET", "/r/:id{[0-9]+}")
	wild := add_route(&r, "GET", "/w/*")
	root := add_route(&r, "GET", "/")
	explicit := add_route(&r, "GET", "/both")
	explicit_slash := add_route(&r, "GET", "/both/")
	router_compile(&r)
	_ = expect_route(t, &r, "GET", "/users", .Found, users)
	_ = expect_route(t, &r, "GET", "/users/", .Found, users)
	_ = expect_route(t, &r, "GET", "/files", .Found, slash)
	_ = expect_route(t, &r, "GET", "/files/", .Found, slash)
	expect_params(t, &r, "GET", "/items/5", item, {{"id", "5"}})
	expect_params(t, &r, "GET", "/items/5/", item, {{"id", "5"}})
	expect_params(t, &r, "GET", "/d/1/e", deep, {{"a", "1"}})
	expect_params(t, &r, "GET", "/d/1/e/", deep, {{"a", "1"}})
	_ = expect_route(t, &r, "GET", "/o", .Found, opt)
	_ = expect_route(t, &r, "GET", "/o/", .Found, opt)
	expect_params(t, &r, "GET", "/o/q/", opt, {{"x", "q"}})
	expect_params(t, &r, "GET", "/r/12/", rule, {{"id", "12"}})
	_ = expect_route(t, &r, "GET", "/r/x/", .Not_Found)
	_ = expect_route(t, &r, "GET", "/w", .Found, wild)
	_ = expect_route(t, &r, "GET", "/", .Found, root)
	_ = expect_route(t, &r, "GET", "//", .Not_Found)
	// Both written: each exact path keeps its own route.
	_ = expect_route(t, &r, "GET", "/both", .Found, explicit)
	_ = expect_route(t, &r, "GET", "/both/", .Found, explicit_slash)
	// Only one slash is ignored.
	_ = expect_route(t, &r, "GET", "/users//", .Not_Found)
	// The methods of the alias are the ones of the route.
	_ = expect_route(t, &r, "POST", "/users/", .Method_Not_Allowed)

	// Strict is the default: nothing above is true there.
	s := new_router()
	defer router_destroy(&s)
	su := add_route(&s, "GET", "/users")
	sf := add_route(&s, "GET", "/files/")
	router_compile(&s)
	_ = expect_route(t, &s, "GET", "/users", .Found, su)
	_ = expect_route(t, &s, "GET", "/users/", .Not_Found)
	_ = expect_route(t, &s, "GET", "/files/", .Found, sf)
	_ = expect_route(t, &s, "GET", "/files", .Not_Found)
}
