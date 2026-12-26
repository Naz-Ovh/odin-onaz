package staticgen

import "base:runtime"
import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
RECORDS_SIG :: "records((uint256,string)[])"

@(private)
NESTED_FIXED_SIG :: "nestedFixed((uint256,(bytes,address[]))[2])"

@(private)
Dyn_Fail_State :: struct {
	backing:  runtime.Allocator,
	attempts: int,
}

@(private)
dyn_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Dyn_Fail_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.attempts += 1
		return nil, .Out_Of_Memory
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
make_nested_pair :: proc(
	rng: ^u64,
	allocator: mem.Allocator,
) -> (Dyn_Nested_Fixed_Pairs_Tuple, abi.Abi_Value) {
	id := random_u256(rng)
	data := rand_byte_slice(rng, allocator)
	owner_count := rand_len(rng)
	owners := make([]types.Address, owner_count, allocator)
	owner_items := make([]abi.Abi_Value, owner_count, allocator)
	for i in 0 ..< owner_count {
		fill_random_bytes(rng, owners[i][:])
		owner_items[i] = abi.Val_Address{value = owners[i]}
	}
	pair := Dyn_Nested_Fixed_Pairs_Tuple{
		id = id,
		inner = Dyn_Nested_Fixed_Pairs_Inner_Tuple{data = data, owners = owners},
	}
	inner_fields := make([]abi.Abi_Value, 2, allocator)
	inner_fields[0] = abi.Val_Bytes{data = data}
	inner_fields[1] = abi.Val_Array{items = owner_items}
	outer_fields := make([]abi.Abi_Value, 2, allocator)
	outer_fields[0] = abi.Val_Uint{value = id}
	outer_fields[1] = abi.Val_Tuple{fields = inner_fields}
	return pair, abi.Val_Tuple{fields = outer_fields}
}

@(test)
test_dyn_records :: proc(t: ^testing.T) {
	names := [1]string{"(uint256,string)[]"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	arena_buf := make([]u8, 4 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)

	if !compare_and_free(
		t,
		"records empty",
		RECORDS_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = nil}},
		Dyn_records_encode(nil),
	) {
		return
	}
	edge := []Dyn_Records_Entries_Tuple{
		{},
		{id = types.u256_from_u64(7), note = ""},
		{id = types.u256_from_u64(9), note = "01234567890123456789012345678901234567890"},
	}
	edge_vals := make([]abi.Abi_Value, len(edge), arena_alloc)
	for i in 0 ..< len(edge) {
		fields := make([]abi.Abi_Value, 2, arena_alloc)
		fields[0] = abi.Val_Uint{value = edge[i].id}
		fields[1] = abi.Val_String{value = edge[i].note}
		edge_vals[i] = abi.Val_Tuple{fields = fields}
	}
	got_edge, gerr_edge := Dyn_records_encode(edge)
	if !compare_and_free(
		t,
		"records edge",
		RECORDS_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = edge_vals}},
		got_edge,
		gerr_edge,
	) {
		return
	}
	mem.arena_free_all(&arena)

	rng: u64 = 0x5465_7687_98a9_bacb
	for _ in 0 ..< 1000 {
		n := rand_len(&rng)
		entries := make([]Dyn_Records_Entries_Tuple, n, arena_alloc)
		items := make([]abi.Abi_Value, n, arena_alloc)
		for i in 0 ..< n {
			entries[i].id = random_u256(&rng)
			entries[i].note = rand_string_value(&rng, arena_alloc)
			fields := make([]abi.Abi_Value, 2, arena_alloc)
			fields[0] = abi.Val_Uint{value = entries[i].id}
			fields[1] = abi.Val_String{value = entries[i].note}
			items[i] = abi.Val_Tuple{fields = fields}
		}
		got, gerr := Dyn_records_encode(entries)
		if !compare_and_free(
			t,
			"records random",
			RECORDS_SIG,
			type_arr,
			[]abi.Abi_Value{abi.Val_Array{items = items}},
			got,
			gerr,
		) {
			return
		}
		mem.arena_free_all(&arena)
	}
}

@(test)
test_dyn_nested_fixed :: proc(t: ^testing.T) {
	names := [1]string{"(uint256,(bytes,address[]))[2]"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	arena_buf := make([]u8, 2 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)

	zero_pairs: [2]Dyn_Nested_Fixed_Pairs_Tuple
	zero_items := make([]abi.Abi_Value, 2, arena_alloc)
	for i in 0 ..< 2 {
		fields := make([]abi.Abi_Value, 2, arena_alloc)
		fields[0] = abi.Val_Uint{}
		inner_fields := make([]abi.Abi_Value, 2, arena_alloc)
		inner_fields[0] = abi.Val_Bytes{}
		inner_fields[1] = abi.Val_Array{}
		fields[1] = abi.Val_Tuple{fields = inner_fields}
		zero_items[i] = abi.Val_Tuple{fields = fields}
	}
	got_zero, gerr_zero := Dyn_nested_fixed_encode(zero_pairs)
	if !compare_and_free(
		t,
		"nested fixed zero",
		NESTED_FIXED_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = zero_items}},
		got_zero,
		gerr_zero,
	) {
		return
	}
	mem.arena_free_all(&arena)

	rng: u64 = 0x6576_8798_a9ba_cbdc
	for _ in 0 ..< 1000 {
		pairs: [2]Dyn_Nested_Fixed_Pairs_Tuple
		top_items := make([]abi.Abi_Value, 2, arena_alloc)
		for i in 0 ..< 2 {
			pairs[i], top_items[i] = make_nested_pair(&rng, arena_alloc)
		}
		got, gerr := Dyn_nested_fixed_encode(pairs)
		if !compare_and_free(
			t,
			"nested fixed random",
			NESTED_FIXED_SIG,
			type_arr,
			[]abi.Abi_Value{abi.Val_Array{items = top_items}},
			got,
			gerr,
		) {
			return
		}
		mem.arena_free_all(&arena)
	}
}

@(test)
test_dyn_one_allocation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	buf := [2]u8{1, 2}
	out, err := Dyn_str_bytes_encode("abc", buf[:], tracked)
	testing.expect_value(t, err, abi.Error.None)
	testing.expect_value(t, len(out), 196)
	if len(out) > 0 {
		delete(out, tracked)
	}
	testing.expect_value(t, track.total_allocation_count, i64(1))
	testing.expect_value(t, track.total_memory_allocated, i64(196))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(196))

	entries := [1]Dyn_Records_Entries_Tuple{{id = types.u256_from_u64(7), note = "hi"}}
	out2, err2 := Dyn_records_encode(entries[:], tracked)
	testing.expect_value(t, err2, abi.Error.None)
	testing.expect_value(t, len(out2), 228)
	if len(out2) > 0 {
		delete(out2, tracked)
	}
	testing.expect_value(t, track.total_allocation_count, i64(2))
	testing.expect_value(t, track.total_memory_allocated, i64(196 + 228))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(228))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_dyn_allocation_failure :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Dyn_Fail_State{backing = mem.tracking_allocator(&track)}
	fail_alloc := runtime.Allocator{procedure = dyn_fail_alloc_proc, data = &state}
	buf := [2]u8{3, 4}
	out, err := Dyn_str_bytes_encode("abc", buf[:], fail_alloc)
	testing.expect_value(t, err, abi.Error.Alloc_Failed)
	testing.expect_value(t, len(out), 0)
	testing.expect_value(t, state.attempts, 1)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
