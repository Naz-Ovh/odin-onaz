package staticgen

import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
FIXED_ARRAYS_SIG :: "fixedArrays(uint16[3],address[2],bytes4[2][2],bool[2])"

@(private)
STATIC_TUPLE_SIG :: "staticTuple((address,uint256,bytes4,uint16[2],(bool,int32)),uint8)"

@(private)
TUPLE_ARRAY_SIG :: "tupleArray((bool,uint8)[2])"

@(private)
MIXED_DYNAMIC_SIG :: "mixedDynamic(address,bytes)"

@(private)
max_u256 :: proc() -> types.U256 {
	return types.U256{limbs = {~u64(0), ~u64(0), ~u64(0), ~u64(0)}}
}

@(private)
maybe_free :: proc(data: []u8) {
	if len(data) > 0 {
		delete(data)
	}
}

@(private)
check_fixed_arrays_equal :: proc(
	t: ^testing.T,
	label: string,
	smalls: [3]types.U256,
	owners: [2]types.Address,
	tags: [2][2][4]u8,
	flags: [2]bool,
	type_arr: []abi.Abi_Type,
) -> bool {
	got, gerr := Static_fixed_arrays_encode(smalls, owners, tags, flags)
	defer maybe_free(got)

	small_vals: [3]abi.Abi_Value
	for i in 0 ..< 3 {
		small_vals[i] = abi.Val_Uint{value = smalls[i]}
	}
	owner_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		owner_vals[i] = abi.Val_Address{value = owners[i]}
	}
	tag_vals: [2][2]abi.Abi_Value
	tag_rows: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		for j in 0 ..< 2 {
			tag_vals[i][j] = fixed_value(tags[i][j])
		}
		tag_rows[i] = abi.Val_Array{items = tag_vals[i][:]}
	}
	flag_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		flag_vals[i] = abi.Val_Bool{value = flags[i]}
	}
	vals := [4]abi.Abi_Value{
		abi.Val_Array{items = small_vals[:]},
		abi.Val_Array{items = owner_vals[:]},
		abi.Val_Array{items = tag_rows[:]},
		abi.Val_Array{items = flag_vals[:]},
	}
	want, werr := abi.encode_call(FIXED_ARRAYS_SIG, type_arr, vals[:])
	defer maybe_free(want)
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
check_fixed_arrays_error :: proc(
	t: ^testing.T,
	label: string,
	smalls: [3]types.U256,
	owners: [2]types.Address,
	tags: [2][2][4]u8,
	flags: [2]bool,
	type_arr: []abi.Abi_Type,
) -> bool {
	got, gerr := Static_fixed_arrays_encode(smalls, owners, tags, flags)
	defer maybe_free(got)

	small_vals: [3]abi.Abi_Value
	for i in 0 ..< 3 {
		small_vals[i] = abi.Val_Uint{value = smalls[i]}
	}
	owner_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		owner_vals[i] = abi.Val_Address{value = owners[i]}
	}
	tag_vals: [2][2]abi.Abi_Value
	tag_rows: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		for j in 0 ..< 2 {
			tag_vals[i][j] = fixed_value(tags[i][j])
		}
		tag_rows[i] = abi.Val_Array{items = tag_vals[i][:]}
	}
	flag_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		flag_vals[i] = abi.Val_Bool{value = flags[i]}
	}
	vals := [4]abi.Abi_Value{
		abi.Val_Array{items = small_vals[:]},
		abi.Val_Array{items = owner_vals[:]},
		abi.Val_Array{items = tag_rows[:]},
		abi.Val_Array{items = flag_vals[:]},
	}
	want, werr := abi.encode_call(FIXED_ARRAYS_SIG, type_arr, vals[:])
	defer maybe_free(want)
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
test_static_fixed_arrays_edges_and_random :: proc(t: ^testing.T) {
	names := [4]string{"uint16[3]", "address[2]", "bytes4[2][2]", "bool[2]"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)

	smalls_zero: [3]types.U256
	owners_zero: [2]types.Address
	tags_zero: [2][2][4]u8
	flags_zero: [2]bool
	if !check_fixed_arrays_equal(t, "zero", smalls_zero, owners_zero, tags_zero, flags_zero, type_arr) {
		return
	}

	smalls_max := [3]types.U256{
		mask_u256(max_u256(), 16),
		mask_u256(max_u256(), 16),
		mask_u256(max_u256(), 16),
	}
	owners_max := [2]types.Address{addr_bytes(0xf0), addr_bytes(0xe0)}
	for i in 0 ..< len(owners_max[0]) {
		owners_max[0][i] = 0xff
		owners_max[1][i] = 0xff
	}
	tags_max: [2][2][4]u8
	for i in 0 ..< 2 {
		for j in 0 ..< 2 {
			for k in 0 ..< 4 {
				tags_max[i][j][k] = 0xff
			}
		}
	}
	flags_max := [2]bool{true, true}
	if !check_fixed_arrays_equal(t, "max", smalls_max, owners_max, tags_max, flags_max, type_arr) {
		return
	}

	bad_smalls := smalls_zero
	bad_smalls[1] = u256_pow2(16)
	if !check_fixed_arrays_error(t, "uint16 array over", bad_smalls, owners_zero, tags_zero, flags_zero, type_arr) {
		return
	}

	rng: u64 = 0x1111_2222_3333_4444
	for _ in 0 ..< 1000 {
		smalls: [3]types.U256
		owners: [2]types.Address
		tags: [2][2][4]u8
		flags: [2]bool
		for i in 0 ..< 3 {
			smalls[i] = mask_u256(random_u256(&rng), 16)
		}
		for i in 0 ..< 2 {
			fill_random_bytes(&rng, owners[i][:])
			flags[i] = (next_u64(&rng) & 1) == 1
			for j in 0 ..< 2 {
				fill_random_bytes(&rng, tags[i][j][:])
			}
		}
		if !check_fixed_arrays_equal(t, "random", smalls, owners, tags, flags, type_arr) {
			return
		}
	}
}

@(private)
random_order :: proc(rng: ^u64) -> Static_Static_Tuple_Order_Tuple {
	order: Static_Static_Tuple_Order_Tuple
	fill_random_bytes(rng, order.maker[:])
	order.amount = random_u256(rng)
	fill_random_bytes(rng, order.code[:])
	order.pair[0] = mask_u256(random_u256(rng), 16)
	order.pair[1] = mask_u256(random_u256(rng), 16)
	order.meta.flag = (next_u64(rng) & 1) == 1
	order.meta.delta = random_i256(rng, 32)
	return order
}

@(private)
check_static_tuple_equal :: proc(
	t: ^testing.T,
	label: string,
	order: Static_Static_Tuple_Order_Tuple,
	tag: types.U256,
	type_arr: []abi.Abi_Type,
) -> bool {
	got, gerr := Static_static_tuple_encode(order, tag)
	defer maybe_free(got)

	pair_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		pair_vals[i] = abi.Val_Uint{value = order.pair[i]}
	}
	meta_vals := [2]abi.Abi_Value{
		abi.Val_Bool{value = order.meta.flag},
		abi.Val_Int{value = order.meta.delta},
	}
	order_vals := [5]abi.Abi_Value{
		abi.Val_Address{value = order.maker},
		abi.Val_Uint{value = order.amount},
		fixed_value(order.code),
		abi.Val_Array{items = pair_vals[:]},
		abi.Val_Tuple{fields = meta_vals[:]},
	}
	vals := [2]abi.Abi_Value{
		abi.Val_Tuple{fields = order_vals[:]},
		abi.Val_Uint{value = tag},
	}
	want, werr := abi.encode_call(STATIC_TUPLE_SIG, type_arr, vals[:])
	defer maybe_free(want)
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
check_static_tuple_error :: proc(
	t: ^testing.T,
	label: string,
	order: Static_Static_Tuple_Order_Tuple,
	tag: types.U256,
	type_arr: []abi.Abi_Type,
) -> bool {
	got, gerr := Static_static_tuple_encode(order, tag)
	defer maybe_free(got)

	pair_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		pair_vals[i] = abi.Val_Uint{value = order.pair[i]}
	}
	meta_vals := [2]abi.Abi_Value{
		abi.Val_Bool{value = order.meta.flag},
		abi.Val_Int{value = order.meta.delta},
	}
	order_vals := [5]abi.Abi_Value{
		abi.Val_Address{value = order.maker},
		abi.Val_Uint{value = order.amount},
		fixed_value(order.code),
		abi.Val_Array{items = pair_vals[:]},
		abi.Val_Tuple{fields = meta_vals[:]},
	}
	vals := [2]abi.Abi_Value{
		abi.Val_Tuple{fields = order_vals[:]},
		abi.Val_Uint{value = tag},
	}
	want, werr := abi.encode_call(STATIC_TUPLE_SIG, type_arr, vals[:])
	defer maybe_free(want)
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
test_static_tuple_edges_and_random :: proc(t: ^testing.T) {
	names := [2]string{"(address,uint256,bytes4,uint16[2],(bool,int32))", "uint8"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)

	order_zero: Static_Static_Tuple_Order_Tuple
	if !check_static_tuple_equal(t, "zero", order_zero, {}, type_arr) {
		return
	}

	order_max: Static_Static_Tuple_Order_Tuple
	for i in 0 ..< len(order_max.maker) {
		order_max.maker[i] = 0xff
	}
	order_max.amount = max_u256()
	order_max.code = [4]u8{0xff, 0xff, 0xff, 0xff}
	order_max.pair = [2]types.U256{mask_u256(max_u256(), 16), mask_u256(max_u256(), 16)}
	order_max.meta = Static_Static_Tuple_Order_Meta_Tuple{flag = true, delta = int_max_for_bits(32)}
	tag_max := mask_u256(max_u256(), 8)
	if !check_static_tuple_equal(t, "max", order_max, tag_max, type_arr) {
		return
	}

	order_bad := order_zero
	order_bad.meta.delta = types.I256{limbs = u256_pow2(31).limbs}
	if !check_static_tuple_error(t, "int32 high over", order_bad, {}, type_arr) {
		return
	}
	order_bad = order_zero
	order_bad.pair[1] = u256_pow2(16)
	if !check_static_tuple_error(t, "uint16 pair over", order_bad, {}, type_arr) {
		return
	}
	if !check_static_tuple_error(t, "uint8 tag over", order_zero, u256_pow2(8), type_arr) {
		return
	}

	rng: u64 = 0x5555_6666_7777_8888
	for _ in 0 ..< 1000 {
		order := random_order(&rng)
		tag := mask_u256(random_u256(&rng), 8)
		if !check_static_tuple_equal(t, "random", order, tag, type_arr) {
			return
		}
	}
}

@(private)
check_tuple_array_equal :: proc(
	t: ^testing.T,
	label: string,
	items: [2]Static_Tuple_Array_Items_2_Tuple,
	type_arr: []abi.Abi_Type,
) -> bool {
	got, gerr := Static_tuple_array_encode(items)
	defer maybe_free(got)

	item_vals: [2][2]abi.Abi_Value
	row_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		item_vals[i][0] = abi.Val_Bool{value = items[i].ok}
		item_vals[i][1] = abi.Val_Uint{value = items[i].level}
		row_vals[i] = abi.Val_Tuple{fields = item_vals[i][:]}
	}
	vals := [1]abi.Abi_Value{abi.Val_Array{items = row_vals[:]}}
	want, werr := abi.encode_call(TUPLE_ARRAY_SIG, type_arr, vals[:])
	defer maybe_free(want)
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
test_static_tuple_array_edges_and_random :: proc(t: ^testing.T) {
	names := [1]string{"(bool,uint8)[2]"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)

	items_zero: [2]Static_Tuple_Array_Items_2_Tuple
	if !check_tuple_array_equal(t, "zero", items_zero, type_arr) {
		return
	}
	items_max := [2]Static_Tuple_Array_Items_2_Tuple{
		{ok = true, level = mask_u256(max_u256(), 8)},
		{ok = true, level = mask_u256(max_u256(), 8)},
	}
	if !check_tuple_array_equal(t, "max", items_max, type_arr) {
		return
	}

	items_bad := items_zero
	items_bad[1].level = u256_pow2(8)
	got, gerr := Static_tuple_array_encode(items_bad)
	defer maybe_free(got)
	item_vals: [2][2]abi.Abi_Value
	row_vals: [2]abi.Abi_Value
	for i in 0 ..< 2 {
		item_vals[i][0] = abi.Val_Bool{value = items_bad[i].ok}
		item_vals[i][1] = abi.Val_Uint{value = items_bad[i].level}
		row_vals[i] = abi.Val_Tuple{fields = item_vals[i][:]}
	}
	vals := [1]abi.Abi_Value{abi.Val_Array{items = row_vals[:]}}
	want, werr := abi.encode_call(TUPLE_ARRAY_SIG, type_arr, vals[:])
	defer maybe_free(want)
	testing.expect_value(t, gerr, werr)
	testing.expect_value(t, gerr, abi.Error.Out_Of_Range)
	testing.expect(t, len(got) == 0 && len(want) == 0, "tuple array uint8 over")
	if gerr != abi.Error.Out_Of_Range || werr != abi.Error.Out_Of_Range {
		return
	}

	rng: u64 = 0x9999_aaaa_bbbb_cccc
	for _ in 0 ..< 1000 {
		items: [2]Static_Tuple_Array_Items_2_Tuple
		for i in 0 ..< 2 {
			items[i] = Static_Tuple_Array_Items_2_Tuple{
				ok    = (next_u64(&rng) & 1) == 1,
				level = mask_u256(random_u256(&rng), 8),
			}
		}
		if !check_tuple_array_equal(t, "random", items, type_arr) {
			return
		}
	}
}

@(test)
test_static_mixed_dynamic_unchanged :: proc(t: ^testing.T) {
	names := [2]string{"address", "bytes"}
	type_arr := parse_types(t, names[:])
	defer destroy_types(type_arr)

	to := addr_bytes(0x44)
	payloads := [2][]u8{nil, []u8{1, 2, 3, 4, 5}}
	for payload in payloads {
		got, gerr := Static_mixed_dynamic_encode(to, payload)
		vals := [2]abi.Abi_Value{
			abi.Val_Address{value = to},
			abi.Val_Bytes{data = payload},
		}
		want, werr := abi.encode_call(MIXED_DYNAMIC_SIG, type_arr, vals[:])
		testing.expect_value(t, gerr, werr)
		if gerr == .None && werr == .None {
			testing.expect(t, same_bytes(got, want), "mixed dynamic")
		}
		maybe_free(got)
		maybe_free(want)
	}
}
