package staticgen

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
CLASH_SIG :: "f(uint96,address,bool,bytes4,uint8[2],int64[3],bytes32,uint256,uint256,uint256)"

@(private)
CLASH_DYN_SIG :: "g(string,bytes[],uint8,bytes,address[],uint256)"

@(private)
check_clash_equal :: proc(
	t: ^testing.T,
	label: string,
	w: types.U256,
	out: types.Address,
	oerr: bool,
	werr: [4]u8,
	derr: [2]types.U256,
	i0: [3]types.I256,
	fb: [32]u8,
	a: types.U256,
	b: types.U256,
	c: types.U256,
	type_arr: []abi.Abi_Type,
) -> bool {
	got, gerr := f_encode(w, out, oerr, werr, derr, i0, fb, a, b, c)
	defer maybe_free(got)

	derr_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		derr_vals[i] = abi.Val_Uint{value = derr[i]}
	}
	i0_vals: [3]abi.Abi_Value
	for i in 0 ..< 3 {
		i0_vals[i] = abi.Val_Int{value = i0[i]}
	}
	vals := [10]abi.Abi_Value{
		abi.Val_Uint{value = w},
		abi.Val_Address{value = out},
		abi.Val_Bool{value = oerr},
		fixed_value(werr),
		abi.Val_Array{items = derr_vals[:]},
		abi.Val_Array{items = i0_vals[:]},
		fixed_value(fb),
		abi.Val_Uint{value = a},
		abi.Val_Uint{value = b},
		abi.Val_Uint{value = c},
	}
	want, werr2 := abi.encode_call(CLASH_SIG, type_arr, vals[:])
	defer maybe_free(want)
	if !testing.expect_value(t, gerr, werr2) {
		return false
	}
	if !testing.expect(t, same_bytes(got, want), label) {
		return false
	}
	return true
}

@(test)
test_clash_parameter_names_encode :: proc(t: ^testing.T) {
	names := [10]string{
		"uint96", "address", "bool", "bytes4", "uint8[2]",
		"int64[3]", "bytes32", "uint256", "uint256", "uint256",
	}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)

	zero_addr: types.Address
	zero4: [4]u8
	zero2: [2]types.U256
	zero3: [3]types.I256
	zero32: [32]u8
	if !check_clash_equal(
		t, "zero", {}, zero_addr, false, zero4, zero2, zero3, zero32, {}, {}, {}, type_arr,
	) {
		return
	}

	max_u := max_u256()
	out_max: types.Address
	for i in 0 ..< len(out_max) {
		out_max[i] = 0xff
	}
	werr_max: [4]u8
	for i in 0 ..< len(werr_max) {
		werr_max[i] = 0xff
	}
	derr_max := [2]types.U256{mask_u256(max_u, 8), mask_u256(max_u, 8)}
	i0_max := [3]types.I256{
		int_max_for_bits(64),
		int_min_for_bits(64),
		types.i256_from_i64(-1),
	}
	fb_max: [32]u8
	for i in 0 ..< len(fb_max) {
		fb_max[i] = 0xff
	}
	if !check_clash_equal(
		t, "max", mask_u256(max_u, 96), out_max, true, werr_max, derr_max, i0_max,
		fb_max, max_u, max_u, max_u, type_arr,
	) {
		return
	}

	rng: u64 = 0xabcd_ef01_2345_6789
	for _ in 0 ..< 1000 {
		w := mask_u256(random_u256(&rng), 96)
		out: types.Address
		fill_random_bytes(&rng, out[:])
		oerr := (next_u64(&rng) & 1) == 1
		werr: [4]u8
		fill_random_bytes(&rng, werr[:])
		derr := [2]types.U256{
			mask_u256(random_u256(&rng), 8),
			mask_u256(random_u256(&rng), 8),
		}
		i0 := [3]types.I256{
			random_i256(&rng, 64),
			random_i256(&rng, 64),
			random_i256(&rng, 64),
		}
		fb: [32]u8
		fill_random_bytes(&rng, fb[:])
		a := random_u256(&rng)
		b := random_u256(&rng)
		c := random_u256(&rng)
		if !check_clash_equal(
			t, "random", w, out, oerr, werr, derr, i0, fb, a, b, c, type_arr,
		) {
			return
		}
	}
}

@(test)
test_clash_dynamic_parameter_names_encode :: proc(t: ^testing.T) {
	names := [6]string{"string", "bytes[]", "uint8", "bytes", "address[]", "uint256"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	arena_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)

	rng: u64 = 0x7788_99aa_bbcc_ddee
	for _ in 0 ..< 1000 {
		s := rand_string_value(&rng, arena_alloc)
		value_count := rand_len(&rng)
		value_slices := make([][]u8, value_count, arena_alloc)
		value_items := make([]abi.Abi_Value, value_count, arena_alloc)
		for i in 0 ..< value_count {
			value_slices[i] = rand_byte_slice(&rng, arena_alloc)
			value_items[i] = abi.Val_Bytes{data = value_slices[i]}
		}
		total := mask_u256(random_u256(&rng), 8)
		base := rand_byte_slice(&rng, arena_alloc)
		addr_count := rand_len(&rng)
		addrs := make([]types.Address, addr_count, arena_alloc)
		addr_items := make([]abi.Abi_Value, addr_count, arena_alloc)
		for i in 0 ..< addr_count {
			fill_random_bytes(&rng, addrs[i][:])
			addr_items[i] = abi.Val_Address{value = addrs[i]}
		}
		next_val := random_u256(&rng)
		got, gerr := g_encode(s, value_slices, total, base, addrs, next_val)
		vals := [6]abi.Abi_Value{
			abi.Val_String{value = s},
			abi.Val_Array{items = value_items},
			abi.Val_Uint{value = total},
			abi.Val_Bytes{data = base},
			abi.Val_Array{items = addr_items},
			abi.Val_Uint{value = next_val},
		}
		if !compare_and_free(
			t, "clash dynamic", CLASH_DYN_SIG, type_arr, vals[:], got, gerr,
		) {
			return
		}
		mem.arena_free_all(&arena)
	}
}
