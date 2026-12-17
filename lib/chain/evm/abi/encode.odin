package abi

import types "onaz:chain/evm/types"

// Standard Solidity ABI encoding (head/tail) and abi.encodePacked.
// Offsets are always relative to the start of the enclosing tuple or
// parameter block (or, inside a dynamic array, right after its length
// word), never to the start of the calldata or past a selector.

@(require_results)
append_bytes_buf :: proc(buf: ^[dynamic]u8, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	_, aerr := append(buf, ..data)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(require_results)
append_byte_buf :: proc(buf: ^[dynamic]u8, b: u8) -> Error {
	_, aerr := append(buf, b)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(require_results)
append_zeros_buf :: proc(buf: ^[dynamic]u8, n: int) -> Error {
	for _ in 0 ..< n {
		if err := append_byte_buf(buf, 0); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
append_word_u256 :: proc(buf: ^[dynamic]u8, v: types.U256) -> Error {
	be := types.u256_to_be_bytes(v)
	return append_bytes_buf(buf, be[:])
}

@(require_results)
append_word_u64 :: proc(buf: ^[dynamic]u8, v: u64) -> Error {
	return append_word_u256(buf, types.u256_from_u64(v))
}

@(require_results)
append_word_int :: proc(buf: ^[dynamic]u8, v: int) -> Error {
	if v < 0 {
		return .Out_Of_Range
	}
	return append_word_u64(buf, u64(v))
}

// finish_buf copies buf into an exact-size owned slice and releases
// the dynamic backing.
@(require_results)
finish_buf :: proc(buf: [dynamic]u8, allocator := context.allocator) -> ([]u8, Error) {
	out, oerr := make([]u8, len(buf), allocator)
	if oerr != nil {
		delete(buf)
		return nil, .Alloc_Failed
	}
	copy(out, buf[:])
	delete(buf)
	return out, .None
}

@(require_results)
make_repeated_types :: proc(elem: Abi_Type, count: int, allocator := context.allocator) -> ([]Abi_Type, Error) {
	if count < 0 {
		return nil, .Invalid_Type
	}
	out, oerr := make([]Abi_Type, count, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	for i in 0 ..< count {
		out[i] = elem
	}
	return out, .None
}

// types_from_params copies the component types into a fresh slice.
// The caller owns only the slice; the types themselves are borrowed
// from params and must not be destroyed through it.
@(require_results)
types_from_params :: proc(params: []Abi_Param, allocator := context.allocator) -> ([]Abi_Type, Error) {
	out, oerr := make([]Abi_Type, len(params), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	for i in 0 ..< len(params) {
		out[i] = params[i].type
	}
	return out, .None
}

@(require_results)
int_fits_bits :: proc(v: types.I256, bits: u16) -> bool {
	if bits >= 256 {
		return true
	}
	limit := types.u256_shl(types.u256_from_u64(1), u32(bits - 1))
	uv := types.U256{limbs = v.limbs}
	if types.i256_is_neg(v) {
		return types.u256_cmp(types.u256_neg_wrapping(uv), limit) <= 0
	}
	return types.u256_cmp(uv, limit) < 0
}

@(require_results)
validate_value :: proc(t: Abi_Type, v: Abi_Value, depth := 0) -> Error {
	if depth > MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	switch tv in t {
	case Type_Uint:
		vv, ok := v.(Val_Uint)
		if !ok {
			return .Type_Mismatch
		}
		if tv.bits >= 8 && tv.bits <= 256 && types.u256_bit_len(vv.value) > int(tv.bits) {
			return .Out_Of_Range
		}
	case Type_Int:
		vv, ok := v.(Val_Int)
		if !ok {
			return .Type_Mismatch
		}
		if tv.bits >= 8 && tv.bits <= 256 && !int_fits_bits(vv.value, tv.bits) {
			return .Out_Of_Range
		}
	case Type_Address:
		if _, ok := v.(Val_Address); !ok {
			return .Type_Mismatch
		}
	case Type_Bool:
		if _, ok := v.(Val_Bool); !ok {
			return .Type_Mismatch
		}
	case Type_Fixed_Bytes:
		vv, ok := v.(Val_Fixed_Bytes)
		if !ok {
			return .Type_Mismatch
		}
		if int(vv.len) != int(tv.len) {
			return .Invalid_Length
		}
	case Type_Bytes:
		if _, ok := v.(Val_Bytes); !ok {
			return .Type_Mismatch
		}
	case Type_String:
		if _, ok := v.(Val_String); !ok {
			return .Type_Mismatch
		}
	case Type_Fixed_Array:
		vv, ok := v.(Val_Array)
		if !ok {
			return .Type_Mismatch
		}
		if tv.elem == nil {
			return .Invalid_Type
		}
		if len(vv.items) != tv.len {
			return .Invalid_Length
		}
		for item in vv.items {
			if err := validate_value(tv.elem^, item, depth + 1); err != .None {
				return err
			}
		}
	case Type_Array:
		vv, ok := v.(Val_Array)
		if !ok {
			return .Type_Mismatch
		}
		if tv.elem == nil {
			return .Invalid_Type
		}
		for item in vv.items {
			if err := validate_value(tv.elem^, item, depth + 1); err != .None {
				return err
			}
		}
	case Type_Tuple:
		vv, ok := v.(Val_Tuple)
		if !ok {
			return .Type_Mismatch
		}
		if len(vv.fields) != len(tv.components) {
			return .Invalid_Length
		}
		for i in 0 ..< len(tv.components) {
			if err := validate_value(tv.components[i].type, vv.fields[i], depth + 1); err != .None {
				return err
			}
		}
	}
	return .None
}

@(require_results)
validate_params :: proc(param_types: []Abi_Type, values: []Abi_Value) -> Error {
	if len(param_types) != len(values) {
		return .Type_Mismatch
	}
	for i in 0 ..< len(param_types) {
		if err := validate_type(param_types[i]); err != .None {
			return err
		}
		if err := validate_value(param_types[i], values[i]); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
seq_head_bytes :: proc(param_types: []Abi_Type) -> (int, Error) {
	words := 0
	for t in param_types {
		hw := type_head_words(t)
		if hw > 0 && words > max(int) / hw - 1 {
			return 0, .Out_Of_Range
		}
		words += hw
	}
	if words > max(int) / WORD_BYTES {
		return 0, .Out_Of_Range
	}
	return words * WORD_BYTES, .None
}

// encode_composite_value encodes fixed-array, dynamic-array and
// tuple values (the composite cases of encode_value).
@(require_results)
encode_composite_value :: proc(t: Abi_Type, v: Abi_Value, out: ^[dynamic]u8, allocator := context.allocator) -> Error {
	switch tv in t {
	case Type_Fixed_Array:
		vv, ok := v.(Val_Array)
		if !ok {
			return .Type_Mismatch
		}
		if tv.elem == nil {
			return .Invalid_Type
		}
		if tv.len == 0 {
			return .None
		}
		if type_is_dynamic(tv.elem^) {
			tmp, terr := make_repeated_types(tv.elem^, tv.len, allocator)
			if terr != .None {
				return terr
			}
			err := encode_seq(tmp, vv.items, out, allocator)
			delete(tmp, allocator)
			return err
		}
		for item in vv.items {
			if err := encode_value(tv.elem^, item, out, allocator); err != .None {
				return err
			}
		}
		return .None
	case Type_Array:
		vv, ok := v.(Val_Array)
		if !ok {
			return .Type_Mismatch
		}
		if tv.elem == nil {
			return .Invalid_Type
		}
		if err := append_word_int(out, len(vv.items)); err != .None {
			return err
		}
		if type_is_dynamic(tv.elem^) {
			tmp, terr := make_repeated_types(tv.elem^, len(vv.items), allocator)
			if terr != .None {
				return terr
			}
			err := encode_seq(tmp, vv.items, out, allocator)
			delete(tmp, allocator)
			return err
		}
		for item in vv.items {
			if err := encode_value(tv.elem^, item, out, allocator); err != .None {
				return err
			}
		}
		return .None
	case Type_Tuple:
		vv, ok := v.(Val_Tuple)
		if !ok {
			return .Type_Mismatch
		}
		if type_is_dynamic(t) {
			tmp, terr := types_from_params(tv.components, allocator)
			if terr != .None {
				return terr
			}
			err := encode_seq(tmp, vv.fields, out, allocator)
			delete(tmp, allocator)
			return err
		}
		for i in 0 ..< len(tv.components) {
			if err := encode_value(tv.components[i].type, vv.fields[i], out, allocator); err != .None {
				return err
			}
		}
		return .None
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes, Type_Bytes, Type_String:
		return .None
	}
	return .None
}

// encode_value appends the encoding of v under type t to out. For
// dynamic types this is the tail encoding; the caller (encode_seq)
// owns offset bookkeeping. Assumes validate_value already passed.
@(require_results)
encode_value :: proc(t: Abi_Type, v: Abi_Value, out: ^[dynamic]u8, allocator := context.allocator) -> Error {
	switch tv in t {
	case Type_Uint:
		vv, ok := v.(Val_Uint)
		if !ok {
			return .Type_Mismatch
		}
		return append_word_u256(out, vv.value)
	case Type_Int:
		vv, ok := v.(Val_Int)
		if !ok {
			return .Type_Mismatch
		}
		return append_word_u256(out, types.U256{limbs = vv.value.limbs})
	case Type_Address:
		vv, ok := v.(Val_Address)
		if !ok {
			return .Type_Mismatch
		}
		if err := append_zeros_buf(out, 12); err != .None {
			return err
		}
		addr := vv.value
		return append_bytes_buf(out, addr[:])
	case Type_Bool:
		vv, ok := v.(Val_Bool)
		if !ok {
			return .Type_Mismatch
		}
		return append_word_u64(out, 1 if vv.value else 0)
	case Type_Fixed_Bytes:
		vv, ok := v.(Val_Fixed_Bytes)
		if !ok {
			return .Type_Mismatch
		}
		if err := append_bytes_buf(out, vv.data[:int(tv.len)]); err != .None {
			return err
		}
		return append_zeros_buf(out, WORD_BYTES - int(tv.len))
	case Type_Bytes:
		vv, ok := v.(Val_Bytes)
		if !ok {
			return .Type_Mismatch
		}
		if err := append_word_int(out, len(vv.data)); err != .None {
			return err
		}
		if err := append_bytes_buf(out, vv.data); err != .None {
			return err
		}
		pad := (WORD_BYTES - (len(vv.data) % WORD_BYTES)) % WORD_BYTES
		return append_zeros_buf(out, pad)
	case Type_String:
		vv, ok := v.(Val_String)
		if !ok {
			return .Type_Mismatch
		}
		if err := append_word_int(out, len(vv.value)); err != .None {
			return err
		}
		if err := append_bytes_buf(out, transmute([]u8)vv.value); err != .None {
			return err
		}
		pad := (WORD_BYTES - (len(vv.value) % WORD_BYTES)) % WORD_BYTES
		return append_zeros_buf(out, pad)
	case Type_Fixed_Array, Type_Array, Type_Tuple:
		return encode_composite_value(t, v, out, allocator)
	}
	return .None
}

// encode_seq encodes a tuple-like sequence: static values inline in
// the head, dynamic values as head offsets plus concatenated tails.
@(require_results)
encode_seq :: proc(param_types: []Abi_Type, values: []Abi_Value, out: ^[dynamic]u8, allocator := context.allocator) -> Error {
	head_bytes, herr := seq_head_bytes(param_types)
	if herr != .None {
		return herr
	}
	head: [dynamic]u8
	head.allocator = allocator
	defer delete(head)
	tail: [dynamic]u8
	tail.allocator = allocator
	defer delete(tail)
	offset := head_bytes
	for i in 0 ..< len(param_types) {
		if type_is_dynamic(param_types[i]) {
			mark := len(tail)
			if err := encode_value(param_types[i], values[i], &tail, allocator); err != .None {
				return err
			}
			if err := append_word_int(&head, offset); err != .None {
				return err
			}
			offset += len(tail) - mark
			if offset < 0 {
				return .Out_Of_Range
			}
		} else {
			if err := encode_value(param_types[i], values[i], &head, allocator); err != .None {
				return err
			}
		}
	}
	if err := append_bytes_buf(out, head[:]); err != .None {
		return err
	}
	return append_bytes_buf(out, tail[:])
}

// encode_params ABI-encodes values against param_types. The result is
// owned by the caller; release it with delete(result, allocator).
@(require_results)
encode_params :: proc(param_types: []Abi_Type, values: []Abi_Value, allocator := context.allocator) -> ([]u8, Error) {
	if err := validate_params(param_types, values); err != .None {
		return nil, err
	}
	buf: [dynamic]u8
	buf.allocator = allocator
	if err := encode_seq(param_types, values, &buf, allocator); err != .None {
		delete(buf)
		return nil, err
	}
	return finish_buf(buf, allocator)
}

// encode_call returns the 4-byte function selector for signature
// followed by encode_params(param_types, values).
@(require_results)
encode_call :: proc(signature: string, param_types: []Abi_Type, values: []Abi_Value, allocator := context.allocator) -> ([]u8, Error) {
	if err := validate_params(param_types, values); err != .None {
		return nil, err
	}
	buf: [dynamic]u8
	buf.allocator = allocator
	sel := function_selector(signature)
	if err := append_bytes_buf(&buf, sel[:]); err != .None {
		delete(buf)
		return nil, err
	}
	if err := encode_seq(param_types, values, &buf, allocator); err != .None {
		delete(buf)
		return nil, err
	}
	return finish_buf(buf, allocator)
}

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

// pack_array_elem encodes one array element with 32-byte padding:
// numeric/address/bool values get their full ABI word (left padding,
// sign extension for negative ints), bytesN right padding via the
// same word, and bytes/string raw contents right-padded to a
// multiple of 32 bytes, matching Solidity's packed array rules.
@(require_results)
pack_array_elem :: proc(t: Abi_Type, v: Abi_Value, out: ^[dynamic]u8, allocator := context.allocator) -> Error {
	if _, is_bytes := t.(Type_Bytes); is_bytes {
		vv, ok := v.(Val_Bytes)
		if !ok {
			return .Type_Mismatch
		}
		if err := append_bytes_buf(out, vv.data); err != .None {
			return err
		}
		pad := (WORD_BYTES - (len(vv.data) % WORD_BYTES)) % WORD_BYTES
		return append_zeros_buf(out, pad)
	}
	if _, is_string := t.(Type_String); is_string {
		vv, ok := v.(Val_String)
		if !ok {
			return .Type_Mismatch
		}
		if err := append_bytes_buf(out, transmute([]u8)vv.value); err != .None {
			return err
		}
		pad := (WORD_BYTES - (len(vv.value) % WORD_BYTES)) % WORD_BYTES
		return append_zeros_buf(out, pad)
	}
	return encode_value(t, v, out, allocator)
}

@(require_results)
pack_value :: proc(t: Abi_Type, v: Abi_Value, out: ^[dynamic]u8, allocator := context.allocator) -> Error {
	switch tv in t {
	case Type_Uint:
		vv, ok := v.(Val_Uint)
		if !ok {
			return .Type_Mismatch
		}
		nb := int(tv.bits) / 8
		be := types.u256_to_be_bytes(vv.value)
		return append_bytes_buf(out, be[WORD_BYTES - nb:])
	case Type_Int:
		vv, ok := v.(Val_Int)
		if !ok {
			return .Type_Mismatch
		}
		nb := int(tv.bits) / 8
		be := types.u256_to_be_bytes(types.U256{limbs = vv.value.limbs})
		return append_bytes_buf(out, be[WORD_BYTES - nb:])
	case Type_Address:
		vv, ok := v.(Val_Address)
		if !ok {
			return .Type_Mismatch
		}
		addr := vv.value
		return append_bytes_buf(out, addr[:])
	case Type_Bool:
		vv, ok := v.(Val_Bool)
		if !ok {
			return .Type_Mismatch
		}
		return append_byte_buf(out, 1 if vv.value else 0)
	case Type_Fixed_Bytes:
		vv, ok := v.(Val_Fixed_Bytes)
		if !ok {
			return .Type_Mismatch
		}
		return append_bytes_buf(out, vv.data[:int(tv.len)])
	case Type_Bytes:
		vv, ok := v.(Val_Bytes)
		if !ok {
			return .Type_Mismatch
		}
		return append_bytes_buf(out, vv.data)
	case Type_String:
		vv, ok := v.(Val_String)
		if !ok {
			return .Type_Mismatch
		}
		return append_bytes_buf(out, transmute([]u8)vv.value)
	case Type_Fixed_Array:
		vv, ok := v.(Val_Array)
		if !ok {
			return .Type_Mismatch
		}
		if tv.elem == nil {
			return .Invalid_Type
		}
		for item in vv.items {
			if err := pack_array_elem(tv.elem^, item, out, allocator); err != .None {
				return err
			}
		}
		return .None
	case Type_Array:
		vv, ok := v.(Val_Array)
		if !ok {
			return .Type_Mismatch
		}
		if tv.elem == nil {
			return .Invalid_Type
		}
		for item in vv.items {
			if err := pack_array_elem(tv.elem^, item, out, allocator); err != .None {
				return err
			}
		}
		return .None
	case Type_Tuple:
		return .Invalid_Type
	}
	return .None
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
	buf: [dynamic]u8
	buf.allocator = allocator
	for i in 0 ..< len(param_types) {
		if err := pack_value(param_types[i], values[i], &buf, allocator); err != .None {
			delete(buf)
			return nil, err
		}
	}
	return finish_buf(buf, allocator)
}
