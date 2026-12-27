package ono

import "core:testing"

// add_route adds a route for any method name: "*" means all. It returns the definition index, or -1.
@(private)
add_route :: proc(r: ^Router, method, pattern: string) -> int {
	bit := u8(ALL_BIT)
	if method != "*" {
		berr: Pattern_Error
		bit, berr = router_method_bit(r, method)
		if berr != .None {
			return -1
		}
	}
	index, err := router_add_bit(r, bit, pattern)
	return index if err == .None else -1
}

// match_allow matches with room for the longest `allow` text; the text of the result is in buf.
@(private)
match_allow :: proc(r: ^Router, method, path: string, buf: []u8) -> Router_Result {
	params: [MAX_PARAMS]Param
	return router_match(r, method, path, &params, buf)
}

@(test)
test_all_answers_every_method :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	any_idx := add_route(&r, "*", "/any")
	param_idx := add_route(&r, "*", "/any/:id")
	router_compile(&r)
	for method in ([]string{"GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD", "PURGE", "BREW", ""}) {
		_ = expect_route(t, &r, method, "/any", .Found, any_idx)
		res := expect_route(t, &r, method, "/any/7", .Found, param_idx)
		testing.expect_value(t, res.param_count, 1)
	}
	_ = expect_route(t, &r, "GET", "/other", .Not_Found)
}

@(test)
test_exact_method_wins_over_all :: proc(t: ^testing.T) {
	for all_first in ([]bool{false, true}) {
		r: Router
		router_init(&r)
		defer router_destroy(&r)
		get_idx, all_idx: int
		if all_first {
			all_idx = add_route(&r, "*", "/x")
			get_idx = add_route(&r, "GET", "/x")
		} else {
			get_idx = add_route(&r, "GET", "/x")
			all_idx = add_route(&r, "*", "/x")
		}
		purge_idx := add_route(&r, "PURGE", "/x")
		router_compile(&r)
		_ = expect_route(t, &r, "GET", "/x", .Found, get_idx)
		_ = expect_route(t, &r, "POST", "/x", .Found, all_idx)
		_ = expect_route(t, &r, "PURGE", "/x", .Found, purge_idx)
		_ = expect_route(t, &r, "BREW", "/x", .Found, all_idx)
	}
}

@(test)
test_head_takes_head_then_get_then_all :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	head_idx := add_route(&r, "HEAD", "/a")
	get_a := add_route(&r, "GET", "/a")
	all_a := add_route(&r, "*", "/a")
	get_b := add_route(&r, "GET", "/b")
	all_b := add_route(&r, "*", "/b")
	post_c := add_route(&r, "POST", "/c")
	all_c := add_route(&r, "*", "/c")
	all_d := add_route(&r, "*", "/d")
	router_compile(&r)
	_ = expect_route(t, &r, "HEAD", "/a", .Found, head_idx)
	_ = expect_route(t, &r, "GET", "/a", .Found, get_a)
	_ = expect_route(t, &r, "POST", "/a", .Found, all_a)
	_ = expect_route(t, &r, "HEAD", "/b", .Found, get_b) // GET before all on the same path.
	_ = expect_route(t, &r, "POST", "/b", .Found, all_b)
	_ = expect_route(t, &r, "HEAD", "/c", .Found, all_c) // No GET on the path: all.
	_ = expect_route(t, &r, "POST", "/c", .Found, post_c)
	_ = expect_route(t, &r, "HEAD", "/d", .Found, all_d)

	// Without any HEAD route the answer is the same: the shortcut for GET must not change it.
	r2: Router
	router_init(&r2)
	defer router_destroy(&r2)
	get_b2 := add_route(&r2, "GET", "/b")
	all_b2 := add_route(&r2, "*", "/b")
	all_c2 := add_route(&r2, "*", "/c")
	post_c2 := add_route(&r2, "POST", "/c")
	router_compile(&r2)
	_ = expect_route(t, &r2, "HEAD", "/b", .Found, get_b2)
	_ = expect_route(t, &r2, "POST", "/b", .Found, all_b2)
	_ = expect_route(t, &r2, "HEAD", "/c", .Found, all_c2)
	_ = expect_route(t, &r2, "POST", "/c", .Found, post_c2)
}

@(test)
test_head_all_across_paths :: proc(t: ^testing.T) {
	// `/u/me` has GET only, `/u/:id` has all. HEAD on /u/me is the GET route: all of the other
	// path is not taken in front of it.
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	me := add_route(&r, "GET", "/u/me")
	id := add_route(&r, "*", "/u/:id")
	_ = add_route(&r, "HEAD", "/other")
	router_compile(&r)
	_ = expect_route(t, &r, "HEAD", "/u/me", .Found, me)
	_ = expect_route(t, &r, "POST", "/u/me", .Found, id) // The static path has no POST: the search goes on.
	res := expect_route(t, &r, "PURGE", "/u/9", .Found, id)
	testing.expect_value(t, res.param_count, 1)
}

@(test)
test_custom_methods_and_allow :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	purge := add_route(&r, "PURGE", "/cache")
	link := add_route(&r, "LINK", "/cache")
	get_idx := add_route(&r, "GET", "/cache")
	post_idx := add_route(&r, "POST", "/cache")
	router_compile(&r)
	_ = expect_route(t, &r, "PURGE", "/cache", .Found, purge)
	_ = expect_route(t, &r, "LINK", "/cache", .Found, link)
	_ = expect_route(t, &r, "GET", "/cache", .Found, get_idx)
	_ = expect_route(t, &r, "POST", "/cache", .Found, post_idx)
	// Names are case sensitive, as on the wire.
	_ = expect_route(t, &r, "purge", "/cache", .Method_Not_Allowed)

	buf: [ALLOW_BUF_BYTES]u8
	res := match_allow(&r, "DELETE", "/cache", buf[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, res.allow, "GET, HEAD, POST, PURGE, LINK")
	res = match_allow(&r, "BREW", "/cache", buf[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, res.allow, "GET, HEAD, POST, PURGE, LINK")
	_ = expect_route(t, &r, "PURGE", "/nothing", .Not_Found)
}

@(test)
test_custom_method_limits_and_names :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	name: [8]u8
	for i in 0 ..< MAX_CUSTOM_METHODS {
		name = {'M', 'X', u8('a' + i / 10), u8('0' + i % 10), 0, 0, 0, 0}
		_, err := router_method_bit(&r, string(name[:4]))
		testing.expect_value(t, err, Pattern_Error.None)
	}
	_, err := router_method_bit(&r, "ONE_TOO_MANY")
	testing.expect_value(t, err, Pattern_Error.Too_Many_Methods)
	// A name that is already there is still fine, and so are the standard ones.
	bit, err2 := router_method_bit(&r, "MXa0")
	testing.expect(t, err2 == .None && int(bit) == FIRST_CUSTOM_BIT, "known custom name")
	bit, err2 = router_method_bit(&r, "POST")
	testing.expect(t, err2 == .None && bit == u8(Router_Method.Post), "standard name")

	fresh: Router
	router_init(&fresh)
	defer router_destroy(&fresh)
	for bad in ([]string{"", "A B", "GE\tT", "caf\xc3\xa9", "A/B", "ABCDEFGHIJKLMNOPQRSTUVWXY"}) {
		_, berr := router_method_bit(&fresh, bad)
		testing.expectf(t, berr == .Bad_Method, "%q must be refused", bad)
	}
	for good in ([]string{"PURGE", "M-SEARCH", "X.Y", "a_b", "!#$%&'*+-.^_`|~", "ABCDEFGHIJKLMNOPQRSTUVWX"}) {
		_, gerr := router_method_bit(&fresh, good)
		testing.expectf(t, gerr == .None, "%q must be accepted", good)
	}
}

@(test)
test_all_never_gives_405_and_405_lists_the_rest :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	_ = add_route(&r, "POST", "/p")
	_ = add_route(&r, "*", "/p/:id")
	_ = add_route(&r, "PUT", "/q/:id")
	_ = add_route(&r, "*", "/q/:id/more")
	router_compile(&r)
	buf: [ALLOW_BUF_BYTES]u8
	res := match_allow(&r, "GET", "/p", buf[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, res.allow, "POST")
	_ = expect_route(t, &r, "GET", "/p/1", .Found)
	res = match_allow(&r, "GET", "/q/1", buf[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, res.allow, "PUT")
}

@(test)
test_allow_buffer_holds_every_name :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	total := 0
	for m in Router_Method {
		_ = add_route(&r, router_method_name(m), "/all")
	}
	name: [MAX_METHOD_NAME]u8
	for i in 0 ..< MAX_CUSTOM_METHODS {
		for &c in name {
			c = 'A'
		}
		name[0] = u8('A' + i)
		name[1] = u8('A' + i / 2)
		_ = add_route(&r, string(name[:]), "/all")
	}
	router_compile(&r)
	for m in Router_Method {
		total += len(router_method_name(m))
	}
	total += MAX_CUSTOM_METHODS * MAX_METHOD_NAME + (len(Router_Method) + MAX_CUSTOM_METHODS - 1) * 2
	testing.expect(t, total <= ALLOW_BUF_BYTES, "ALLOW_BUF_BYTES too small")
	buf: [ALLOW_BUF_BYTES]u8
	res := match_allow(&r, "TRACE", "/all", buf[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, len(res.allow), total)
}
