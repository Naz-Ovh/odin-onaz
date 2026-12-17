// Focused tests for max_depth enforcement (arrays and inline tables) and
// exhaustive N-th allocation failure recovery across parse, emit, and Builder
// with zero memory leaks.
package toml

import "base:runtime"
import "core:strings"
import "core:testing"

@(private)
Fail_After_Alloc :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
fail_after_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Fail_After_Alloc)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.alloc_count
		st.alloc_count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
make_nested_arrays_src :: proc(depth: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "x = ")
	for _ in 0 ..< depth {
		strings.write_byte(&b, '[')
	}
	strings.write_string(&b, "1")
	for _ in 0 ..< depth {
		strings.write_byte(&b, ']')
	}
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

@(private)
make_nested_inline_tables_src :: proc(depth: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "x = ")
	for _ in 0 ..< depth {
		strings.write_string(&b, "{a = ")
	}
	strings.write_string(&b, "1")
	for _ in 0 ..< depth {
		strings.write_byte(&b, '}')
	}
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

@(private)
make_rich_parse_src :: proc(allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "k1.k2.k3.k4.k5.k6.k7.k8.k9.k10 = 1\n")
	strings.write_string(&b, "long_float = 1")
	for _ in 0 ..< 140 {
		strings.write_string(&b, "_0")
	}
	strings.write_string(&b, ".25\n")
	for i in 0 ..< 180 {
		strings.write_string(&b, "[[items]]\nname = \"item_payload_value_")
		strings.write_i64(&b, i64(i))
		strings.write_string(&b, strings.repeat("abcdefghij", 40, context.temp_allocator))
		strings.write_string(&b, "\\n\"\n")
	}
	return strings.to_string(b)
}

@(private)
build_rich_sample :: proc(alloc: runtime.Allocator) -> Status {
	b: Builder
	if st := builder_init(&b, alloc); st != .Ok {
		return st
	}
	defer builder_destroy(&b)

	if st := builder_open_table(&b, "section"); st != .Ok {
		return st
	}
	payload := strings.repeat("0123456789abcdef", 64, context.temp_allocator)
	for i in 0 ..< 96 {
		key_b := strings.builder_make(context.temp_allocator)
		strings.write_string(&key_b, "entry_")
		strings.write_i64(&key_b, i64(i))
		if st := builder_put_string(&b, strings.to_string(key_b), payload); st != .Ok {
			return st
		}
	}
	if st := builder_close(&b); st != .Ok {
		return st
	}
	doc, fst := builder_finish(&b)
	if fst != .Ok {
		return fst
	}
	document_destroy(&doc)
	return .Ok
}

@(test)
test_max_depth_arrays :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	limit := u32(8)

	ok_src := make_nested_arrays_src(int(limit))
	doc_ok, st_ok := parse(ok_src, Options{max_depth = limit})
	testing.expect(t, st_ok == .Ok)
	document_destroy(&doc_ok)

	bad_src := make_nested_arrays_src(int(limit) + 1)
	doc_bad, st_bad := parse(bad_src, Options{max_depth = limit})
	testing.expect(t, st_bad == .Err_Depth)
	document_destroy(&doc_bad)
}

@(test)
test_max_depth_inline_tables :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	limit := u32(8)

	ok_src := make_nested_inline_tables_src(int(limit))
	doc_ok, st_ok := parse(ok_src, Options{max_depth = limit})
	testing.expect(t, st_ok == .Ok)
	document_destroy(&doc_ok)

	bad_src := make_nested_inline_tables_src(int(limit) + 1)
	doc_bad, st_bad := parse(bad_src, Options{max_depth = limit})
	testing.expect(t, st_bad == .Err_Depth)
	document_destroy(&doc_bad)
}

@(test)
test_alloc_failure_parse :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := make_rich_parse_src()
	defer delete(src)

	count_state := Fail_After_Alloc{backing = context.allocator, fail_at = -1}
	count_alloc := runtime.Allocator{procedure = fail_after_proc, data = &count_state}
	full_doc, full_st := parse(src, {}, count_alloc)
	testing.expect(t, full_st == .Ok)
	document_destroy(&full_doc)

	total := count_state.alloc_count
	testing.expect(t, total >= 4)

	for fail_idx in 0 ..< total {
		fa_state := Fail_After_Alloc{backing = context.allocator, fail_at = fail_idx}
		fa := runtime.Allocator{procedure = fail_after_proc, data = &fa_state}
		doc, st := parse(src, {}, fa)
		testing.expectf(t, st == .Err_Alloc, "fail_at=%d expected Err_Alloc, got %v", fail_idx, st)
		document_destroy(&doc)
	}
}

@(test)
test_alloc_failure_emit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := make_rich_parse_src()
	defer delete(src)

	doc, pst := parse(src)
	testing.expect(t, pst == .Ok)
	defer document_destroy(&doc)

	count_state := Fail_After_Alloc{backing = context.allocator, fail_at = -1}
	count_alloc := runtime.Allocator{procedure = fail_after_proc, data = &count_state}
	full_out, full_st := emit(&doc, count_alloc)
	testing.expect(t, full_st == .Ok)
	delete(full_out, count_alloc)

	total := count_state.alloc_count
	testing.expect(t, total >= 3)

	for fail_idx in 0 ..< total {
		fa_state := Fail_After_Alloc{backing = context.allocator, fail_at = fail_idx}
		fa := runtime.Allocator{procedure = fail_after_proc, data = &fa_state}
		out, st := emit(&doc, fa)
		testing.expectf(t, st == .Err_Alloc && len(out) == 0, "emit fail_at=%d expected Err_Alloc, got %v", fail_idx, st)
		delete(out, fa)
	}
}

@(test)
test_alloc_failure_builder :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	count_state := Fail_After_Alloc{backing = context.allocator, fail_at = -1}
	count_alloc := runtime.Allocator{procedure = fail_after_proc, data = &count_state}
	testing.expect(t, build_rich_sample(count_alloc) == .Ok)

	total := count_state.alloc_count
	testing.expect(t, total >= 3)

	for fail_idx in 0 ..< total {
		fa_state := Fail_After_Alloc{backing = context.allocator, fail_at = fail_idx}
		fa := runtime.Allocator{procedure = fail_after_proc, data = &fa_state}
		st := build_rich_sample(fa)
		testing.expectf(t, st == .Err_Alloc, "builder fail_at=%d expected Err_Alloc, got %v", fail_idx, st)
	}
}
