package router

import "core:mem"
import "core:testing"

@(private)
match_status_name :: proc(s: Router_Status) -> string {
	switch s {
	case .Found:
		return "found"
	case .Not_Found:
		return "not_found"
	case .Method_Not_Allowed:
		return "method_not_allowed"
	}
	return "?"
}

@(private)
expect_route :: proc (
	t: ^testing.T,
	r: ^Router,
	method, path: string,
	status: Router_Status,
	route_index := -1,
) -> Router_Result {
	params: [MAX_PARAMS]Param
	allow: [128]u8
	res := router_match(r, method, path, &params, allow[:])
	testing.expectf(
		t,
		res.status == status,
		"%s %s: got %s want %s",
		method,
		path,
		match_status_name(res.status),
		match_status_name(status),
	)
	if status == .Found && route_index >= 0 {
		testing.expectf(
			t,
			res.route_index == route_index,
			"%s %s: route %d want %d",
			method,
			path,
			res.route_index,
			route_index,
		)
	}
	return res
}

@(test)
test_router_priority_params_wildcard :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)

	static_idx, ok_static := router_add(&r, .Get, "/users/me")
	param_idx, ok_param := router_add(&r, .Get, "/users/:id")
	posts_idx, ok_posts := router_add(&r, .Get, "/users/:uid/posts/:pid")
	wild_idx, ok_wild := router_add(&r, .Get, "/files/*")
	root_idx, ok_root := router_add(&r, .Get, "/")
	testing.expect(t, ok_static && ok_param && ok_posts && ok_wild && ok_root, "route add failed")
	router_compile(&r)

	params: [MAX_PARAMS]Param
	allow: [128]u8
	res := router_match(&r, "GET", "/users/me", &params, allow[:])
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.route_index, static_idx)
	testing.expect_value(t, res.param_count, 0)

	res = router_match(&r, "GET", "/users/42", &params, allow[:])
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.route_index, param_idx)
	testing.expect_value(t, res.param_count, 1)
	testing.expect_value(t, params[0].key, "id")
	testing.expect_value(t, params[0].value, "42")

	res = router_match(&r, "GET", "/users/7/posts/99", &params, allow[:])
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.route_index, posts_idx)
	testing.expect_value(t, res.param_count, 2)
	testing.expect_value(t, params[0].key, "uid")
	testing.expect_value(t, params[0].value, "7")
	testing.expect_value(t, params[1].key, "pid")
	testing.expect_value(t, params[1].value, "99")

	res = router_match(&r, "GET", "/files/a/b.txt", &params, allow[:])
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.route_index, wild_idx)
	testing.expect_value(t, res.param_count, 1)
	testing.expect_value(t, params[0].key, "*")
	testing.expect_value(t, params[0].value, "a/b.txt")

	res = router_match(&r, "GET", "/files", &params, allow[:])
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.route_index, wild_idx)
	testing.expect_value(t, params[0].value, "")

	res = router_match(&r, "GET", "/", &params, allow[:])
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.route_index, root_idx)

	// Overlapping prefixes: static beats param beats wildcard at each node.
	_ = expect_route(t, &r, "GET", "/users/me", .Found, static_idx)
	_ = expect_route(t, &r, "GET", "/users/other", .Found, param_idx)
}

@(test)
test_router_overlapping_prefixes :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	i_root, a1 := router_add(&r, .Get, "/a")
	i_bc, a2 := router_add(&r, .Get, "/a/bc")
	i_b, a3 := router_add(&r, .Get, "/a/b")
	i_p, a4 := router_add(&r, .Get, "/a/:p")
	i_w, a5 := router_add(&r, .Get, "/a/*")
	testing.expect(t, a1 && a2 && a3 && a4 && a5, "add failed")
	router_compile(&r)

	_ = expect_route(t, &r, "GET", "/a", .Found, i_root)
	_ = expect_route(t, &r, "GET", "/a/bc", .Found, i_bc)
	_ = expect_route(t, &r, "GET", "/a/b", .Found, i_b)
	_ = expect_route(t, &r, "GET", "/a/zz", .Found, i_p)
	_ = expect_route(t, &r, "GET", "/a/b/x", .Found, i_w)
}

@(test)
test_router_404_405_allow_and_head :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	get_idx, _ := router_add(&r, .Get, "/only")
	_, _ = router_add(&r, .Post, "/only")
	_, _ = router_add(&r, .Delete, "/del")
	router_compile(&r)

	res := expect_route(t, &r, "HEAD", "/only", .Found, get_idx)
	testing.expect_value(t, res.status, Router_Status.Found)

	res = expect_route(t, &r, "DELETE", "/only", .Method_Not_Allowed)
	testing.expect(t, res.route_index == -1, "405 must not carry route index")
	params: [MAX_PARAMS]Param
	allow: [128]u8
	res = router_match(&r, "DELETE", "/only", &params, allow[:])
	testing.expect(t, res.status == .Method_Not_Allowed)
	testing.expect(t, res.allow == "GET, HEAD, POST", res.allow)

	res = expect_route(t, &r, "PATCH", "/missing", .Not_Found)
	allow2: [128]u8
	res = router_match(&r, "PATCH", "/missing", &params, allow2[:])
	testing.expect_value(t, len(res.allow), 0)

	// Unknown method gets 405 when the path exists.
	res = router_match(&r, "TRACE", "/only", &params, allow2[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect(t, len(res.allow) > 0)

	res = router_match(&r, "GET", "/del", &params, allow2[:])
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect(t, res.allow == "DELETE", res.allow)
}

@(test)
test_router_trailing_slash_and_max_params :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	plain, ok1 := router_add(&r, .Get, "/trail")
	slash, ok2 := router_add(&r, .Get, "/slash/")
	max8, ok3 := router_add(&r, .Get, "/:a/:b/:c/:d/:e/:f/:g/:h")
	bad9, ok4 := router_add(&r, .Get, "/:a/:b/:c/:d/:e/:f/:g/:h/:i")
	bad_pattern, ok5 := router_add(&r, .Get, "no-slash")
	bad_colon, ok6 := router_add(&r, .Get, "/x/:")
	bad_wild, ok7 := router_add(&r, .Post, "/x/*name/y") // A bare `*` in the middle is valid since W1b; a named one is not.
	testing.expect(t, ok1 && ok2 && ok3, "valid routes rejected")
	testing.expect(t, !ok4 && bad9 == -1, "9 params must be rejected")
	testing.expect(t, !ok5 && !ok6 && !ok7 && bad_pattern == -1 && bad_colon == -1 && bad_wild == -1, "invalid patterns accepted")
	router_compile(&r)

	_ = expect_route(t, &r, "GET", "/trail", .Found, plain)
	_ = expect_route(t, &r, "GET", "/trail/", .Not_Found)
	_ = expect_route(t, &r, "GET", "/slash/", .Found, slash)
	_ = expect_route(t, &r, "GET", "/slash", .Not_Found)

	params: [MAX_PARAMS]Param
	allow: [64]u8
	res := router_match(&r, "GET", "/1/2/3/4/5/6/7/8", &params, allow[:])
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.route_index, max8)
	testing.expect_value(t, res.param_count, 8)
	keys := [8]string{"a", "b", "c", "d", "e", "f", "g", "h"}
	vals := [8]string{"1", "2", "3", "4", "5", "6", "7", "8"}
	for i in 0 ..< 8 {
		testing.expect_value(t, params[i].key, keys[i])
		testing.expect_value(t, params[i].value, vals[i])
	}
}

@(test)
test_router_match_zero_alloc :: proc(t: ^testing.T) {
	r: Router
	router_init(&r)
	defer router_destroy(&r)
	_, _ = router_add(&r, .Get, "/users/:id")
	_, _ = router_add(&r, .Get, "/files/*")
	_, _ = router_add(&r, .Post, "/users/:id")
	router_compile(&r)

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&tracking)

	params: [MAX_PARAMS]Param
	allow: [128]u8
	ok := true
	for _ in 0 ..< 64 {
		r1 := router_match(&r, "GET", "/users/123", &params, allow[:])
		r2 := router_match(&r, "GET", "/files/a/b/c", &params, allow[:])
		r3 := router_match(&r, "DELETE", "/users/123", &params, allow[:])
		r4 := router_match(&r, "GET", "/nope", &params, allow[:])
		if r1.status != .Found || r2.status != .Found ||
		   r3.status != .Method_Not_Allowed || r4.status != .Not_Found {
			ok = false
		}
	}

	context.allocator = old
	testing.expect(t, ok, "match results wrong")
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}
