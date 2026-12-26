package staticgen

import "base:runtime"
import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
Dec_Fail_State :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	calls:   int,
}

@(private)
dec_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Dec_Fail_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.calls += 1
		if state.calls == state.fail_at {
			return nil, .Out_Of_Memory
		}
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
encode_named_values :: proc(t: ^testing.T, names: []string, vals: []abi.Abi_Value) -> []u8 {
	type_arr := parse_types(t, names)
	defer destroy_types(type_arr)
	data, err := abi.encode_params(type_arr, vals, context.allocator)
	testing.expect_value(t, err, abi.Error.None)
	return data
}

@(private)
dec_call_error :: proc(kind: Dec_Kind, data: []u8, allocator: runtime.Allocator) -> abi.Error {
	switch kind {
	case .Balance:
		_, err := Dec_balance_of_decode_result(data, allocator)
		return err
	case .Text:
		_, err := Dec_text_decode_result(data, allocator)
		return err
	case .Records:
		_, err := Dec_records_decode_result(data, allocator)
		return err
	case .Many:
		_, err := Dec_many_decode_result(data, allocator)
		return err
	case .Nested:
		_, err := Dec_nested_decode_result(data, allocator)
		return err
	case .Grid:
		_, err := Dec_grid_decode_result(data, allocator)
		return err
	case .Strings:
		_, err := Dec_strings_decode_result(data, allocator)
		return err
	case .Uints:
		_, err := Dec_uints_decode_result(data, allocator)
		return err
	case .StaticTuple:
		_, err := Dec_static_tuple_decode_result(data, allocator)
		return err
	case .Empty:
		_, err := Dec_empty_decode_result(data, allocator)
		return err
	}
	return .None
}

@(private)
check_fail_step :: proc(
	t: ^testing.T,
	kind: Dec_Kind,
	data: []u8,
	fail_at: int,
	label: string,
) -> bool {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Dec_Fail_State{backing = mem.tracking_allocator(&track), fail_at = fail_at}
	fail_alloc := runtime.Allocator{procedure = dec_fail_alloc_proc, data = &state}
	err := dec_call_error(kind, data, fail_alloc)
	if !testing.expect_value(t, err, abi.Error.Alloc_Failed) {
		return false
	}
	if !testing.expect_value(t, state.calls, fail_at) {
		return false
	}
	if !testing.expect_value(t, track.total_allocation_count, i64(fail_at - 1)) {
		return false
	}
	if !testing.expect_value(t, track.current_memory_allocated, i64(0)) {
		return false
	}
	if !testing.expect_value(t, len(track.allocation_map), 0) {
		return false
	}
	if !testing.expect_value(t, len(track.bad_free_array), 0) {
		return false
	}
	_ = label
	return true
}

@(test)
test_decode_static_no_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	balance_data := encode_named_values(
		t,
		[]string{"uint256"},
		[]abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(42)}},
	)
	defer delete(balance_data)
	bal, berr := Dec_balance_of_decode_result(balance_data, tracked)
	testing.expect_value(t, berr, abi.Error.None)
	testing.expect(t, types.u256_eq(bal, types.u256_from_u64(42)))

	digest_bytes: [32]u8
	for i in 0 ..< len(digest_bytes) {
		digest_bytes[i] = u8(5 + i)
	}
	vals := [7]abi.Abi_Value{
		abi.Val_Uint{value = mask_u256(max_u256(), 8)},
		abi.Val_Int{value = types.i256_from_i64(-7)},
		abi.Val_Address{value = addr_bytes(0x12)},
		abi.Val_Bool{value = true},
		fixed_value([4]u8{1, 2, 3, 4}),
		fixed_value(digest_bytes),
		abi.Val_Array{items = []abi.Abi_Value{
			abi.Val_Uint{value = types.u256_from_u64(9)},
			abi.Val_Uint{value = types.u256_from_u64(10)},
		}},
	}
	many_data := encode_named_values(t, DEC_MANY_NAMES[:], vals[:])
	defer delete(many_data)
	_, merr := Dec_many_decode_result(many_data, tracked)
	testing.expect_value(t, merr, abi.Error.None)

	static_vals := [1]abi.Abi_Value{abi.Val_Tuple{fields = []abi.Abi_Value{
		abi.Val_Address{value = addr_bytes(0x20)},
		abi.Val_Uint{value = types.u256_from_u64(11)},
		abi.Val_Uint{value = types.u256_from_u64(12)},
	}}}
	static_data := encode_named_values(t, DEC_STATIC_TUPLE_NAMES[:], static_vals[:])
	defer delete(static_data)
	_, serr := Dec_static_tuple_decode_result(static_data, tracked)
	testing.expect_value(t, serr, abi.Error.None)

	empty_data := []u8{1, 2, 3, 4, 5}
	_, eerr := Dec_empty_decode_result(empty_data, tracked)
	testing.expect_value(t, eerr, abi.Error.None)

	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_decode_dynamic_allocations_and_destroy :: proc(t: ^testing.T) {
	text_data := encode_named_values(
		t,
		[]string{"string"},
		[]abi.Abi_Value{abi.Val_String{value = "hello"}},
	)
	defer delete(text_data)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	text, terr := Dec_text_decode_result(text_data, tracked)
	testing.expect_value(t, terr, abi.Error.None)
	testing.expect_value(t, text, "hello")
	dec_abigen_destroy_2(&text, tracked)
	testing.expect_value(t, track.total_allocation_count, i64(1))
	testing.expect_value(t, track.total_memory_allocated, i64(5))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)

	empty_text_data := encode_named_values(
		t,
		[]string{"string"},
		[]abi.Abi_Value{abi.Val_String{value = ""}},
	)
	defer delete(empty_text_data)
	track2: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track2, context.allocator)
	defer mem.tracking_allocator_destroy(&track2)
	tracked2 := mem.tracking_allocator(&track2)
	empty_text, eerr := Dec_text_decode_result(empty_text_data, tracked2)
	testing.expect_value(t, eerr, abi.Error.None)
	testing.expect_value(t, empty_text, "")
	testing.expect_value(t, track2.total_allocation_count, i64(0))
	testing.expect_value(t, track2.current_memory_allocated, i64(0))

	rec_fields_0 := []abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(1)}, abi.Val_String{value = "abc"}}
	rec_fields_1 := []abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(2)}, abi.Val_String{value = ""}}
	rec_items := []abi.Abi_Value{
		abi.Val_Tuple{fields = rec_fields_0},
		abi.Val_Tuple{fields = rec_fields_1},
	}
	rec_data := encode_named_values(
		t,
		DEC_RECORDS_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = rec_items}},
	)
	defer delete(rec_data)
	rec_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&rec_track, context.allocator)
	defer mem.tracking_allocator_destroy(&rec_track)
	rec_tracked := mem.tracking_allocator(&rec_track)
	recs, rerr := Dec_records_decode_result(rec_data, rec_tracked)
	testing.expect_value(t, rerr, abi.Error.None)
	testing.expect_value(t, len(recs), 2)
	dec_abigen_destroy_4(&recs, rec_tracked)
	testing.expect_value(t, rec_track.total_allocation_count, i64(2))
	testing.expect_value(
		t,
		rec_track.total_memory_allocated,
		i64(2 * size_of(Dec_Records_Result_0_Tuple) + 3),
	)
	testing.expect_value(t, rec_track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(rec_track.allocation_map), 0)

	ab := [2]u8{'a', 'b'}
	grid_v0 := []abi.Abi_Value{
		abi.Val_Bytes{data = ab[:]},
		abi.Val_Bytes{data = nil},
	}
	grid_rows := []abi.Abi_Value{
		abi.Val_Array{items = grid_v0},
		abi.Val_Array{items = nil},
	}
	grid_data := encode_named_values(
		t,
		DEC_GRID_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = grid_rows}},
	)
	defer delete(grid_data)
	grid_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&grid_track, context.allocator)
	defer mem.tracking_allocator_destroy(&grid_track)
	grid_tracked := mem.tracking_allocator(&grid_track)
	grid, gerr := Dec_grid_decode_result(grid_data, grid_tracked)
	testing.expect_value(t, gerr, abi.Error.None)
	dec_abigen_destroy_17(&grid, grid_tracked)
	testing.expect_value(t, grid_track.total_allocation_count, i64(3))
	testing.expect_value(
		t,
		grid_track.total_memory_allocated,
		i64(2 * size_of([][]u8) + 2 * size_of([]u8) + 2),
	)
	testing.expect_value(t, grid_track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(grid_track.allocation_map), 0)

	data_pair := []u8{'x', 'y'}
	owners_pair := [1]types.Address{addr_bytes(0x40)}
	inner0 := []abi.Abi_Value{
		abi.Val_Bytes{data = data_pair},
		abi.Val_Array{items = []abi.Abi_Value{abi.Val_Address{value = owners_pair[0]}}},
	}
	inner1 := []abi.Abi_Value{abi.Val_Bytes{data = nil}, abi.Val_Array{items = nil}}
	pairs := []abi.Abi_Value{
		abi.Val_Tuple{fields = []abi.Abi_Value{
			abi.Val_Uint{value = types.u256_from_u64(3)},
			abi.Val_Tuple{fields = inner0},
		}},
		abi.Val_Tuple{fields = []abi.Abi_Value{
			abi.Val_Uint{value = types.u256_from_u64(4)},
			abi.Val_Tuple{fields = inner1},
		}},
	}
	nested_data := encode_named_values(
		t,
		DEC_NESTED_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = pairs}},
	)
	defer delete(nested_data)
	nested_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&nested_track, context.allocator)
	defer mem.tracking_allocator_destroy(&nested_track)
	nested_tracked := mem.tracking_allocator(&nested_track)
	nested, nerr := Dec_nested_decode_result(nested_data, nested_tracked)
	testing.expect_value(t, nerr, abi.Error.None)
	dec_abigen_destroy_15(&nested, nested_tracked)
	testing.expect_value(t, nested_track.total_allocation_count, i64(2))
	testing.expect_value(
		t,
		nested_track.total_memory_allocated,
		i64(2 + size_of(types.Address)),
	)
	testing.expect_value(t, nested_track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(nested_track.allocation_map), 0)
}

@(test)
test_decode_validation_failure_cleans_up :: proc(t: ^testing.T) {
	ab := [2]u8{'a', 'b'}
	rows := []abi.Abi_Value{
		abi.Val_Array{items = []abi.Abi_Value{
			abi.Val_Bytes{data = ab[:]},
			abi.Val_Bytes{data = ab[:]},
		}},
		abi.Val_Array{items = []abi.Abi_Value{abi.Val_Bytes{data = ab[:]}}},
	}
	grid_data := encode_named_values(
		t,
		DEC_GRID_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = rows}},
	)
	defer delete(grid_data)
	grid_bad := make([]u8, len(grid_data))
	defer delete(grid_bad)
	copy(grid_bad, grid_data)
	grid_bad[len(grid_bad) - 1] = 0xff
	grid_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&grid_track, context.allocator)
	defer mem.tracking_allocator_destroy(&grid_track)
	grid_tracked := mem.tracking_allocator(&grid_track)
	_, gerr := Dec_grid_decode_result(grid_bad, grid_tracked)
	testing.expect_value(t, gerr, abi.Error.Invalid_Padding)
	testing.expect_value(t, grid_track.total_allocation_count, i64(5))
	testing.expect_value(t, grid_track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(grid_track.allocation_map), 0)
	testing.expect_value(t, len(grid_track.bad_free_array), 0)

	rec_fields_0 := []abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(1)}, abi.Val_String{value = "abc"}}
	rec_fields_1 := []abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(2)}, abi.Val_String{value = "de"}}
	rec_items := []abi.Abi_Value{
		abi.Val_Tuple{fields = rec_fields_0},
		abi.Val_Tuple{fields = rec_fields_1},
	}
	rec_data := encode_named_values(
		t,
		DEC_RECORDS_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = rec_items}},
	)
	defer delete(rec_data)
	rec_bad := make([]u8, len(rec_data))
	defer delete(rec_bad)
	copy(rec_bad, rec_data)
	rec_bad[len(rec_bad) - 1] = 0xff
	rec_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&rec_track, context.allocator)
	defer mem.tracking_allocator_destroy(&rec_track)
	rec_tracked := mem.tracking_allocator(&rec_track)
	_, rerr := Dec_records_decode_result(rec_bad, rec_tracked)
	testing.expect_value(t, rerr, abi.Error.Invalid_Padding)
	testing.expect_value(t, rec_track.total_allocation_count, i64(2))
	testing.expect_value(t, rec_track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(rec_track.allocation_map), 0)
	testing.expect_value(t, len(rec_track.bad_free_array), 0)
}

@(test)
test_decode_allocation_failure_steps :: proc(t: ^testing.T) {
	// text: one allocation.
	text_data := encode_named_values(
		t,
		[]string{"string"},
		[]abi.Abi_Value{abi.Val_String{value = "hello"}},
	)
	defer delete(text_data)
	if !check_fail_step(t, .Text, text_data, 1, "text") {
		return
	}

	// records: slice + two strings.
	rec_fields_0 := []abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(1)}, abi.Val_String{value = "abc"}}
	rec_fields_1 := []abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(2)}, abi.Val_String{value = "de"}}
	rec_items := []abi.Abi_Value{
		abi.Val_Tuple{fields = rec_fields_0},
		abi.Val_Tuple{fields = rec_fields_1},
	}
	rec_data := encode_named_values(
		t,
		DEC_RECORDS_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = rec_items}},
	)
	defer delete(rec_data)
	for step in 1 ..= 3 {
		if !check_fail_step(t, .Records, rec_data, step, "records") {
			return
		}
	}

	// grid: outer slice, row slice, bytes payload.
	ab := [2]u8{'a', 'b'}
	grid_rows := []abi.Abi_Value{
		abi.Val_Array{items = []abi.Abi_Value{
			abi.Val_Bytes{data = ab[:]},
		}},
	}
	grid_data := encode_named_values(
		t,
		DEC_GRID_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = grid_rows}},
	)
	defer delete(grid_data)
	for step in 1 ..= 3 {
		if !check_fail_step(t, .Grid, grid_data, step, "grid") {
			return
		}
	}

	// nested fixed array: data payload, owners slice.
	data_pair := []u8{'x', 'y'}
	inner0 := []abi.Abi_Value{
		abi.Val_Bytes{data = data_pair},
		abi.Val_Array{items = []abi.Abi_Value{abi.Val_Address{value = addr_bytes(0x50)}}},
	}
	inner1 := []abi.Abi_Value{abi.Val_Bytes{data = nil}, abi.Val_Array{items = nil}}
	pairs := []abi.Abi_Value{
		abi.Val_Tuple{fields = []abi.Abi_Value{abi.Val_Uint{}, abi.Val_Tuple{fields = inner0}}},
		abi.Val_Tuple{fields = []abi.Abi_Value{abi.Val_Uint{}, abi.Val_Tuple{fields = inner1}}},
	}
	nested_data := encode_named_values(
		t,
		DEC_NESTED_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = pairs}},
	)
	defer delete(nested_data)
	for step in 1 ..= 2 {
		if !check_fail_step(t, .Nested, nested_data, step, "nested") {
			return
		}
	}

	// strings: slice plus two strings.
	string_items := []abi.Abi_Value{
		abi.Val_String{value = "abc"},
		abi.Val_String{value = "de"},
	}
	strings_data := encode_named_values(
		t,
		DEC_STRINGS_NAMES[:],
		[]abi.Abi_Value{abi.Val_Array{items = string_items}},
	)
	defer delete(strings_data)
	for step in 1 ..= 3 {
		if !check_fail_step(t, .Strings, strings_data, step, "strings") {
			return
		}
	}
}
