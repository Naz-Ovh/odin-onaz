package router

import "core:fmt"
import "core:mem"
import "core:testing"

@(private)
Test_Route :: struct {
	method:  Router_Method,
	pattern: string,
}

@(private)
build_test_router :: proc(t: ^testing.T, r: ^Router, routes: []Test_Route) {
	router_init(r)
	for rt in routes {
		_, ok := router_add(r, rt.method, rt.pattern)
		testing.expectf(t, ok, "add %s failed", rt.pattern)
	}
	router_compile(r)
	testing.expect(t, r.compiled, "compile failed")
}

// expect_match checks one request; allow is the expected Allow text of a 405 and is ignored for others.
@(private)
expect_match :: proc(t: ^testing.T, r: ^Router, method, path: string, status: Router_Status, route := -1, values: []string = nil, allow := "") {
	params: [MAX_PARAMS]Param
	buf: [128]u8
	res := router_match(r, method, path, &params, buf[:])
	testing.expectf(t, res.status == status, "%s %s: status %v want %v", method, path, res.status, status)
	if res.status != status {
		return
	}
	switch status {
	case .Found:
		testing.expectf(t, res.route_index == route, "%s %s: route %d want %d", method, path, res.route_index, route)
		testing.expectf(t, res.param_count == len(values), "%s %s: %d params want %d", method, path, res.param_count, len(values))
		for v, i in values {
			if i < res.param_count {
				testing.expectf(t, params[i].value == v, "%s %s: param %d is %q want %q", method, path, i, params[i].value, v)
			}
		}
	case .Method_Not_Allowed:
		testing.expectf(t, res.allow == allow, "%s %s: allow %q want %q", method, path, res.allow, allow)
		testing.expect(t, res.route_index == -1)
	case .Not_Found:
		testing.expect(t, res.route_index == -1)
	}
}

@(test)
test_router_missing_method_falls_to_next_choice :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	build_test_router(t, &r, {{.Get, "/a/b"}, {.Post, "/a/:x"}, {.Get, "/a/*rest"}})
	expect_match(t, &r, "POST", "/a/b", .Found, 1, {"b"})
	expect_match(t, &r, "GET", "/a/b", .Found, 0)
	expect_match(t, &r, "GET", "/a/c", .Found, 2, {"c"})
	expect_match(t, &r, "GET", "/a/c/d", .Found, 2, {"c/d"})
	expect_match(t, &r, "GET", "/a", .Found, 2, {""})
	expect_match(t, &r, "HEAD", "/a/b", .Found, 0)
	expect_match(t, &r, "PUT", "/a/b", .Method_Not_Allowed, allow = "GET, HEAD, POST")
	expect_match(t, &r, "POST", "/a/c/d", .Method_Not_Allowed, allow = "GET, HEAD")
	expect_match(t, &r, "DELETE", "/zzz", .Not_Found)
	expect_match(t, &r, "TRACE", "/a/b", .Method_Not_Allowed, allow = "GET, HEAD, POST")
	expect_match(t, &r, "TRACE", "/zzz", .Not_Found)
}

@(test)
test_router_head_uses_get_when_it_has_no_route :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	build_test_router(t, &r, {{.Get, "/h"}, {.Head, "/h"}, {.Get, "/g"}, {.Get, "/p/:id"}, {.Post, "/p/:id/x"}})
	expect_match(t, &r, "HEAD", "/h", .Found, 1)
	expect_match(t, &r, "GET", "/h", .Found, 0)
	expect_match(t, &r, "HEAD", "/g", .Found, 2)
	expect_match(t, &r, "HEAD", "/p/7", .Found, 3, {"7"})
	expect_match(t, &r, "POST", "/h", .Method_Not_Allowed, allow = "GET, HEAD")
	expect_match(t, &r, "HEAD", "/p/7/x", .Method_Not_Allowed, allow = "POST")
}

@(test)
test_router_slashes_count :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	build_test_router(t, &r, {{.Get, "/a/:x"}, {.Get, "/s/"}, {.Get, "/t"}, {.Get, "/w/*rest"}, {.Get, "/"}})
	expect_match(t, &r, "GET", "/a/", .Not_Found)
	expect_match(t, &r, "GET", "/a/x/", .Not_Found)
	expect_match(t, &r, "GET", "/a/x", .Found, 0, {"x"})
	expect_match(t, &r, "GET", "/s/", .Found, 1)
	expect_match(t, &r, "GET", "/s", .Not_Found)
	expect_match(t, &r, "GET", "/t/", .Not_Found)
	expect_match(t, &r, "GET", "/w", .Found, 3, {""})
	expect_match(t, &r, "GET", "/w/", .Found, 3, {""})
	expect_match(t, &r, "GET", "/w//x", .Found, 3, {"/x"})
	expect_match(t, &r, "GET", "/", .Found, 4)
	expect_match(t, &r, "GET", "//", .Not_Found)
	expect_match(t, &r, "GET", "", .Not_Found)
	expect_match(t, &r, "GET", "a", .Not_Found)
}

@(test)
test_router_wide_node_and_first_registered_wins :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	router_init(&r)
	letters := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOP"
	buf: [8]u8
	for i in 0 ..< len(letters) {
		_, ok := router_add(&r, .Get, fmt.bprintf(buf[:], "/%c/:id", letters[i]))
		testing.expect(t, ok)
	}
	_, _ = router_add(&r, .Get, "/dup/:first")
	_, _ = router_add(&r, .Get, "/dup/:second")
	_, _ = router_add(&r, .Post, "/dup/:third")
	router_compile(&r)
	testing.expect(t, r.compiled)
	for i in 0 ..< len(letters) {
		path := fmt.bprintf(buf[:], "/%c/v", letters[i])
		expect_match(t, &r, "GET", path, .Found, i, {"v"})
		expect_match(t, &r, "GET", path[:2], .Not_Found)
	}
	expect_match(t, &r, "GET", "/0/v", .Not_Found)
	expect_match(t, &r, "GET", "/dup/q", .Found, len(letters), {"q"})
	expect_match(t, &r, "POST", "/dup/q", .Found, len(letters) + 2, {"q"})
	params: [MAX_PARAMS]Param
	res := router_match(&r, "GET", "/dup/q", &params, nil)
	testing.expect_value(t, params[0].key, "first")
	testing.expect_value(t, res.param_count, 1)
}

@(test)
test_router_not_compiled_finds_nothing :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	router_init(&r)
	_, _ = router_add(&r, .Get, "/a/:x")
	expect_match(t, &r, "GET", "/a/1", .Not_Found)
	router_compile(&r)
	expect_match(t, &r, "GET", "/a/1", .Found, 0, {"1"})
	_, _ = router_add(&r, .Get, "/b")
	expect_match(t, &r, "GET", "/a/1", .Not_Found)
	router_compile(&r)
	expect_match(t, &r, "GET", "/b", .Found, 1)
	expect_match(t, &r, "GET", "/a/1", .Found, 0, {"1"})
	router_compile(&r)
	expect_match(t, &r, "GET", "/a/2", .Found, 0, {"2"})
}

@(test)
test_router_match_without_param_buffer :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	build_test_router(t, &r, {{.Get, "/a/:x/:y"}, {.Get, "/f/*rest"}})
	res := router_match(&r, "GET", "/a/1/2", nil, nil)
	testing.expect_value(t, res.status, Router_Status.Found)
	testing.expect_value(t, res.param_count, 2)
	res = router_match(&r, "GET", "/f/1/2", nil, nil)
	testing.expect_value(t, res.status, Router_Status.Found)
	res = router_match(&r, "PUT", "/f/1/2", nil, nil)
	testing.expect_value(t, res.status, Router_Status.Method_Not_Allowed)
	testing.expect_value(t, len(res.allow), 0)
}

// Failing_Allocator forwards to inner until fail is set, then refuses every request for memory.
@(private)
Failing_Allocator :: struct {
	inner: mem.Allocator,
	fail:  bool,
}

@(private)
failing_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Failing_Allocator)(data)
	if f.fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		return nil, .Out_Of_Memory
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_router_compile_survives_out_of_memory :: proc(t: ^testing.T) {
	state := Failing_Allocator{inner = context.allocator}
	r: Router
	router_init(&r, mem.Allocator{procedure = failing_allocator_proc, data = &state})
	defer router_destroy(&r)
	_, _ = router_add(&r, .Get, "/a/:x")
	_, _ = router_add(&r, .Get, "/b")
	state.fail = true
	router_compile(&r)
	testing.expect(t, !r.compiled, "compile must fail when the block cannot be allocated")
	expect_match(t, &r, "GET", "/b", .Not_Found)
	testing.expect_value(t, router_compiled_bytes(&r), 0)
	state.fail = false
	router_compile(&r)
	testing.expect(t, r.compiled)
	expect_match(t, &r, "GET", "/a/1", .Found, 0, {"1"})
}

@(test)
test_router_compiled_tables_are_one_block :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	r: Router
	router_init(&r, mem.tracking_allocator(&tracking))
	for i in 0 ..< 40 {
		buf: [24]u8
		_, _ = router_add(&r, .Get, fmt.bprintf(buf[:], "/s%d/:id/x", i))
		_, _ = router_add(&r, .Post, fmt.bprintf(buf[:], "/s%d", i))
	}
	before := len(tracking.allocation_map)
	router_compile(&r)
	testing.expect(t, r.compiled)
	testing.expect_value(t, len(tracking.allocation_map) - before, 1)
	testing.expect(t, router_compiled_bytes(&r) > 0)
	router_compile(&r)
	testing.expect_value(t, len(tracking.allocation_map) - before, 1)
	router_destroy(&r)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, router_compiled_bytes(&r), 0)
}
