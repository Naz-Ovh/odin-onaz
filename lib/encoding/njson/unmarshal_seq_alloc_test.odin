// Tracking allocator regression for sequence exact/shrink allocation and shrink failure cleanup.
package njson
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

@(private)
Ut_Seq_Item :: struct {
	id:  int,
	tag: string,
}

@(private)
Ut_Seq_Slice_Doc :: struct {
	exact:  []Ut_Seq_Item,
	shrink: []Ut_Seq_Item,
}

@(private)
Ut_Seq_Dyn_Doc :: struct {
	exact:  [dynamic]Ut_Seq_Item,
	shrink: [dynamic]Ut_Seq_Item,
}

@(private)
Ut_Seq_Alloc :: struct {
	track:        mem.Tracking_Allocator,
	fail_shrinks: bool,
	shrink_calls: int,
}

@(private)
ut_seq_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Ut_Seq_Alloc)(allocator_data)
	if mode == .Resize_Non_Zeroed && size < old_size {
		st.shrink_calls += 1
		if st.fail_shrinks { return nil, .Out_Of_Memory }
	}
	backing := mem.tracking_allocator(&st.track)
	return backing.procedure(backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(private)
ut_seq_alloc_init :: proc(st: ^Ut_Seq_Alloc, fail_shrinks := false) {
	mem.tracking_allocator_init(&st.track, context.allocator)
	st.fail_shrinks = fail_shrinks
	st.shrink_calls = 0
}

@(private)
ut_seq_alloc :: proc(st: ^Ut_Seq_Alloc) -> runtime.Allocator {
	return runtime.Allocator{data = st, procedure = ut_seq_alloc_proc}
}

@(private)
ut_write_seq_item :: proc(b: ^strings.Builder, id, tag_id: int, prefix: string) {
	strings.write_string(b, `{"id":`)
	strings.write_int(b, id)
	strings.write_string(b, `,"tag":"`)
	strings.write_string(b, prefix)
	strings.write_byte(b, '-')
	strings.write_int(b, tag_id)
	strings.write_string(b, `"}`)
}

@(private)
ut_write_seq_json :: proc(b: ^strings.Builder) {
	strings.write_string(b, `{"exact":[`)
	for i in 0 ..< 8 {
		if i > 0 { strings.write_byte(b, ',') }
		ut_write_seq_item(b, i, i, "item")
	}
	strings.write_string(b, `],"shrink":[`)
	for i in 0 ..< 5 {
		if i > 0 { strings.write_byte(b, ',') }
		ut_write_seq_item(b, i + 100, i, "shrink")
	}
	strings.write_string(b, `]}`)
}

@(private)
ut_expect_seq_items :: proc(
	t: ^testing.T,
	items: []Ut_Seq_Item,
	base_id: int,
	prefix: string,
	count: int,
) {
	testing.expect_value(t, len(items), count)
	for it, i in items {
		testing.expect_value(t, it.id, base_id + i)
		buf: [32]u8
		testing.expect_value(t, it.tag, fmt.bprintf(buf[:], "%s-%d", prefix, i))
	}
}

@(private)
ut_free_slice_doc :: proc(doc: ^Ut_Seq_Slice_Doc, alloc: runtime.Allocator) {
	for it in doc.exact { delete(it.tag, alloc) }
	for it in doc.shrink { delete(it.tag, alloc) }
	delete(doc.exact, alloc)
	delete(doc.shrink, alloc)
	doc^ = {}
}

@(private)
ut_free_dyn_doc :: proc(doc: ^Ut_Seq_Dyn_Doc, alloc: runtime.Allocator) {
	for it in doc.exact { delete(it.tag, alloc) }
	for it in doc.shrink { delete(it.tag, alloc) }
	delete(doc.exact)
	delete(doc.shrink)
	doc^ = {}
}

@(test)
test_json_unmarshal_sequence_alloc_exact_and_shrink :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	ut_write_seq_json(&b)
	src := strings.to_string(b)

	st: Ut_Seq_Alloc
	ut_seq_alloc_init(&st)
	defer mem.tracking_allocator_destroy(&st.track)
	alloc := ut_seq_alloc(&st)

	sdoc: Ut_Seq_Slice_Doc
	serr := unmarshal_string(src, &sdoc, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, serr.kind, Unmarshal_Error_Kind.None)
	ut_expect_seq_items(t, sdoc.exact, 0, "item", 8)
	ut_expect_seq_items(t, sdoc.shrink, 100, "shrink", 5)
	ut_free_slice_doc(&sdoc, alloc)
	testing.expect_value(t, st.shrink_calls, 1)
	testing.expect_value(t, len(st.track.allocation_map), 0)
	testing.expect_value(t, len(st.track.bad_free_array), 0)
	testing.expect_value(t, st.track.current_memory_allocated, i64(0))

	st.shrink_calls = 0
	ddoc: Ut_Seq_Dyn_Doc
	derr := unmarshal_string(src, &ddoc, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, derr.kind, Unmarshal_Error_Kind.None)
	ut_expect_seq_items(t, ddoc.exact[:], 0, "item", 8)
	ut_expect_seq_items(t, ddoc.shrink[:], 100, "shrink", 5)
	ut_free_dyn_doc(&ddoc, alloc)
	testing.expect_value(t, st.shrink_calls, 1)
	testing.expect_value(t, len(st.track.allocation_map), 0)
	testing.expect_value(t, len(st.track.bad_free_array), 0)
	testing.expect_value(t, st.track.current_memory_allocated, i64(0))
}

@(test)
test_json_unmarshal_sequence_shrink_failure_cleanup :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	ut_write_seq_json(&b)
	src := strings.to_string(b)

	st: Ut_Seq_Alloc
	ut_seq_alloc_init(&st, fail_shrinks = true)
	defer mem.tracking_allocator_destroy(&st.track)
	alloc := ut_seq_alloc(&st)

	sdoc: Ut_Seq_Slice_Doc
	serr := unmarshal_string(src, &sdoc, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, serr.kind, Unmarshal_Error_Kind.Out_Of_Memory)
	testing.expect_value(t, st.shrink_calls, 1)
	ut_expect_seq_items(t, sdoc.exact, 0, "item", 8)
	ut_expect_seq_items(t, sdoc.shrink, 100, "shrink", 5)
	ut_free_slice_doc(&sdoc, alloc)
	testing.expect_value(t, len(st.track.allocation_map), 0)
	testing.expect_value(t, len(st.track.bad_free_array), 0)
	testing.expect_value(t, st.track.current_memory_allocated, i64(0))

	st.shrink_calls = 0
	ddoc: Ut_Seq_Dyn_Doc
	derr := unmarshal_string(src, &ddoc, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, derr.kind, Unmarshal_Error_Kind.Out_Of_Memory)
	testing.expect_value(t, st.shrink_calls, 1)
	ut_expect_seq_items(t, ddoc.exact[:], 0, "item", 8)
	ut_expect_seq_items(t, ddoc.shrink[:], 100, "shrink", 5)
	testing.expect_value(t, cap(ddoc.shrink), 8)
	ut_free_dyn_doc(&ddoc, alloc)
	testing.expect_value(t, len(st.track.allocation_map), 0)
	testing.expect_value(t, len(st.track.bad_free_array), 0)
	testing.expect_value(t, st.track.current_memory_allocated, i64(0))
}
