package staticgen

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
WIDTHS_SIG :: "widths(uint8,uint16,uint32,uint64,uint96,uint128,uint160,uint192,uint224,uint256,int8,int16,int32,int64,int96,int128,int160,int192,int224,int256)"

@(private)
ATOMS_SIG :: "atoms(address,bool,bytes1,bytes4,bytes20,bytes31,bytes32)"

@(private)
width_bits :: proc() -> [10]int {
	return [10]int{8, 16, 32, 64, 96, 128, 160, 192, 224, 256}
}

@(private)
width_names :: proc() -> [20]string {
	return [20]string{
		"uint8", "uint16", "uint32", "uint64", "uint96",
		"uint128", "uint160", "uint192", "uint224", "uint256",
		"int8", "int16", "int32", "int64", "int96",
		"int128", "int160", "int192", "int224", "int256",
	}
}

@(private)
parse_types :: proc(t: ^testing.T, names: []string) -> []abi.Abi_Type {
	out := make([]abi.Abi_Type, len(names))
	for i in 0 ..< len(names) {
		parsed, err := abi.parse_type(names[i])
		testing.expect_value(t, err, abi.Error.None)
		out[i] = parsed
	}
	return out
}

@(private)
destroy_types :: proc(ts: []abi.Abi_Type) {
	for i in 0 ..< len(ts) {
		abi.type_destroy(&ts[i])
	}
	if len(ts) > 0 {
		delete(ts)
	}
}

@(private)
same_bytes :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
addr_bytes :: proc(seed: u8) -> types.Address {
	out: types.Address
	for i in 0 ..< len(out) {
		out[i] = seed + u8(i)
	}
	return out
}

@(private)
next_u64 :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

@(private)
random_u256 :: proc(state: ^u64) -> types.U256 {
	return types.U256{limbs = {
		next_u64(state),
		next_u64(state),
		next_u64(state),
		next_u64(state),
	}}
}

@(private)
mask_u256 :: proc(v: types.U256, bits: int) -> types.U256 {
	if bits >= 256 {
		return v
	}
	if bits <= 0 {
		return {}
	}
	out := v
	full := bits / 64
	rem := bits % 64
	for i in 0 ..< 4 {
		if i < full {
			continue
		}
		if i == full && rem != 0 {
			out.limbs[i] &= (u64(1) << uint(rem)) - 1
		} else {
			out.limbs[i] = 0
		}
	}
	return out
}

@(private)
random_i256 :: proc(state: ^u64, bits: int) -> types.I256 {
	out := mask_u256(random_u256(state), bits)
	if bits >= 256 {
		return types.I256{limbs = out.limbs}
	}
	sign := (out.limbs[(bits - 1) / 64] >> uint((bits - 1) % 64)) & 1
	if sign == 0 {
		return types.I256{limbs = out.limbs}
	}
	full := bits / 64
	rem := bits % 64
	if rem != 0 {
		out.limbs[full] |= ~((u64(1) << uint(rem)) - 1)
		for i in full + 1 ..< 4 {
			out.limbs[i] = ~u64(0)
		}
	} else {
		for i in full ..< 4 {
			out.limbs[i] = ~u64(0)
		}
	}
	return types.I256{limbs = out.limbs}
}

@(private)
u256_pow2 :: proc(bit: int) -> types.U256 {
	out: types.U256
	out.limbs[bit / 64] = u64(1) << uint(bit % 64)
	return out
}

@(private)
int_max_for_bits :: proc(bits: int) -> types.I256 {
	ones := types.U256{limbs = {~u64(0), ~u64(0), ~u64(0), ~u64(0)}}
	return types.I256{limbs = mask_u256(ones, bits - 1).limbs}
}

@(private)
int_min_for_bits :: proc(bits: int) -> types.I256 {
	return types.I256{limbs = types.u256_neg_wrapping(u256_pow2(bits - 1)).limbs}
}

@(private)
widths_call :: proc(u: [10]types.U256, iv: [10]types.I256, allocator := context.allocator) -> ([]u8, abi.Error) {
	return Static_widths_encode(
		u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9],
		iv[0], iv[1], iv[2], iv[3], iv[4], iv[5], iv[6], iv[7], iv[8], iv[9],
		allocator,
	)
}

@(private)
check_widths_equal :: proc(
	t: ^testing.T,
	label: string,
	u: [10]types.U256,
	iv: [10]types.I256,
	type_arr: []abi.Abi_Type,
) -> bool {
	vals: [20]abi.Abi_Value
	for k in 0 ..< 10 {
		vals[k] = abi.Val_Uint{value = u[k]}
		vals[10 + k] = abi.Val_Int{value = iv[k]}
	}
	got, gerr := widths_call(u, iv)
	defer if len(got) > 0 {
		delete(got)
	}
	want, werr := abi.encode_call(WIDTHS_SIG, type_arr, vals[:])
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

@(private)
check_widths_error :: proc(
	t: ^testing.T,
	label: string,
	u: [10]types.U256,
	iv: [10]types.I256,
	type_arr: []abi.Abi_Type,
) -> bool {
	vals: [20]abi.Abi_Value
	for k in 0 ..< 10 {
		vals[k] = abi.Val_Uint{value = u[k]}
		vals[10 + k] = abi.Val_Int{value = iv[k]}
	}
	got, gerr := widths_call(u, iv)
	defer if len(got) > 0 {
		delete(got)
	}
	want, werr := abi.encode_call(WIDTHS_SIG, type_arr, vals[:])
	defer if len(want) > 0 {
		delete(want)
	}
	if !testing.expect_value(t, gerr, werr) {
		return false
	}
	if !testing.expect_value(t, gerr, abi.Error.Out_Of_Range) {
		return false
	}
	if !testing.expect(t, len(got) == 0 && len(want) == 0, label) {
		return false
	}
	return true
}

@(test)
test_static_one_allocation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	out, err := Static_transfer_encode(addr_bytes(0x10), types.u256_from_u64(1234), tracked)
	testing.expect_value(t, err, abi.Error.None)
	testing.expect_value(t, len(out), 68)
	if len(out) > 0 {
		delete(out, tracked)
	}
	testing.expect_value(t, track.total_allocation_count, i64(1))
	testing.expect_value(t, track.total_memory_allocated, i64(68))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(68))

	order: Static_Static_Tuple_Order_Tuple
	order.maker = addr_bytes(0x30)
	order.amount = types.u256_from_u64(77)
	order.code = [4]u8{1, 2, 3, 4}
	order.pair = [2]types.U256{types.u256_from_u64(5), types.u256_from_u64(6)}
	order.meta = Static_Static_Tuple_Order_Meta_Tuple{flag = true, delta = types.i256_from_i64(-3)}
	out2, err2 := Static_static_tuple_encode(order, types.u256_from_u64(8), tracked)
	testing.expect_value(t, err2, abi.Error.None)
	testing.expect_value(t, len(out2), 260)
	if len(out2) > 0 {
		delete(out2, tracked)
	}
	testing.expect_value(t, track.total_allocation_count, i64(2))
	testing.expect_value(t, track.total_memory_allocated, i64(68 + 260))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(260))

	before := track.total_allocation_count
	_, err3 := Static_static_tuple_encode(order, types.u256_from_u64(256), tracked)
	testing.expect_value(t, err3, abi.Error.Out_Of_Range)
	testing.expect_value(t, track.total_allocation_count, before)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_static_widths_edges_and_random :: proc(t: ^testing.T) {
	names := width_names()
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	bits := width_bits()

	zeros_u: [10]types.U256
	zeros_i: [10]types.I256
	if !check_widths_equal(t, "zero", zeros_u, zeros_i, type_arr) {
		return
	}

	umax: [10]types.U256
	imax: [10]types.I256
	imin: [10]types.I256
	for k in 0 ..< 10 {
		umax[k] = mask_u256(types.U256_MAX, bits[k])
		imax[k] = int_max_for_bits(bits[k])
		imin[k] = int_min_for_bits(bits[k])
	}
	if !check_widths_equal(t, "umax", umax, zeros_i, type_arr) {
		return
	}
	if !check_widths_equal(t, "imax", zeros_u, imax, type_arr) {
		return
	}
	if !check_widths_equal(t, "imin", zeros_u, imin, type_arr) {
		return
	}

	rng: u64 = 0x1234_5678_9abc_def1
	for _ in 0 ..< 1000 {
		u: [10]types.U256
		iv: [10]types.I256
		for k in 0 ..< 10 {
			u[k] = mask_u256(random_u256(&rng), bits[k])
			iv[k] = random_i256(&rng, bits[k])
		}
		if !check_widths_equal(t, "random", u, iv, type_arr) {
			return
		}
	}
}

@(test)
test_static_widths_out_of_range :: proc(t: ^testing.T) {
	names := width_names()
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)
	bits := width_bits()
	zeros_u: [10]types.U256
	zeros_i: [10]types.I256

	for k in 0 ..< 10 {
		if bits[k] >= 256 {
			continue
		}
		u_over: [10]types.U256
		u_over[k] = u256_pow2(bits[k])
		if !check_widths_error(t, "uint over", u_over, zeros_i, type_arr) {
			return
		}
		u_ok: [10]types.U256
		u_ok[k] = mask_u256(types.U256_MAX, bits[k])
		if !check_widths_equal(t, "uint max", u_ok, zeros_i, type_arr) {
			return
		}

		i_over: [10]types.I256
		i_over[k] = types.I256{limbs = u256_pow2(bits[k] - 1).limbs}
		if !check_widths_error(t, "int high over", zeros_u, i_over, type_arr) {
			return
		}
		low_over: [10]types.I256
		mag := types.u256_wrapping_add(u256_pow2(bits[k] - 1), types.u256_from_u64(1))
		low_over[k] = types.I256{limbs = types.u256_neg_wrapping(mag).limbs}
		if !check_widths_error(t, "int low over", zeros_u, low_over, type_arr) {
			return
		}
		i_min_ok: [10]types.I256
		i_min_ok[k] = int_min_for_bits(bits[k])
		if !check_widths_equal(t, "int min", zeros_u, i_min_ok, type_arr) {
			return
		}
		i_max_ok: [10]types.I256
		i_max_ok[k] = int_max_for_bits(bits[k])
		if !check_widths_equal(t, "int max", zeros_u, i_max_ok, type_arr) {
			return
		}
	}
}

@(private)
fixed_value :: proc(data: [$N]u8) -> abi.Abi_Value {
	tmp := data
	v: abi.Val_Fixed_Bytes
	v.len = u8(N)
	copy(v.data[:N], tmp[:])
	return v
}

@(private)
check_atoms_equal :: proc(
	t: ^testing.T,
	label: string,
	who: types.Address,
	ok: bool,
	b1: [1]u8,
	b4: [4]u8,
	b20: [20]u8,
	b31: [31]u8,
	b32: [32]u8,
	type_arr: []abi.Abi_Type,
) -> bool {
	got, gerr := Static_atoms_encode(who, ok, b1, b4, b20, b31, b32)
	defer if len(got) > 0 {
		delete(got)
	}
	vals := [7]abi.Abi_Value{
		abi.Val_Address{value = who},
		abi.Val_Bool{value = ok},
		fixed_value(b1),
		fixed_value(b4),
		fixed_value(b20),
		fixed_value(b31),
		fixed_value(b32),
	}
	want, werr := abi.encode_call(ATOMS_SIG, type_arr, vals[:])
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

@(private)
fill_random_bytes :: proc(state: ^u64, dst: []u8) {
	for i in 0 ..< len(dst) {
		dst[i] = u8(next_u64(state) & 0xff)
	}
}

@(test)
test_static_atoms_edges_and_random :: proc(t: ^testing.T) {
	names := [7]string{"address", "bool", "bytes1", "bytes4", "bytes20", "bytes31", "bytes32"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)

	zero_addr: types.Address
	zero1: [1]u8
	zero4: [4]u8
	zero20: [20]u8
	zero31: [31]u8
	zero32: [32]u8
	if !check_atoms_equal(t, "zero", zero_addr, false, zero1, zero4, zero20, zero31, zero32, type_arr) {
		return
	}
	full1: [1]u8
	full4: [4]u8
	full20: [20]u8
	full31: [31]u8
	full32: [32]u8
	for i in 0 ..< len(full1) {
		full1[i] = 0xff
	}
	for i in 0 ..< len(full4) {
		full4[i] = 0xff
	}
	for i in 0 ..< len(full20) {
		full20[i] = 0xff
	}
	for i in 0 ..< len(full31) {
		full31[i] = 0xff
	}
	for i in 0 ..< len(full32) {
		full32[i] = 0xff
	}
	max_addr: types.Address
	for i in 0 ..< len(max_addr) {
		max_addr[i] = 0xff
	}
	if !check_atoms_equal(t, "max", max_addr, true, full1, full4, full20, full31, full32, type_arr) {
		return
	}

	rng: u64 = 0x0fed_cba9_8765_4321
	for _ in 0 ..< 1000 {
		who: types.Address
		b1: [1]u8
		b4: [4]u8
		b20: [20]u8
		b31: [31]u8
		b32: [32]u8
		fill_random_bytes(&rng, who[:])
		fill_random_bytes(&rng, b1[:])
		fill_random_bytes(&rng, b4[:])
		fill_random_bytes(&rng, b20[:])
		fill_random_bytes(&rng, b31[:])
		fill_random_bytes(&rng, b32[:])
		flag := (next_u64(&rng) & 1) == 1
		if !check_atoms_equal(t, "random", who, flag, b1, b4, b20, b31, b32, type_arr) {
			return
		}
	}
}
