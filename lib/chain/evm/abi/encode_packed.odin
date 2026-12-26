package abi

import types "onaz:chain/evm/types"

// abi.encodePacked encoding: sizing pass followed by direct writes into
// an exact output slice or a caller slice.

@(require_results)
packed_type_check :: proc(t: Abi_Type, depth := 0) -> Error {
	if depth > MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	switch v in t {
	case Type_Tuple:
		return .Invalid_Type
	case Type_Fixed_Array:
		if v.elem == nil {
			return .Invalid_Type
		}
		if _, is_array := v.elem^.(Type_Array); is_array {
			return .Invalid_Type
		}
		if _, is_fixed := v.elem^.(Type_Fixed_Array); is_fixed {
			return .Invalid_Type
		}
		return packed_type_check(v.elem^, depth + 1)
	case Type_Array:
		if v.elem == nil {
			return .Invalid_Type
		}
		if _, is_array := v.elem^.(Type_Array); is_array {
			return .Invalid_Type
		}
		if _, is_fixed := v.elem^.(Type_Fixed_Array); is_fixed {
			return .Invalid_Type
		}
		return packed_type_check(v.elem^, depth + 1)
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes, Type_Bytes, Type_String:
		return .None
	}
	return .None
}

@(private, require_results)
pack_raw_padded_at :: proc(data: []u8, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	n := len(data)
	padded, perr := padded_bytes_len(n)
	if perr != .None {
		return pos, perr
	}
	next, aerr := checked_add_pos(pos, padded)
	if aerr != .None {
		return pos, aerr
	}
	if mode == .Write {
		if err := put_bytes_at(dst, pos, data); err != .None {
			return pos, err
		}
		if err := put_zeros_at(dst, pos + n, padded - n); err != .None {
			return pos, err
		}
	}
	return next, .None
}

// pack_array_elem_at encodes one array element with 32-byte padding:
// numeric/address/bool values get their full ABI word (left padding,
// sign extension for negative ints), bytesN right padding via the
// same word, and bytes/string raw contents right-padded to a
// multiple of 32 bytes, matching Solidity's packed array rules.
@(private, require_results)
pack_array_elem_at :: proc(t: Abi_Type, v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode, depth: int) -> (int, Error) {
	if _, is_bytes := t.(Type_Bytes); is_bytes {
		vv, ok := v.(Val_Bytes)
		if !ok {
			return pos, .Type_Mismatch
		}
		return pack_raw_padded_at(vv.data, dst, pos, mode)
	}
	if _, is_string := t.(Type_String); is_string {
		vv, ok := v.(Val_String)
		if !ok {
			return pos, .Type_Mismatch
		}
		// Same byte length and alignment; read-only during this call, disjoint from dst.
		return pack_raw_padded_at(transmute([]u8)vv.value, dst, pos, mode)
	}
	return encode_value_at(t, v, dst, pos, mode, depth)
}

// pack_int_at packs an int value to its exact byte width.
@(private, require_results)
pack_int_at :: proc(bits: u16, v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Int)
	if !ok {
		return pos, .Type_Mismatch
	}
	nb := int(bits) / 8
	if nb > WORD_BYTES {
		return pos, .Invalid_Type
	}
	next, aerr := checked_add_pos(pos, nb)
	if aerr != .None {
		return pos, aerr
	}
	if mode == .Write {
		be := types.u256_to_be_bytes(types.U256{limbs = vv.value.limbs})
		if err := put_bytes_at(dst, pos, be[WORD_BYTES - nb:]); err != .None {
			return pos, err
		}
	}
	return next, .None
}

// pack_bool_at packs a bool byte.
@(private, require_results)
pack_bool_at :: proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Bool)
	if !ok {
		return pos, .Type_Mismatch
	}
	next, aerr := checked_add_pos(pos, 1)
	if aerr != .None {
		return pos, aerr
	}
	if mode == .Write {
		if err := put_byte_at(dst, pos, 1 if vv.value else 0); err != .None {
			return pos, err
		}
	}
	return next, .None
}

// pack_fixed_bytes_at packs fixed bytes to their exact length.
@(private, require_results)
pack_fixed_bytes_at :: proc(size: u8, v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Fixed_Bytes)
	if !ok {
		return pos, .Type_Mismatch
	}
	n := int(size)
	if n > WORD_BYTES {
		return pos, .Invalid_Type
	}
	next, aerr := checked_add_pos(pos, n)
	if aerr != .None {
		return pos, aerr
	}
	if mode == .Write {
		if err := put_bytes_at(dst, pos, vv.data[:n]); err != .None {
			return pos, err
		}
	}
	return next, .None
}

// pack_string_at packs string bytes without a length prefix.
@(private, require_results)
pack_string_at :: proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_String)
	if !ok {
		return pos, .Type_Mismatch
	}
	// Same byte length and alignment; read-only during this call, disjoint from dst.
	data := transmute([]u8)vv.value
	next, aerr := checked_add_pos(pos, len(data))
	if aerr != .None {
		return pos, aerr
	}
	if mode == .Write {
		if err := put_bytes_at(dst, pos, data); err != .None {
			return pos, err
		}
	}
	return next, .None
}

// pack_list_at packs array elements padded to 32 bytes.
@(private, require_results)
pack_list_at :: proc(elem: ^Abi_Type, v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode, depth: int) -> (int, Error) {
	vv, ok := v.(Val_Array)
	if !ok {
		return pos, .Type_Mismatch
	}
	if elem == nil {
		return pos, .Invalid_Type
	}
	cur := pos
	for item in vv.items {
		next, err := pack_array_elem_at(elem^, item, dst, cur, mode, depth + 1)
		if err != .None {
			return pos, err
		}
		cur = next
	}
	return cur, .None
}

@(private, require_results)
pack_value_at :: proc(t: Abi_Type, v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode, depth: int) -> (int, Error) {
	if depth > MAX_DEPTH {
		return pos, .Max_Depth_Exceeded
	}
	switch tv in t {
	case Type_Uint:
		vv, ok := v.(Val_Uint)
		if !ok {
			return pos, .Type_Mismatch
		}
		nb := int(tv.bits) / 8
		if nb > WORD_BYTES {
			return pos, .Invalid_Type
		}
		next, aerr := checked_add_pos(pos, nb)
		if aerr != .None {
			return pos, aerr
		}
		if mode == .Write {
			be := types.u256_to_be_bytes(vv.value)
			if err := put_bytes_at(dst, pos, be[WORD_BYTES - nb:]); err != .None {
				return pos, err
			}
		}
		return next, .None
	case Type_Int:
		return pack_int_at(tv.bits, v, dst, pos, mode)
	case Type_Address:
		vv, ok := v.(Val_Address)
		if !ok {
			return pos, .Type_Mismatch
		}
		next, aerr := checked_add_pos(pos, 20)
		if aerr != .None {
			return pos, aerr
		}
		if mode == .Write {
			addr := vv.value
			if err := put_bytes_at(dst, pos, addr[:]); err != .None {
				return pos, err
			}
		}
		return next, .None
	case Type_Bool:
		return pack_bool_at(v, dst, pos, mode)
	case Type_Fixed_Bytes:
		return pack_fixed_bytes_at(tv.len, v, dst, pos, mode)
	case Type_Bytes:
		vv, ok := v.(Val_Bytes)
		if !ok {
			return pos, .Type_Mismatch
		}
		next, aerr := checked_add_pos(pos, len(vv.data))
		if aerr != .None {
			return pos, aerr
		}
		if mode == .Write {
			if err := put_bytes_at(dst, pos, vv.data); err != .None {
				return pos, err
			}
		}
		return next, .None
	case Type_String:
		return pack_string_at(v, dst, pos, mode)
	case Type_Fixed_Array:
		return pack_list_at(tv.elem, v, dst, pos, mode, depth)
	case Type_Array:
		return pack_list_at(tv.elem, v, dst, pos, mode, depth)
	case Type_Tuple:
		return pos, .Invalid_Type
	}
	return pos, .None
}

@(private, require_results)
pack_seq_at :: proc(param_types: []Abi_Type, values: []Abi_Value, dst: []u8, mode: Encode_Mode) -> (int, Error) {
	cur := 0
	for i in 0 ..< len(param_types) {
		next, err := pack_value_at(param_types[i], values[i], dst, cur, mode, 0)
		if err != .None {
			return 0, err
		}
		cur = next
	}
	return cur, .None
}

// encode_packed implements Solidity abi.encodePacked: scalars use
// their exact byte width (address 20 bytes, bool 1 byte), bytes and
// string are raw with no length prefix, and array elements are
// padded to 32 bytes. Tuples and nested arrays are rejected, as in
// Solidity. The result is owned by the caller.
@(require_results)
encode_packed :: proc(param_types: []Abi_Type, values: []Abi_Value, allocator := context.allocator) -> ([]u8, Error) {
	if err := validate_params(param_types, values); err != .None {
		return nil, err
	}
	for t in param_types {
		if err := packed_type_check(t); err != .None {
			return nil, err
		}
	}
	size, serr := pack_seq_at(param_types, values, nil, .Count)
	if serr != .None {
		return nil, serr
	}
	out, oerr := make([]u8, size, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if _, werr := pack_seq_at(param_types, values, out, .Write); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// encode_packed_buf writes abi.encodePacked output into dst without
// allocating and returns the written prefix.
@(require_results)
encode_packed_buf :: proc(param_types: []Abi_Type, values: []Abi_Value, dst: []u8) -> ([]u8, Error) {
	if err := validate_params(param_types, values); err != .None {
		return nil, err
	}
	for t in param_types {
		if err := packed_type_check(t); err != .None {
			return nil, err
		}
	}
	size, serr := pack_seq_at(param_types, values, nil, .Count)
	if serr != .None {
		return nil, serr
	}
	if len(dst) < size {
		return nil, .Buffer_Too_Small
	}
	out := dst[:size]
	if _, werr := pack_seq_at(param_types, values, out, .Write); werr != .None {
		return nil, werr
	}
	return out, .None
}
