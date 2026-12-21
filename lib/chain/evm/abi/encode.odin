package abi

import types "onaz:chain/evm/types"

// Standard Solidity ABI encoding: validation plus the public
// allocating and caller-buffer entry points. Encoding sizes the result
// first with checked arithmetic, then writes directly into the exact
// output slice or caller slice; no head/tail or repeated-type scratch
// allocation is made.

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

// encode_params ABI-encodes values against param_types. The result is
// owned by the caller; release it with delete(result, allocator).
@(require_results)
encode_params :: proc(param_types: []Abi_Type, values: []Abi_Value, allocator := context.allocator) -> ([]u8, Error) {
	if err := validate_params(param_types, values); err != .None {
		return nil, err
	}
	view := Seq_View{kind = .Types, types = param_types}
	size, serr := encode_seq_view_at(view, values, nil, 0, .Count, 0)
	if serr != .None {
		return nil, serr
	}
	out, oerr := make([]u8, size, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if _, werr := encode_seq_view_at(view, values, out, 0, .Write, 0); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// encode_params_buf writes the ABI encoding into dst without allocating
// and returns the written prefix. dst must hold the full encoding; a
// short buffer yields .Buffer_Too_Small.
@(require_results)
encode_params_buf :: proc(param_types: []Abi_Type, values: []Abi_Value, dst: []u8) -> ([]u8, Error) {
	if err := validate_params(param_types, values); err != .None {
		return nil, err
	}
	view := Seq_View{kind = .Types, types = param_types}
	size, serr := encode_seq_view_at(view, values, nil, 0, .Count, 0)
	if serr != .None {
		return nil, serr
	}
	if len(dst) < size {
		return nil, .Buffer_Too_Small
	}
	out := dst[:size]
	if _, werr := encode_seq_view_at(view, values, out, 0, .Write, 0); werr != .None {
		return nil, werr
	}
	return out, .None
}

@(private, require_results)
encode_call_prepare :: proc(
	param_types: []Abi_Type,
	values: []Abi_Value,
) -> (Seq_View, int, Error) {
	if verr := validate_params(param_types, values); verr != .None {
		return {}, 0, verr
	}
	view := Seq_View{kind = .Types, types = param_types}
	params_size, serr := encode_seq_view_at(view, values, nil, 0, .Count, 0)
	if serr != .None {
		return {}, 0, serr
	}
	total, terr := checked_add_pos(4, params_size)
	if terr != .None {
		return {}, 0, terr
	}
	return view, total, .None
}

@(private, require_results)
encode_call_write_at :: proc(
	selector: [4]u8,
	view: Seq_View,
	values: []Abi_Value,
	dst: []u8,
) -> Error {
	out := dst[:4]
	out[0] = selector[0]
	out[1] = selector[1]
	out[2] = selector[2]
	out[3] = selector[3]
	if _, werr := encode_seq_view_at(view, values, dst, 4, .Write, 0); werr != .None {
		return werr
	}
	return .None
}

// encode_call returns the 4-byte function selector for signature
// followed by encode_params(param_types, values).
@(require_results)
encode_call :: proc(signature: string, param_types: []Abi_Type, values: []Abi_Value, allocator := context.allocator) -> ([]u8, Error) {
	view, total, perr := encode_call_prepare(param_types, values)
	if perr != .None {
		return nil, perr
	}
	out, oerr := make([]u8, total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	sel := function_selector(signature)
	if werr := encode_call_write_at(sel, view, values, out); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// encode_call_selector builds calldata from an already-validated selector
// without hashing a signature; counting and writing are shared with encode_call.
@(require_results)
encode_call_selector :: proc(
	selector: [4]u8,
	param_types: []Abi_Type,
	values: []Abi_Value,
	allocator := context.allocator,
) -> ([]u8, Error) {
	view, total, perr := encode_call_prepare(param_types, values)
	if perr != .None {
		return nil, perr
	}
	out, oerr := make([]u8, total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if werr := encode_call_write_at(selector, view, values, out); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// encode_call_buf writes selector plus encoded arguments into dst
// without allocating and returns the written prefix.
@(require_results)
encode_call_buf :: proc(signature: string, param_types: []Abi_Type, values: []Abi_Value, dst: []u8) -> ([]u8, Error) {
	view, total, perr := encode_call_prepare(param_types, values)
	if perr != .None {
		return nil, perr
	}
	if len(dst) < total {
		return nil, .Buffer_Too_Small
	}
	sel := function_selector(signature)
	out := dst[:total]
	if werr := encode_call_write_at(sel, view, values, out); werr != .None {
		return nil, werr
	}
	return out, .None
}
