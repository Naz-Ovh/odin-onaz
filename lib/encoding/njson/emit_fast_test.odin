// Tests for the fast compact writer: guarded boundaries, failures and growth.
package njson

import "base:runtime"
import "core:strings"
import "core:testing"

@(private)
Ut_Fail_Alloc :: struct { back: runtime.Allocator, calls: int, fail_at: int }

@(private)
ut_fail_alloc :: proc(
	ad: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	f := (^Ut_Fail_Alloc)(ad)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.calls == f.fail_at {
			f.calls += 1
			return nil, .Out_Of_Memory
		}
		f.calls += 1
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	return f.back.procedure(f.back.data, mode, size, alignment, old_memory, old_size, location)
}

@(test)
test_emit_compact_append_non_empty :: proc(t: ^testing.T) {
	doc, perr := parse(`{"a":[1,2,3],"b":"hello\nworld","c":true}`)
	testing.expect_value(t, perr.code, Error_Code.None)
	if perr.code != .None { return }
	defer document_destroy(&doc)
	want, werr := emit(&doc, EMIT_DEFAULT)
	testing.expect_value(t, werr, Marshal_Error.None)
	defer delete(want)

	buf: [dynamic]u8
	defer delete(buf)
	append(&buf, ..transmute([]u8)string("prefix-"))
	err := emit_to_buffer(&doc, &buf, EMIT_DEFAULT)
	testing.expect_value(t, err, Marshal_Error.None)
	testing.expect_value(t, len(buf), len("prefix-") + len(want))
	testing.expect_value(t, string(buf[:7]), "prefix-")
	testing.expect_value(t, string(buf[7:]), want)

	buf2 := make([dynamic]u8, 0, 4)
	defer delete(buf2)
	append(&buf2, ..transmute([]u8)string("xyz"))
	e2, fallback := emit_compact(&doc, &buf2)
	testing.expect_value(t, e2, Marshal_Error.None)
	testing.expect_value(t, fallback, false)
	testing.expect_value(t, len(buf2), 3 + len(want))
	testing.expect_value(t, string(buf2[:3]), "xyz")
	testing.expect_value(t, string(buf2[3:]), want)
}

@(test)
test_emit_compact_wide_stores_all_capacities :: proc(t: ^testing.T) {
	src := `{"long_key_0123456789012345678901234567890123456789":"plain value 0123456789012345678901234567890123456789","esc":"a\"b\\c\n\u0001tail_012345678901234567890123456789"}`
	doc, perr := parse(src)
	testing.expect_value(t, perr.code, Error_Code.None)
	if perr.code != .None { return }
	defer document_destroy(&doc)
	expected, werr := emit(&doc, EMIT_DEFAULT)
	testing.expect_value(t, werr, Marshal_Error.None)
	if werr != .None { return }
	defer delete(expected)

	guard := new(Ut_Emit_Guard)
	defer free(guard)
	alloc := runtime.Allocator{procedure = ut_emit_guard_alloc, data = guard}
	for target in 0 ..= len(expected) + 8 {
		ut_emit_guard_reset(guard)
		buf: [dynamic]u8
		buf.allocator = alloc
		if target > 0 {
			if rerr := non_zero_reserve(&buf, target); rerr != .None {
				testing.expect(t, false, "guard reserve failed")
				continue
			}
		}
		err, fallback := emit_compact(&doc, &buf)
		testing.expect_value(t, err, Marshal_Error.None)
		testing.expect_value(t, fallback, false)
		testing.expect_value(t, string(buf[:]), expected)
		ok, block, size, bad := ut_emit_guard_check(guard)
		if !ok {
			testing.expectf(t, false, "overflow target=%d block=%d size=%d bad=%d", target, block, size, bad)
		}
	}
}

@(test)
test_emit_compact_deep_cascade_near_end :: proc(t: ^testing.T) {
	guard := new(Ut_Emit_Guard)
	defer free(guard)
	alloc := runtime.Allocator{procedure = ut_emit_guard_alloc, data = guard}
	for depth in ([?]int{17, 64, 100, 150}) {
		b: strings.Builder
		strings.builder_init(&b)
		for _ in 0 ..< depth { strings.write_byte(&b, '[') }
		strings.write_byte(&b, '1')
		for _ in 0 ..< depth { strings.write_byte(&b, ']') }
		src := strings.to_string(b)
		doc, perr := parse(src)
		testing.expect_value(t, perr.code, Error_Code.None)
		if perr.code == .None {
			for target in ([?]int{0, 1, 2, 8, 16, 64, 2 * depth - 8, 2 * depth, 2 * depth + 1, 2 * depth + 8}) {
				ut_emit_guard_reset(guard)
				buf: [dynamic]u8
				buf.allocator = alloc
				if target > 0 {
					if rerr := non_zero_reserve(&buf, target); rerr != .None {
						testing.expect(t, false, "guard reserve failed")
						continue
					}
				}
				err, _ := emit_compact(&doc, &buf)
				testing.expect_value(t, err, Marshal_Error.None)
				testing.expect_value(t, string(buf[:]), src)
				ok, block, size, bad := ut_emit_guard_check(guard)
				if !ok {
					testing.expectf(t, false, "deep overflow depth=%d target=%d block=%d size=%d bad=%d", depth, target, block, size, bad)
				}
			}
			document_destroy(&doc)
		}
		strings.builder_destroy(&b)
	}
}

@(test)
test_emit_compact_allocation_failure_each_growth :: proc(t: ^testing.T) {
	// Escaped string far larger in output than the reserve hint forces repeated growth.
	doc: Document
	doc.root = 1
	doc.src = ""
	append(&doc.nodes, Node{})
	append(&doc.nodes, Node{tag = node_make_tag(.String, NODE_FLAG_ESCAPED, 100), payload = 0})
	for _ in 0 ..< 100 { append(&doc.unescaped, u8(1)) }
	defer document_destroy(&doc)
	expected, werr := emit(&doc, EMIT_DEFAULT, context.allocator)
	testing.expect_value(t, werr, Marshal_Error.None)
	defer delete(expected)

	failures := 0
	success := false
	for fail_at in 0 ..< 12 {
		fa := Ut_Fail_Alloc{back = context.allocator, fail_at = fail_at}
		alloc := runtime.Allocator{procedure = ut_fail_alloc, data = &fa}
		buf: [dynamic]u8
		buf.allocator = alloc
		err := emit_to_buffer(&doc, &buf, EMIT_DEFAULT)
		if err == .None {
			testing.expect_value(t, string(buf[:]), expected)
			success = true
		} else {
			testing.expect_value(t, err, Marshal_Error.Out_Of_Memory)
			failures += 1
		}
		delete(buf)
	}
	testing.expect(t, failures >= 3, "expected growth failures")
	testing.expect(t, success, "expected a later fail_at to succeed")

	// Deep nesting spills frames twice; fail each heap allocation.
	deep, derr := parse(`[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]`)
	testing.expect_value(t, derr.code, Error_Code.None)
	if derr.code != .None { return }
	defer document_destroy(&deep)
	deep_expected, dw := emit(&deep, EMIT_DEFAULT)
	testing.expect_value(t, dw, Marshal_Error.None)
	defer delete(deep_expected)
	deep_failures := 0
	deep_success := false
	for fail_at in 0 ..< 8 {
		fa := Ut_Fail_Alloc{back = context.allocator, fail_at = fail_at}
		alloc := runtime.Allocator{procedure = ut_fail_alloc, data = &fa}
		buf: [dynamic]u8
		buf.allocator = alloc
		err := emit_to_buffer(&deep, &buf, EMIT_DEFAULT)
		if err == .None {
			testing.expect_value(t, string(buf[:]), deep_expected)
			deep_success = true
		} else {
			testing.expect_value(t, err, Marshal_Error.Out_Of_Memory)
			deep_failures += 1
		}
		delete(buf)
	}
	testing.expect(t, deep_failures >= 2, "expected frame spill failures")
	testing.expect(t, deep_success, "expected deep emit to succeed eventually")
}

@(test)
test_emit_compact_malformed_document_contract :: proc(t: ^testing.T) {
	// Malformed non-empty container whose end equals the next id closes as empty.
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_node(&doc, .Array, 0, 1, 2)
		buf: [dynamic]u8
		defer delete(buf)
		err := emit_to_buffer(&doc, &buf, EMIT_DEFAULT)
		testing.expect_value(t, err, Marshal_Error.None)
		testing.expect_value(t, string(buf[:]), "[]")
	}
	// Object key must be a String node.
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_node(&doc, .Object, 0, 1, 4)
		et_add_node(&doc, .Null, 0, 0, 0)
		et_add_node(&doc, .Int, 0, 0, 1)
		buf: [dynamic]u8
		defer delete(buf)
		err := emit_to_buffer(&doc, &buf, EMIT_DEFAULT)
		testing.expect_value(t, err, Marshal_Error.Unsupported_Type)
	}
	// String ranges are checked against the source slice.
	{
		doc: Document
		et_doc_init(&doc, "abc")
		defer et_doc_destroy(&doc)
		et_add_node(&doc, .String, 0, 5, 2)
		buf: [dynamic]u8
		defer delete(buf)
		err := emit_to_buffer(&doc, &buf, EMIT_DEFAULT)
		testing.expect_value(t, err, Marshal_Error.Unsupported_Type)
	}
	// Unknown Kind emitted nothing in the old loop and keeps the surrounding prefix.
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_node(&doc, Kind(42), 0, 0, 0)
		buf: [dynamic]u8
		defer delete(buf)
		append(&buf, u8('x'))
		err := emit_to_buffer(&doc, &buf, EMIT_DEFAULT)
		testing.expect_value(t, err, Marshal_Error.None)
		testing.expect_value(t, string(buf[:]), "x")
	}
}
