package ono

import "core:log"
import "core:mem"
import "core:testing"

// Fail_Alloc passes calls to its backing allocator until `limit` allocations or growths were made.
Fail_Alloc :: struct {
	backing: mem.Allocator,
	count:   int,
	limit:   int,
}

oa_fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	fa := cast(^Fail_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fa.count += 1
		if fa.count > fa.limit {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// For n = 0, 1, 2 ... the n-th allocation after the routes were added fails. Each run must end with
// a false result or with the same document as an app with enough memory. No run may leak.
@(test)
test_openapi_out_of_memory :: proc(t: ^testing.T) {
	reference := app_init(Test_State, Test_State{})
	defer app_destroy(&reference)
	oa_build_example(&reference)
	want, wok := openapi_json(&reference, oa_info())
	testing.expect(t, wok)
	defer delete(want)

	finished := false
	runs := 0
	for n in 0 ..< 100000 {
		fa := Fail_Alloc{backing = context.allocator, limit = max(int)}
		alloc := mem.Allocator{procedure = oa_fail_alloc_proc, data = &fa}
		app := app_init(Test_State, Test_State{}, {}, alloc)
		oa_register_routes(&app)
		fa.limit = fa.count + n
		oa_describe_all(&app)
		described := app_error(&app) == "" // A refused describe call is noted.
		got, ok := openapi_json(&app, oa_info(), alloc)
		if ok && described {
			testing.expect(t, got == want, "a run that got memory gave another document")
			finished = true
		} else if !ok {
			testing.expect_value(t, got, "")
		}
		runs += 1
		if ok {
			delete(got, alloc)
		}
		app_destroy(&app)
		if finished {
			break
		}
	}
	testing.expect(t, finished, "no run got enough memory")
	testing.expect(t, runs > 100, "the test stopped before it went through many allocations")
	log.infof("%d runs with a failing allocator", runs)
}
