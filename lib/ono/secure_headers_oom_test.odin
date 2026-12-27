package ono

import "onaz:ono/middleware"
import secure_headers_core "onaz:ono/middleware/secure_headers"
import "core:mem"
import "core:testing"
import vmem "core:mem/virtual"

// Tests of the security headers failure path and of header_static_list.

@(private)
sh_never_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	return text(200, "reached")
}

@(private)
sh_oom_alloc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	_ = data
	_ = mode
	_ = size
	_ = alignment
	_ = old_memory
	_ = old_size
	_ = loc
	return nil, .Out_Of_Memory
}

@(private)
sh_size_alloc_data :: struct {
	backing:   mem.Allocator,
	fail_size: int,
}

@(private)
sh_size_alloc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	a := cast(^sh_size_alloc_data)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size == a.fail_size {
			return nil, .Out_Of_Memory
		}
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
sh_run_failed :: proc(t: ^testing.T, data: rawptr, arena: mem.Allocator, label: string) {
	state := Test_State{}
	chain := [1]Chain_Entry(Test_State){Chain_Entry(Test_State){plain = sh_never_handler}}
	ctx := Ctx(Test_State){app = &state, arena = arena}
	ctx._chain = chain[:]
	res := secure_headers_run(&ctx, data)
	e, is_err := res.(Http_Error)
	testing.expectf(t, is_err && e.status == 500, "%s: answer %v", label, res)
	testing.expectf(t, state.hits == 0, "%s: next must not run", label)
}

@(test)
test_secure_headers_out_of_memory_answers_500 :: proc(t: ^testing.T) {
	prep: vmem.Arena
	if aerr := vmem.arena_init_growing(&prep); aerr != .None {
		testing.expectf(t, false, "arena init failed: %v", aerr)
		return
	}
	defer vmem.arena_destroy(&prep)
	env := Prepare_Env{allocator = vmem.arena_allocator(&prep)}

	nonce_cfg := middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{script_src = []string{secure_headers_core.CSP_NONCE}}}
	nonce_p := secure_headers_core.prepare(nonce_cfg, &env)
	if !testing.expect(t, len(nonce_p.problem) == 0, "prepare with nonce") {
		return
	}
	sh_run_failed(t, nonce_p.data, mem.Allocator{procedure = sh_oom_alloc}, "nonce")

	req: vmem.Arena
	if aerr := vmem.arena_init_growing(&req); aerr != .None {
		testing.expectf(t, false, "request arena init failed: %v", aerr)
		return
	}
	defer vmem.arena_destroy(&req)
	// "script-src " is 11 bytes, plus one 32-byte nonce phrase: 43 bytes for the CSP text.
	alloc_data := sh_size_alloc_data{backing = vmem.arena_allocator(&req), fail_size = 43}
	alloc := mem.Allocator{procedure = sh_size_alloc, data = &alloc_data}
	sh_run_failed(t, nonce_p.data, alloc, "CSP text")
}

@(test)
test_header_static_list_replaces_set_headers :: proc(t: ^testing.T) {
	list: [2]Static_Header
	ok: bool
	list[0], ok = static_header("X-Frame-Options", "DENY", context.allocator)
	if !testing.expect(t, ok, "static header frame") {
		return
	}
	defer delete(list[0].line)
	list[1], ok = static_header("X-Content-Type-Options", "nosniff", context.allocator)
	if !testing.expect(t, ok, "static header type") {
		return
	}
	defer delete(list[1].line)

	r: Request
	_ = header(&r, "X-Frame-Options", "SAMEORIGIN")
	_ = header(&r, "X-Keep", "1")
	if !testing.expect(t, header_static_list(&r, list[:]), "header_static_list") {
		return
	}
	testing.expect_value(t, r.resp_hdr_len, 3)
	headers := resp_headers(&r)
	testing.expect_value(t, headers[0].name, "X-Frame-Options")
	testing.expect_value(t, headers[0].value, "DENY")
	testing.expect_value(t, headers[1].name, "X-Keep")
	testing.expect_value(t, headers[1].value, "1")
	testing.expect_value(t, headers[2].name, "X-Content-Type-Options")
	testing.expect_value(t, headers[2].value, "nosniff")
	_ = header(&r, "X-Frame-Options", "SAMEORIGIN")
	testing.expect_value(t, r.resp_hdr_len, 3)
	headers = resp_headers(&r)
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
	list: [len(names)]Static_Header
	for name, i in names {
		ok: bool
		list[i], ok = static_header(name, "v", vmem.arena_allocator(&arena))
		if !testing.expect(t, ok, "static header") {
			return
		}
	}
	r := Request{arena = vmem.arena_allocator(&arena)}
	_ = header(&r, "X-First", "1")
	if !testing.expect(t, header_static_list(&r, list[:]), "header_static_list") {
		return
	}
	testing.expect_value(t, r.resp_hdr_len, len(names) + 1)
	for name, i in names {
		testing.expect_value(t, resp_headers(&r)[i + 1].name, name)
		testing.expect_value(t, resp_headers(&r)[i + 1].value, "v")
	}
	testing.expect_value(t, resp_headers(&r)[0].name, "X-First")
}
