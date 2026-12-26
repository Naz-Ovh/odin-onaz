package staticgen

import "base:runtime"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Allocator that fills every fresh allocation with 0xAA so any byte an
// encoder forgets to write stays visible.
@(private)
Poison_State :: struct {
	backing: runtime.Allocator,
}

@(private)
poison_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Poison_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		buf, err := state.backing.procedure(
			state.backing.data, .Alloc_Non_Zeroed, size, alignment, nil, 0, location,
		)
		if err != nil {
			return nil, err
		}
		for i in 0 ..< len(buf) {
			buf[i] = 0xAA
		}
		return buf, nil
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Resize, .Resize_Non_Zeroed:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
check_poison_equal :: proc(
	t: ^testing.T,
	label: string,
	sig: string,
	type_names: []string,
	vals: []abi.Abi_Value,
	got: []u8,
	gerr: abi.Error,
	allocator: runtime.Allocator,
) {
	defer if len(got) > 0 {
		delete(got, allocator)
	}
	type_arr := parse_types(t, type_names)
	defer destroy_types(type_arr)
	want, werr := abi.encode_call(sig, type_arr, vals)
	defer if len(want) > 0 {
		delete(want)
	}
	if !testing.expect_value(t, gerr, werr) {
		return
	}
	if gerr != .None {
		return
	}
	testing.expect(t, len(got) == len(want), label)
	if len(got) == len(want) {
		testing.expect(t, same_bytes(got, want), label)
	}
}

@(private)
make_poison :: proc(state: ^Poison_State) -> runtime.Allocator {
	state.backing = context.allocator
	return runtime.Allocator{procedure = poison_alloc_proc, data = state}
}

@(test)
test_encode_poison_static_atoms_and_arrays :: proc(t: ^testing.T) {
	state: Poison_State
	poison := make_poison(&state)

	who := addr_bytes(0x10)
	amount := types.u256_from_u64(0x1234)

	got_transfer, err_transfer := Static_transfer_encode(who, amount, poison)
	check_poison_equal(
		t,
		"transfer poison",
		"transfer(address,uint256)",
		[]string{"address", "uint256"},
		[]abi.Abi_Value{abi.Val_Address{value = who}, abi.Val_Uint{value = amount}},
		got_transfer,
		err_transfer,
		poison,
	)

	b1 := [1]u8{1}
	b4 := [4]u8{1, 2, 3, 4}
	b20: [20]u8
	b31: [31]u8
	b32: [32]u8
	for i in 0 ..< len(b20) {
		b20[i] = u8(i + 1)
	}
	for i in 0 ..< len(b31) {
		b31[i] = u8(i + 1)
	}
	for i in 0 ..< len(b32) {
		b32[i] = u8(i + 1)
	}
	got_atoms, err_atoms := Static_atoms_encode(who, true, b1, b4, b20, b31, b32, poison)
	check_poison_equal(
		t,
		"atoms poison padding",
		"atoms(address,bool,bytes1,bytes4,bytes20,bytes31,bytes32)",
		[]string{"address", "bool", "bytes1", "bytes4", "bytes20", "bytes31", "bytes32"},
		[]abi.Abi_Value{
			abi.Val_Address{value = who},
			abi.Val_Bool{value = true},
			fixed_value(b1),
			fixed_value(b4),
			fixed_value(b20),
			fixed_value(b31),
			fixed_value(b32),
		},
		got_atoms,
		err_atoms,
		poison,
	)

	smalls := [3]types.U256{
		types.u256_from_u64(1),
		types.u256_from_u64(2),
		types.u256_from_u64(3),
	}
	owners := [2]types.Address{addr_bytes(0x20), addr_bytes(0x30)}
	tags := [2][2][4]u8{{{1, 2, 3, 4}, {5, 6, 7, 8}}, {{9, 10, 11, 12}, {13, 14, 15, 16}}}
	flags := [2]bool{true, false}
	got_fixed, err_fixed := Static_fixed_arrays_encode(smalls, owners, tags, flags, poison)
	smalls_vals := [3]abi.Abi_Value{
		abi.Val_Uint{value = smalls[0]},
		abi.Val_Uint{value = smalls[1]},
		abi.Val_Uint{value = smalls[2]},
	}
	owner_vals := [2]abi.Abi_Value{
		abi.Val_Address{value = owners[0]},
		abi.Val_Address{value = owners[1]},
	}
	tag_row0 := [2]abi.Abi_Value{fixed_value(tags[0][0]), fixed_value(tags[0][1])}
	tag_row1 := [2]abi.Abi_Value{fixed_value(tags[1][0]), fixed_value(tags[1][1])}
	tag_vals := [2]abi.Abi_Value{
		abi.Val_Array{items = tag_row0[:]},
		abi.Val_Array{items = tag_row1[:]},
	}
	flag_vals := [2]abi.Abi_Value{
		abi.Val_Bool{value = flags[0]},
		abi.Val_Bool{value = flags[1]},
	}
	check_poison_equal(
		t,
		"fixed arrays poison",
		"fixedArrays(uint16[3],address[2],bytes4[2][2],bool[2])",
		[]string{"uint16[3]", "address[2]", "bytes4[2][2]", "bool[2]"},
		[]abi.Abi_Value{
			abi.Val_Array{items = smalls_vals[:]},
			abi.Val_Array{items = owner_vals[:]},
			abi.Val_Array{items = tag_vals[:]},
			abi.Val_Array{items = flag_vals[:]},
		},
		got_fixed,
		err_fixed,
		poison,
	)

	order: Static_Static_Tuple_Order_Tuple
	order.maker = who
	order.amount = amount
	order.code = b4
	order.pair = [2]types.U256{smalls[0], smalls[1]}
	order.meta = Static_Static_Tuple_Order_Meta_Tuple{flag = true, delta = types.i256_from_i64(-7)}
	tag := types.u256_from_u64(9)
	got_tuple, err_tuple := Static_static_tuple_encode(order, tag, poison)
	pair_vals := [2]abi.Abi_Value{
		abi.Val_Uint{value = order.pair[0]},
		abi.Val_Uint{value = order.pair[1]},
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
	check_poison_equal(
		t,
		"static tuple poison",
		"staticTuple((address,uint256,bytes4,uint16[2],(bool,int32)),uint8)",
		[]string{"(address,uint256,bytes4,uint16[2],(bool,int32))", "uint8"},
		[]abi.Abi_Value{abi.Val_Tuple{fields = order_vals[:]}, abi.Val_Uint{value = tag}},
		got_tuple,
		err_tuple,
		poison,
	)
}

@(test)
test_encode_poison_dynamic_string_arrays_and_tuples :: proc(t: ^testing.T) {
	state: Poison_State
	poison := make_poison(&state)

	for n in ([]int{0, 1, 31, 32, 33}) {
		text := make([]u8, n)
		for i in 0 ..< n {
			text[i] = u8((i % 31) + 1)
		}
		data := make([]u8, n)
		for i in 0 ..< n {
			data[i] = u8(((i + 3) % 31) + 1)
		}
		got, gerr := Dyn_str_bytes_encode(string(text), data, poison)
		check_poison_equal(
			t,
			"strBytes poison",
			"strBytes(string,bytes)",
			[]string{"string", "bytes"},
			[]abi.Abi_Value{
				abi.Val_String{value = string(text)},
				abi.Val_Bytes{data = data},
			},
			got,
			gerr,
			poison,
		)
		delete(text)
		delete(data)
	}

	uint_items := []types.U256{
		types.u256_from_u64(1),
		types.u256_from_u64(2),
		types.u256_from_u64(3),
	}
	uint_vals := [3]abi.Abi_Value{
		abi.Val_Uint{value = uint_items[0]},
		abi.Val_Uint{value = uint_items[1]},
		abi.Val_Uint{value = uint_items[2]},
	}
	got_uints, err_uints := Dyn_uints_encode(uint_items, poison)
	check_poison_equal(
		t,
		"uints poison",
		"uints(uint16[])",
		[]string{"uint16[]"},
		[]abi.Abi_Value{abi.Val_Array{items = uint_vals[:]}},
		got_uints,
		err_uints,
		poison,
	)

	strings := []string{"", "abc", "012345678901234567890123456789012"}
	string_vals := [3]abi.Abi_Value{
		abi.Val_String{value = strings[0]},
		abi.Val_String{value = strings[1]},
		abi.Val_String{value = strings[2]},
	}
	got_strings, err_strings := Dyn_strings_encode(strings, poison)
	check_poison_equal(
		t,
		"strings poison",
		"strings(string[])",
		[]string{"string[]"},
		[]abi.Abi_Value{abi.Val_Array{items = string_vals[:]}},
		got_strings,
		err_strings,
		poison,
	)

	entries := []Dyn_Records_Entries_Tuple{
		{id = types.u256_from_u64(7), note = ""},
		{id = types.u256_from_u64(8), note = "hello"},
	}
	entry0_fields := [2]abi.Abi_Value{
		abi.Val_Uint{value = entries[0].id},
		abi.Val_String{value = entries[0].note},
	}
	entry1_fields := [2]abi.Abi_Value{
		abi.Val_Uint{value = entries[1].id},
		abi.Val_String{value = entries[1].note},
	}
	entry_vals := [2]abi.Abi_Value{
		abi.Val_Tuple{fields = entry0_fields[:]},
		abi.Val_Tuple{fields = entry1_fields[:]},
	}
	got_records, err_records := Dyn_records_encode(entries, poison)
	check_poison_equal(
		t,
		"records poison",
		"records((uint256,string)[])",
		[]string{"(uint256,string)[]"},
		[]abi.Abi_Value{abi.Val_Array{items = entry_vals[:]}},
		got_records,
		err_records,
		poison,
	)

	payload := []u8{1, 2, 3}
	owners := []types.Address{addr_bytes(0x40), addr_bytes(0x50)}
	owner_vals := [2]abi.Abi_Value{
		abi.Val_Address{value = owners[0]},
		abi.Val_Address{value = owners[1]},
	}
	inner_fields := [2]abi.Abi_Value{
		abi.Val_Bytes{data = payload},
		abi.Val_Array{items = owner_vals[:]},
	}
	pair_fields := [2]abi.Abi_Value{
		abi.Val_Uint{value = types.u256_from_u64(5)},
		abi.Val_Tuple{fields = inner_fields[:]},
	}
	empty_inner_fields := [2]abi.Abi_Value{
		abi.Val_Bytes{data = nil},
		abi.Val_Array{items = nil},
	}
	empty_pair_fields := [2]abi.Abi_Value{
		abi.Val_Uint{value = types.u256_from_u64(0)},
		abi.Val_Tuple{fields = empty_inner_fields[:]},
	}
	pairs := [2]Dyn_Nested_Fixed_Pairs_Tuple{
		{
			id = types.u256_from_u64(5),
			inner = Dyn_Nested_Fixed_Pairs_Inner_Tuple{data = payload, owners = owners},
		},
		{},
	}
	pair_vals := [2]abi.Abi_Value{
		abi.Val_Tuple{fields = pair_fields[:]},
		abi.Val_Tuple{fields = empty_pair_fields[:]},
	}
	got_pairs, err_pairs := Dyn_nested_fixed_encode(pairs, poison)
	check_poison_equal(
		t,
		"nested fixed poison",
		"nestedFixed((uint256,(bytes,address[]))[2])",
		[]string{"(uint256,(bytes,address[]))[2]"},
		[]abi.Abi_Value{abi.Val_Array{items = pair_vals[:]}},
		got_pairs,
		err_pairs,
		poison,
	)
}
