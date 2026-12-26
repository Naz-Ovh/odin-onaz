// Stack buffer safety tests for dynamic sequence unmarshaling.
package njson

import "base:runtime"
import "core:mem"
import "core:testing"

@(private)
Ut_Stack_Missing :: struct {
	name:  string,
	maybe: Maybe(i32),
	ptr:   ^int,
	kv:    map[string]int,
	list:  []int,
}

@(private)
Ut_Stack_Pod :: struct {
	id:   i64,
	flag: bool,
	val:  f64,
}

@(private)
Ut_Stack_Map_Item :: struct {
	id: int,
	kv: map[string]int,
}

@(private)
Ut_Stack_Align_Probe :: distinct u64

@(private)
Ut_Stack_Align16 :: struct #align(16) {
	probe: Ut_Stack_Align_Probe,
	hi:    u64,
}

@(private)
Ut_Stack_Align32 :: struct #align(32) {
	probe: Ut_Stack_Align_Probe,
	lo:    u64,
	hi:    u64,
}

@(private)
ut_stack_align_expect: int
@(private)
ut_stack_align_seen: int
@(private)
ut_stack_align_bad: bool

@(private)
ut_stack_align_hook :: proc(c: ^Cursor, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error {
	_ = alloc
	ut_stack_align_seen += 1
	if ut_stack_align_expect <= 0 || uintptr(dst.data) % uintptr(ut_stack_align_expect) != 0 {
		ut_stack_align_bad = true
	}
	pn, nerr := cursor_read_number(c)
	if nerr.code != .None {
		return Unmarshal_Error{kind = .Parse_Error, line = int(nerr.line), column = int(nerr.col), message = nerr.msg}
	}
	if pn.kind == .Uint {
		(^u64)(dst.data)^ = pn.u_val
	} else {
		(^u64)(dst.data)^ = u64(pn.i_val)
	}
	return {}
}

@(private)
ut_stack_free_missing :: proc(items: []Ut_Stack_Missing, alloc: runtime.Allocator) {
	for &it in items {
		if len(it.name) > 0 { delete(it.name, alloc) }
		if it.ptr != nil { free(it.ptr, alloc) }
		for k, v in it.kv {
			_ = v
			delete(k, alloc)
		}
		delete(it.kv)
		delete(it.list, alloc)
	}
	delete(items, alloc)
}

@(private)
ut_stack_free_map_items :: proc(items: []Ut_Stack_Map_Item, alloc: runtime.Allocator) {
	for &it in items {
		for k, v in it.kv {
			_ = v
			delete(k, alloc)
		}
		delete(it.kv)
	}
	delete(items, alloc)
}

@(test)
test_json_unmarshal_sequence_missing_fields_after_dirty_stack :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	dirty_src := `[{"name":"stale","maybe":7,"ptr":11,"kv":{"k":1},"list":[1,2]},{"name":"stale2","maybe":8,"ptr":12,"kv":{"k":2},"list":[3]}]`
	dirty: []Ut_Stack_Missing
	derr := unmarshal_string(dirty_src, &dirty, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, derr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(dirty), 2)
	testing.expect_value(t, dirty[0].name, "stale")
	testing.expect_value(t, len(dirty[0].kv), 1)
	ut_stack_free_missing(dirty, alloc)

	missing_src := `[{},{"name":"a"},{"maybe":5},{"ptr":9},{"kv":{"z":3}},{"list":[4,5]}]`
	items: []Ut_Stack_Missing
	err := unmarshal_string(missing_src, &items, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(items), 6)
	if len(items) == 6 {
		testing.expect_value(t, items[0].name, "")
		_, ok0 := items[0].maybe.?
		testing.expect(t, !ok0)
		testing.expect(t, items[0].ptr == nil && len(items[0].kv) == 0 && len(items[0].list) == 0)
		testing.expect_value(t, items[1].name, "a")
		mv, okm := items[2].maybe.?
		testing.expect(t, okm && mv == 5)
		testing.expect(t, items[3].ptr != nil && items[3].ptr^ == 9)
		testing.expect_value(t, items[4].kv["z"], 3)
		testing.expect_value(t, items[5].list[0], 4)
		testing.expect_value(t, items[5].list[1], 5)
	}
	ut_stack_free_missing(items, alloc)

	dirty_pod_src := `[{"id":11,"flag":true,"val":1.5},{"id":22,"flag":false,"val":2.5},{"id":33,"flag":true,"val":3.5}]`
	dirty_pod: []Ut_Stack_Pod
	dperr := unmarshal_string(dirty_pod_src, &dirty_pod, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, dperr.kind, Unmarshal_Error_Kind.None)
	delete(dirty_pod, alloc)

	pod_src := `[{},{"id":33},{"flag":true},{"val":4.5}]`
	pods: []Ut_Stack_Pod
	perr := unmarshal_string(pod_src, &pods, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, perr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(pods), 4)
	if len(pods) == 4 {
		testing.expect(t, pods[0].id == 0 && !pods[0].flag && pods[0].val == 0)
		testing.expect_value(t, pods[1].id, i64(33))
		testing.expect(t, pods[2].flag && pods[2].id == 0 && pods[2].val == 0)
		testing.expect(t, pods[3].val == 4.5 && pods[3].id == 0 && !pods[3].flag)
	}
	delete(pods, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_json_unmarshal_sequence_struct_with_map :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	src := `[{"id":1,"kv":{"a":1,"b":2}},{"id":2,"kv":{}},{"id":3},{"id":4,"kv":{"c":3}}]`
	items: []Ut_Stack_Map_Item
	err := unmarshal_string(src, &items, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(items), 4)
	if len(items) == 4 {
		testing.expect_value(t, items[0].kv["a"], 1)
		testing.expect_value(t, items[0].kv["b"], 2)
		testing.expect_value(t, len(items[1].kv), 0)
		testing.expect(t, items[2].kv == nil)
		testing.expect_value(t, items[3].kv["c"], 3)
	}
	ut_stack_free_map_items(items, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_json_unmarshal_sequence_aligned_elements :: proc(t: ^testing.T) {
	hooks := [?]Custom_Unmarshal_Entry{{id = typeid_of(Ut_Stack_Align_Probe), fn = ut_stack_align_hook}}
	opts := UNMARSHAL_DEFAULT
	opts.custom_unmarshalers = hooks[:]

	ut_stack_align_expect = align_of(Ut_Stack_Align16)
	ut_stack_align_seen = 0
	ut_stack_align_bad = false
	src16 := `[{"probe":1,"hi":2},{"probe":3,"hi":4},{"probe":5,"hi":6},{"probe":7,"hi":8},{"probe":9}]`
	a16: []Ut_Stack_Align16
	e16 := unmarshal_string(src16, &a16, opts)
	testing.expect_value(t, e16.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(a16), 5)
	testing.expect_value(t, ut_stack_align_seen, 5)
	testing.expect(t, !ut_stack_align_bad, "align16 stack slot misaligned")
	if len(a16) == 5 {
		testing.expect(t, u64(a16[0].probe) == 1 && a16[0].hi == 2)
		testing.expect(t, u64(a16[4].probe) == 9 && a16[4].hi == 0)
		testing.expect(t, uintptr(raw_data(a16)) % uintptr(align_of(Ut_Stack_Align16)) == 0)
	}
	delete(a16)

	ut_stack_align_expect = align_of(Ut_Stack_Align32)
	ut_stack_align_seen = 0
	ut_stack_align_bad = false
	src32 := `[{"probe":1,"lo":2,"hi":3},{"probe":4,"lo":5,"hi":6},{"probe":7,"lo":8,"hi":9},{"probe":10,"lo":11,"hi":12},{"probe":13,"lo":14,"hi":15}]`
	a32: []Ut_Stack_Align32
	e32 := unmarshal_string(src32, &a32, opts)
	testing.expect_value(t, e32.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(a32), 5)
	testing.expect_value(t, ut_stack_align_seen, 5)
	testing.expect(t, !ut_stack_align_bad, "align32 element misaligned")
	if len(a32) == 5 {
		testing.expect(t, u64(a32[0].probe) == 1 && a32[0].lo == 2 && a32[0].hi == 3)
		testing.expect(t, u64(a32[4].probe) == 13 && a32[4].lo == 14 && a32[4].hi == 15)
		testing.expect(t, uintptr(raw_data(a32)) % uintptr(align_of(Ut_Stack_Align32)) == 0)
	}
	delete(a32)
}

@(private)
Ut_Stack_Fail_Item :: struct {
	id:   int,
	name: string,
}

@(private)
Ut_Stack_Fail_Alloc :: struct {
	track:   mem.Tracking_Allocator,
	calls:   int,
	fail_at: int,
}

@(private)
ut_stack_fail_alloc_proc :: proc(
	ad: rawptr,
	mode: runtime.Allocator_Mode,
	size, align: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Ut_Stack_Fail_Alloc)(ad)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if st.calls >= st.fail_at {
			st.calls += 1
			return nil, .Out_Of_Memory
		}
		st.calls += 1
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	backing := mem.tracking_allocator(&st.track)
	return backing.procedure(backing.data, mode, size, align, old_memory, old_size, loc)
}

@(private)
ut_stack_free_fail_items :: proc(items: []Ut_Stack_Fail_Item, alloc: runtime.Allocator) {
	for &it in items {
		if len(it.name) > 0 { delete(it.name, alloc) }
	}
	delete(items, alloc)
}

@(test)
test_json_unmarshal_sequence_each_allocation_failure_cleans_up :: proc(t: ^testing.T) {
	src := `[{"id":0,"name":"item-0"},{"id":1,"name":"item-1"},{"id":2,"name":"item-2"},{"id":3,"name":"item-3"},{"id":4,"name":"item-4"},{"id":5,"name":"item-5"},{"id":6,"name":"item-6"},{"id":7,"name":"item-7"},{"id":8,"name":"item-8"},{"id":9,"name":"item-9"}]`
	failures := 0
	success := false
	for fail_at in 0 ..< 64 {
		st: Ut_Stack_Fail_Alloc
		mem.tracking_allocator_init(&st.track, context.allocator)
		st.fail_at = fail_at
		alloc := runtime.Allocator{data = &st, procedure = ut_stack_fail_alloc_proc}
		items: []Ut_Stack_Fail_Item
		err := unmarshal_string(src, &items, UNMARSHAL_DEFAULT, alloc)
		if err.kind == .None {
			success = true
			testing.expect_value(t, len(items), 10)
			if len(items) == 10 {
				testing.expect_value(t, items[9].name, "item-9")
			}
		} else {
			failures += 1
			testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Out_Of_Memory)
		}
		ut_stack_free_fail_items(items, alloc)
		testing.expect_value(t, len(st.track.allocation_map), 0)
		testing.expect_value(t, len(st.track.bad_free_array), 0)
		testing.expect_value(t, st.track.current_memory_allocated, i64(0))
		mem.tracking_allocator_destroy(&st.track)
		if success { break }
	}
	testing.expect(t, failures >= 3, "expected allocations to fail")
	testing.expect(t, success, "expected a later fail_at to succeed")

	pod_src := `[{"id":0,"flag":true,"val":1.5},{"id":1,"flag":false,"val":2.5},{"id":2,"flag":true,"val":3.5}]`
	pod_failures := 0
	pod_success := false
	for fail_at in 0 ..< 16 {
		st: Ut_Stack_Fail_Alloc
		mem.tracking_allocator_init(&st.track, context.allocator)
		st.fail_at = fail_at
		alloc := runtime.Allocator{data = &st, procedure = ut_stack_fail_alloc_proc}
		pods: []Ut_Stack_Pod
		err := unmarshal_string(pod_src, &pods, UNMARSHAL_DEFAULT, alloc)
		if err.kind == .None {
			pod_success = true
		} else {
			pod_failures += 1
			testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Out_Of_Memory)
		}
		delete(pods, alloc)
		testing.expect_value(t, len(st.track.allocation_map), 0)
		testing.expect_value(t, len(st.track.bad_free_array), 0)
		testing.expect_value(t, st.track.current_memory_allocated, i64(0))
		mem.tracking_allocator_destroy(&st.track)
		if pod_success { break }
	}
	testing.expect(t, pod_failures >= 1, "expected pod allocation to fail")
	testing.expect(t, pod_success, "expected a later pod fail_at to succeed")
}
