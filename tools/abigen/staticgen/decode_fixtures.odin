package staticgen

import "core:mem"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
Dec_Kind :: enum {
	Balance,
	Text,
	Records,
	Many,
	Nested,
	Grid,
	Strings,
	Uints,
	StaticTuple,
	Empty,
}

@(private)
DEC_BALANCE_NAMES := [1]string{"uint256"}
@(private)
DEC_TEXT_NAMES := [1]string{"string"}
@(private)
DEC_RECORDS_NAMES := [1]string{"(uint256,string)[]"}
@(private)
DEC_MANY_NAMES := [7]string{"uint8", "int16", "address", "bool", "bytes4", "bytes32", "uint256[2]"}
@(private)
DEC_NESTED_NAMES := [1]string{"(uint256,(bytes,address[]))[2]"}
@(private)
DEC_GRID_NAMES := [1]string{"bytes[][]"}
@(private)
DEC_STRINGS_NAMES := [1]string{"string[]"}
@(private)
DEC_UINTS_NAMES := [1]string{"uint16[]"}
@(private)
DEC_STATIC_TUPLE_NAMES := [1]string{"(address,uint256,uint48)"}

@(private)
dec_type_names :: proc(kind: Dec_Kind) -> []string {
	switch kind {
	case .Balance:
		return DEC_BALANCE_NAMES[:]
	case .Text:
		return DEC_TEXT_NAMES[:]
	case .Records:
		return DEC_RECORDS_NAMES[:]
	case .Many:
		return DEC_MANY_NAMES[:]
	case .Nested:
		return DEC_NESTED_NAMES[:]
	case .Grid:
		return DEC_GRID_NAMES[:]
	case .Strings:
		return DEC_STRINGS_NAMES[:]
	case .Uints:
		return DEC_UINTS_NAMES[:]
	case .StaticTuple:
		return DEC_STATIC_TUPLE_NAMES[:]
	case .Empty:
		return nil
	}
	return nil
}

@(private)
rand_addr :: proc(rng: ^u64) -> types.Address {
	out: types.Address
	fill_random_bytes(rng, out[:])
	return out
}

@(private)
make_nested_field_vals :: proc(
	inner_data: []u8,
	owners: []types.Address,
	allocator: mem.Allocator,
) -> []abi.Abi_Value {
	owner_items := make([]abi.Abi_Value, len(owners), allocator)
	for i in 0 ..< len(owners) {
		owner_items[i] = abi.Val_Address{value = owners[i]}
	}
	inner_fields := make([]abi.Abi_Value, 2, allocator)
	inner_fields[0] = abi.Val_Bytes{data = inner_data}
	inner_fields[1] = abi.Val_Array{items = owner_items}
	return inner_fields
}

@(private)
dec_make_data :: proc(
	kind: Dec_Kind,
	type_arr: []abi.Abi_Type,
	rng: ^u64,
	allocator: mem.Allocator,
) -> ([]u8, abi.Error) {
	switch kind {
	case .Balance:
		vals := [1]abi.Abi_Value{abi.Val_Uint{value = random_u256(rng)}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Text:
		s := rand_string_value(rng, allocator)
		vals := [1]abi.Abi_Value{abi.Val_String{value = s}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Records:
		n := rand_len(rng)
		items := make([]abi.Abi_Value, n, allocator)
		for i in 0 ..< n {
			fields := make([]abi.Abi_Value, 2, allocator)
			fields[0] = abi.Val_Uint{value = random_u256(rng)}
			fields[1] = abi.Val_String{value = rand_string_value(rng, allocator)}
			items[i] = abi.Val_Tuple{fields = fields}
		}
		vals := [1]abi.Abi_Value{abi.Val_Array{items = items}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Many:
		code_bytes: [4]u8
		digest_bytes: [32]u8
		fill_random_bytes(rng, code_bytes[:])
		fill_random_bytes(rng, digest_bytes[:])
		pair_items := [2]abi.Abi_Value{
			abi.Val_Uint{value = random_u256(rng)},
			abi.Val_Uint{value = random_u256(rng)},
		}
		vals := [7]abi.Abi_Value{
			abi.Val_Uint{value = mask_u256(random_u256(rng), 8)},
			abi.Val_Int{value = random_i256(rng, 16)},
			abi.Val_Address{value = rand_addr(rng)},
			abi.Val_Bool{value = (next_u64(rng) & 1) == 1},
			fixed_value(code_bytes),
			fixed_value(digest_bytes),
			abi.Val_Array{items = pair_items[:]},
		}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Nested:
		top_items := make([]abi.Abi_Value, 2, allocator)
		for i in 0 ..< 2 {
			id := random_u256(rng)
			data := rand_byte_slice(rng, allocator)
			owner_count := rand_len(rng)
			owners := make([]types.Address, owner_count, allocator)
			for j in 0 ..< owner_count {
				owners[j] = rand_addr(rng)
			}
			inner_fields := make_nested_field_vals(data, owners, allocator)
			outer_fields := make([]abi.Abi_Value, 2, allocator)
			outer_fields[0] = abi.Val_Uint{value = id}
			outer_fields[1] = abi.Val_Tuple{fields = inner_fields}
			top_items[i] = abi.Val_Tuple{fields = outer_fields}
		}
		vals := [1]abi.Abi_Value{abi.Val_Array{items = top_items}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Grid:
		outer_count := rand_len(rng)
		rows := make([]abi.Abi_Value, outer_count, allocator)
		for i in 0 ..< outer_count {
			row_count := rand_len(rng)
			cells := make([]abi.Abi_Value, row_count, allocator)
			for j in 0 ..< row_count {
				cells[j] = abi.Val_Bytes{data = rand_byte_slice(rng, allocator)}
			}
			rows[i] = abi.Val_Array{items = cells}
		}
		vals := [1]abi.Abi_Value{abi.Val_Array{items = rows}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Strings:
		n := rand_len(rng)
		items := make([]abi.Abi_Value, n, allocator)
		for i in 0 ..< n {
			items[i] = abi.Val_String{value = rand_string_value(rng, allocator)}
		}
		vals := [1]abi.Abi_Value{abi.Val_Array{items = items}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Uints:
		n := rand_len(rng)
		items := make([]abi.Abi_Value, n, allocator)
		for i in 0 ..< n {
			items[i] = abi.Val_Uint{value = mask_u256(random_u256(rng), 16)}
		}
		vals := [1]abi.Abi_Value{abi.Val_Array{items = items}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .StaticTuple:
		fields := [3]abi.Abi_Value{
			abi.Val_Address{value = rand_addr(rng)},
			abi.Val_Uint{value = random_u256(rng)},
			abi.Val_Uint{value = mask_u256(random_u256(rng), 48)},
		}
		vals := [1]abi.Abi_Value{abi.Val_Tuple{fields = fields[:]}}
		return abi.encode_params(type_arr, vals[:], allocator)
	case .Empty:
		return nil, .None
	}
	return nil, .None
}

@(private)
dec_want_array :: proc(v: abi.Abi_Value) -> ([]abi.Abi_Value, bool) {
	w, ok := v.(abi.Val_Array)
	if !ok {
		return nil, false
	}
	return w.items, true
}

@(private)
dec_want_uint :: proc(v: abi.Abi_Value) -> (types.U256, bool) {
	w, ok := v.(abi.Val_Uint)
	if !ok {
		return {}, false
	}
	return w.value, true
}

@(private)
dec_want_int :: proc(v: abi.Abi_Value) -> (types.I256, bool) {
	w, ok := v.(abi.Val_Int)
	if !ok {
		return {}, false
	}
	return w.value, true
}

@(private)
dec_want_addr :: proc(v: abi.Abi_Value) -> (types.Address, bool) {
	w, ok := v.(abi.Val_Address)
	if !ok {
		return {}, false
	}
	return w.value, true
}

@(private)
dec_want_bool :: proc(v: abi.Abi_Value) -> (bool, bool) {
	w, ok := v.(abi.Val_Bool)
	if !ok {
		return false, false
	}
	return w.value, true
}

@(private)
dec_want_string :: proc(v: abi.Abi_Value) -> (string, bool) {
	w, ok := v.(abi.Val_String)
	if !ok {
		return "", false
	}
	return w.value, true
}

@(private)
dec_want_bytes :: proc(v: abi.Abi_Value) -> ([]u8, bool) {
	w, ok := v.(abi.Val_Bytes)
	if !ok {
		return nil, false
	}
	return w.data, true
}
