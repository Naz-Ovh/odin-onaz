package ono_middleware_tests

import "onaz:ono"
import "core:testing"
import vmem "core:mem/virtual"

// Tests of the security headers failure path and of header_static_list.

@(test)
test_header_static_list_replaces_set_headers :: proc(t: ^testing.T) {
	list: [2]ono.Static_Header
	ok: bool
	list[0], ok = ono.static_header("X-Frame-Options", "DENY", context.allocator)
	if !testing.expect(t, ok, "static header frame") {
		return
	}
	defer delete(list[0].line)
	list[1], ok = ono.static_header("X-Content-Type-Options", "nosniff", context.allocator)
	if !testing.expect(t, ok, "static header type") {
		return
	}
	defer delete(list[1].line)

	r: ono.Request
	_ = ono.header(&r, "X-Frame-Options", "SAMEORIGIN")
	_ = ono.header(&r, "X-Keep", "1")
	if !testing.expect(t, ono.header_static_list(&r, list[:]), "header_static_list") {
		return
	}
	testing.expect_value(t, r.resp_hdr_len, 3)
	headers := ono.resp_headers(&r)
	testing.expect_value(t, headers[0].name, "X-Frame-Options")
	testing.expect_value(t, headers[0].value, "DENY")
	testing.expect_value(t, headers[1].name, "X-Keep")
	testing.expect_value(t, headers[1].value, "1")
	testing.expect_value(t, headers[2].name, "X-Content-Type-Options")
	testing.expect_value(t, headers[2].value, "nosniff")
	_ = ono.header(&r, "X-Frame-Options", "SAMEORIGIN")
	testing.expect_value(t, r.resp_hdr_len, 3)
	headers = ono.resp_headers(&r)
	testing.expect_value(t, headers[0].value, "SAMEORIGIN")
}

@(test)
test_header_static_list_over_inline_room :: proc(t: ^testing.T) {
	arena: vmem.Arena
	if aerr := vmem.arena_init_growing(&arena); aerr != .None {
		testing.expectf(t, false, "arena init failed: %v", aerr)
		return
	}
	defer vmem.arena_destroy(&arena)
	names := [?]string{
		"X-A0", "X-A1", "X-A2", "X-A3", "X-A4", "X-A5", "X-A6", "X-A7", "X-A8", "X-A9",
		"X-B0", "X-B1", "X-B2", "X-B3", "X-B4", "X-B5", "X-B6", "X-B7", "X-B8", "X-B9",
	}
	list: [len(names)]ono.Static_Header
	for name, i in names {
		ok: bool
		list[i], ok = ono.static_header(name, "v", vmem.arena_allocator(&arena))
		if !testing.expect(t, ok, "static header") {
			return
		}
	}
	r := ono.Request{arena = vmem.arena_allocator(&arena)}
	_ = ono.header(&r, "X-First", "1")
	if !testing.expect(t, ono.header_static_list(&r, list[:]), "header_static_list") {
		return
	}
	testing.expect_value(t, r.resp_hdr_len, len(names) + 1)
	for name, i in names {
		testing.expect_value(t, ono.resp_headers(&r)[i + 1].name, name)
		testing.expect_value(t, ono.resp_headers(&r)[i + 1].value, "v")
	}
	testing.expect_value(t, ono.resp_headers(&r)[0].name, "X-First")
}
