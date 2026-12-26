package staticgen

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
STR_BYTES_SIG :: "strBytes(string,bytes)"

@(private)
STRINGS_SIG :: "strings(string[])"

@(private)
BYTES_GRID_SIG :: "bytesGrid(bytes[][])"

@(private)
UINTS_SIG :: "uints(uint16[])"

@(private)
rand_len :: proc(rng: ^u64) -> int {
	return int(next_u64(rng) % 71)
}

@(private)
rand_byte_slice :: proc(rng: ^u64, allocator: mem.Allocator) -> []u8 {
	n := rand_len(rng)
	out := make([]u8, n, allocator)
	for i in 0 ..< n {
		out[i] = u8(next_u64(rng) & 0xff)
	}
	return out
}

@(private)
rand_string_value :: proc(rng: ^u64, allocator: mem.Allocator) -> string {
	return transmute(string)rand_byte_slice(rng, allocator)
}

@(private)
fill_pattern :: proc(dst: []u8, seed: int) {
	for i in 0 ..< len(dst) {
		dst[i] = u8((seed + i * 7) & 0xff)
	}
}

@(private)
compare_and_free :: proc(
	t: ^testing.T,
	label: string,
	sig: string,
	type_arr: []abi.Abi_Type,
	vals: []abi.Abi_Value,
	got: []u8,
	gerr: abi.Error,
) -> bool {
	want, werr := abi.encode_call(sig, type_arr, vals, context.allocator)
	defer if len(got) > 0 {
		delete(got)
	}
	defer if len(want) > 0 {
		delete(want)
	}
	if !testing.expect_value(t, gerr, werr) {
		return false
	}
	if gerr != .None {
		return true
	}
	if !testing.expect(t, same_bytes(got, want), label) {
		return false
	}
	return true
}

@(test)
test_dyn_str_bytes :: proc(t: ^testing.T) {
	names := [2]string{"string", "bytes"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	arena_buf := make([]u8, 4 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)

	edge_lens := [?]int{0, 1, 31, 32, 33, 63, 64, 65, 70}
	for ls in edge_lens {
		for lb in edge_lens {
			sb := make([]u8, ls, arena_alloc)
			bb := make([]u8, lb, arena_alloc)
			fill_pattern(sb, ls)
			fill_pattern(bb, lb)
			s := transmute(string)sb
			if !compare_and_free(
				t,
				"str_bytes edge",
				STR_BYTES_SIG,
				type_arr,
				[]abi.Abi_Value{abi.Val_String{value = s}, abi.Val_Bytes{data = bb}},
				Dyn_str_bytes_encode(s, bb),
			) {
				return
			}
			mem.arena_free_all(&arena)
		}
	}

	rng: u64 = 0x1020_3040_5060_7080
	for _ in 0 ..< 1000 {
		s := rand_string_value(&rng, arena_alloc)
		b := rand_byte_slice(&rng, arena_alloc)
		got, gerr := Dyn_str_bytes_encode(s, b)
		if !compare_and_free(
			t,
			"str_bytes random",
			STR_BYTES_SIG,
			type_arr,
			[]abi.Abi_Value{abi.Val_String{value = s}, abi.Val_Bytes{data = b}},
			got,
			gerr,
		) {
			return
		}
		mem.arena_free_all(&arena)
	}
}

@(test)
test_dyn_uints :: proc(t: ^testing.T) {
	names := [1]string{"uint16[]"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	arena_buf := make([]u8, 2 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)

	if !compare_and_free(
		t,
		"uints empty",
		UINTS_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = nil}},
		Dyn_uints_encode(nil),
	) {
		return
	}

	edge := [?]types.U256{
		{},
		types.u256_from_u64(1),
		mask_u256(max_u256(), 16),
	}
	labels := [?]string{"uints zero", "uints one", "uints max"}
	for value, idx in edge {
		got, gerr := Dyn_uints_encode([]types.U256{value})
		vals := []abi.Abi_Value{abi.Val_Array{items = []abi.Abi_Value{abi.Val_Uint{value = value}}}}
		if !compare_and_free(t, labels[idx], UINTS_SIG, type_arr, vals, got, gerr) {
			return
		}
	}

	rng: u64 = 0x2132_4365_4768_798a
	for _ in 0 ..< 1000 {
		n := rand_len(&rng)
		values := make([]types.U256, n, arena_alloc)
		items := make([]abi.Abi_Value, n, arena_alloc)
		for i in 0 ..< n {
			values[i] = mask_u256(random_u256(&rng), 16)
			items[i] = abi.Val_Uint{value = values[i]}
		}
		got, gerr := Dyn_uints_encode(values)
		if !compare_and_free(
			t,
			"uints random",
			UINTS_SIG,
			type_arr,
			[]abi.Abi_Value{abi.Val_Array{items = items}},
			got,
			gerr,
		) {
			return
		}
		mem.arena_free_all(&arena)
	}

	bad := [3]types.U256{
		mask_u256(max_u256(), 16),
		u256_pow2(16),
		types.u256_from_u64(2),
	}
	bad_items := [3]abi.Abi_Value{
		abi.Val_Uint{value = bad[0]},
		abi.Val_Uint{value = bad[1]},
		abi.Val_Uint{value = bad[2]},
	}
	got, gerr := Dyn_uints_encode(bad[:])
	if !compare_and_free(
		t,
		"uints over",
		UINTS_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = bad_items[:]}},
		got,
		gerr,
	) {
		return
	}
	testing.expect_value(t, gerr, abi.Error.Out_Of_Range)
}

@(test)
test_dyn_strings :: proc(t: ^testing.T) {
	names := [1]string{"string[]"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	arena_buf := make([]u8, 4 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)

	if !compare_and_free(
		t,
		"strings empty list",
		STRINGS_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = nil}},
		Dyn_strings_encode(nil),
	) {
		return
	}
	edge := []string{"", "a", "01234567890123456789012345678901234"}
	edge_vals := make([]abi.Abi_Value, len(edge), arena_alloc)
	for i in 0 ..< len(edge) {
		edge_vals[i] = abi.Val_String{value = edge[i]}
	}
	got_edge, gerr_edge := Dyn_strings_encode(edge)
	if !compare_and_free(
		t,
		"strings edge",
		STRINGS_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = edge_vals}},
		got_edge,
		gerr_edge,
	) {
		return
	}
	mem.arena_free_all(&arena)

	rng: u64 = 0x3243_5465_7687_98a9
	for _ in 0 ..< 1000 {
		n := rand_len(&rng)
		items := make([]string, n, arena_alloc)
		abi_items := make([]abi.Abi_Value, n, arena_alloc)
		for i in 0 ..< n {
			items[i] = rand_string_value(&rng, arena_alloc)
			abi_items[i] = abi.Val_String{value = items[i]}
		}
		got, gerr := Dyn_strings_encode(items)
		if !compare_and_free(
			t,
			"strings random",
			STRINGS_SIG,
			type_arr,
			[]abi.Abi_Value{abi.Val_Array{items = abi_items}},
			got,
			gerr,
		) {
			return
		}
		mem.arena_free_all(&arena)
	}
}

@(test)
test_dyn_bytes_grid :: proc(t: ^testing.T) {
	names := [1]string{"bytes[][]"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	arena_buf := make([]u8, 4 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)

	if !compare_and_free(
		t,
		"grid empty",
		BYTES_GRID_SIG,
		type_arr,
		[]abi.Abi_Value{abi.Val_Array{items = nil}},
		Dyn_bytes_grid_encode(nil),
	) {
		return
	}

	rng: u64 = 0x4354_6576_8798_a9ba
	for _ in 0 ..< 1000 {
		n := rand_len(&rng)
		rows := make([][][]u8, n, arena_alloc)
		row_vals := make([]abi.Abi_Value, n, arena_alloc)
		for i in 0 ..< n {
			m := rand_len(&rng)
			row := make([][]u8, m, arena_alloc)
			cell_vals := make([]abi.Abi_Value, m, arena_alloc)
			for j in 0 ..< m {
				cell := rand_byte_slice(&rng, arena_alloc)
				row[j] = cell
				cell_vals[j] = abi.Val_Bytes{data = cell}
			}
			rows[i] = row
			row_vals[i] = abi.Val_Array{items = cell_vals}
		}
		got, gerr := Dyn_bytes_grid_encode(rows)
		if !compare_and_free(
			t,
			"grid random",
			BYTES_GRID_SIG,
			type_arr,
			[]abi.Abi_Value{abi.Val_Array{items = row_vals}},
			got,
			gerr,
		) {
			return
		}
		mem.arena_free_all(&arena)
	}
}
