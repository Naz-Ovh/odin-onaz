package njson

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"

@(private)
Dup_Fail_Alloc :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
}

@(private)
dup_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Dup_Fail_Alloc)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.count
		st.count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(private, require_results)
dup_make_keys :: proc(count: int, duplicate: bool) -> string {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '{')
	for i in 0 ..< count {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, `"k`)
		strings.write_int(&b, i)
		strings.write_string(&b, `":0`)
	}
	if duplicate {
		strings.write_string(&b, `,"k0":1`)
	}
	strings.write_byte(&b, '}')
	return strings.clone(strings.to_string(b))
}

@(test)
test_document_has_duplicate_key_nested_and_escaped :: proc(t: ^testing.T) {
	cases := []struct {
		text:  string,
		found: bool,
	}{
		{`{"a":1,"b":2}`, false},
		{`{"a":1,"a":2}`, true},
		{`{"a":{"b":1,"b":2}}`, true},
		{`{"a":[{"x":1,"x":2}]}`, true},
		{`{"a":[{"x":1,"y":2}]}`, false},
		{`{"a":1,"\u0061":2}`, true},
		{`{"\u0061":1,"a":2}`, true},
		{`{"\n":1,"\u000a":2}`, true},
	}
	for c in cases {
		doc, perr := parse(c.text)
		testing.expect_value(t, perr.code, Error_Code.None)
		found, derr := document_has_duplicate_key(&doc)
		testing.expect_value(t, derr.code, Error_Code.None)
		testing.expect_value(t, found, c.found)
		document_destroy(&doc)
	}
}

@(test)
test_document_has_duplicate_key_many_keys :: proc(t: ^testing.T) {
	for count in ([]int{33, 1000}) {
		for duplicate in ([]bool{false, true}) {
			text := dup_make_keys(count, duplicate)
			defer delete(text)
			doc, perr := parse(text)
			testing.expect_value(t, perr.code, Error_Code.None)
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			found, derr := document_has_duplicate_key(&doc, mem.tracking_allocator(&track))
			testing.expect_value(t, derr.code, Error_Code.None)
			testing.expect_value(t, found, duplicate)
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			mem.tracking_allocator_destroy(&track)
			document_destroy(&doc)
		}
	}
}

@(test)
test_document_has_duplicate_key_equal_length_keys :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '{')
	// 40 keys of equal length in the small and map branches.
	for i in 0 ..< 40 {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, `"key`)
		if i < 10 {
			strings.write_byte(&b, '0')
		}
		strings.write_int(&b, i)
		strings.write_string(&b, `":0`)
	}
	strings.write_string(&b, `,"key00":1}`)
	doc, perr := parse(strings.to_string(b))
	testing.expect_value(t, perr.code, Error_Code.None)
	found, derr := document_has_duplicate_key(&doc)
	testing.expect_value(t, derr.code, Error_Code.None)
	testing.expect(t, found)
	document_destroy(&doc)
}

@(test)
test_document_has_duplicate_key_allocation_failure :: proc(t: ^testing.T) {
	text := dup_make_keys(33, true)
	defer delete(text)
	doc, perr := parse(text)
	testing.expect_value(t, perr.code, Error_Code.None)
	defer document_destroy(&doc)
	st := Dup_Fail_Alloc{backing = context.allocator, fail_at = 0}
	alloc := runtime.Allocator{data = &st, procedure = dup_fail_alloc_proc}
	found, derr := document_has_duplicate_key(&doc, alloc)
	testing.expect(t, !found)
	testing.expect_value(t, derr.code, Error_Code.No_Mem)
}

@(test)
test_document_has_duplicate_key_very_deep :: proc(t: ^testing.T) {
	// 20,000 levels would overflow a recursive walk on small stacks.
	DEPTH :: 20_000
	for duplicate in ([2]bool{false, true}) {
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		for _ in 0 ..< DEPTH {
			strings.write_string(&b, `{"a":0,"b":`)
		}
		strings.write_string(&b, duplicate ? `{"c":1,"c":2}` : `{"c":1,"d":2}`)
		for _ in 0 ..< DEPTH {
			strings.write_byte(&b, '}')
		}
		doc, perr := parse(strings.to_string(b), {max_depth = DEPTH + 8})
		defer document_destroy(&doc)
		testing.expect_value(t, perr.code, Error_Code.None)
		found, err := document_has_duplicate_key(&doc)
		testing.expect_value(t, err.code, Error_Code.None)
		testing.expect_value(t, found, duplicate)
	}
}
