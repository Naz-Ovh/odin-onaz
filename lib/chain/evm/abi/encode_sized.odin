package abi

import types "onaz:chain/evm/types"

// Validating size pass shared by encode_params and encode_call. It validates
// types and values in the same order as validate_params while accumulating
// the exact encoded size, so the caller skips a second Count traversal.

@(private)
sized_add :: #force_inline proc(total: ^int, delta: int, overflow: ^bool) {
	if overflow^ {
		return
	}
	if delta < 0 || total^ > max(int) - delta {
		overflow^ = true
		return
	}
	total^ += delta
}

@(private, require_results)
sized_padded :: #force_inline proc(n: int) -> (int, bool) {
	rem := n % WORD_BYTES
	if rem == 0 {
		return n, false
	}
	extra := WORD_BYTES - rem
	if n > max(int) - extra {
		return 0, true
	}
	return n + extra, false
}

// validate_value_sized validates one value like validate_value and returns its
// encoded span (or dynamic tail span) plus whether the type is dynamic.
@(private, require_results)
validate_value_sized :: proc(
	t: ^Abi_Type,
	v: ^Abi_Value,
	depth: int,
	overflow: ^bool,
) -> (span: int, dyn: bool, err: Error) {
	if depth > MAX_DEPTH {
		return 0, false, .Max_Depth_Exceeded
	}
	switch tv in t^ {
	case Type_Uint:
		vv, ok := v^.(Val_Uint)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		if tv.bits >= 8 && tv.bits < 256 && types.u256_bit_len(vv.value) > int(tv.bits) {
			return 0, false, .Out_Of_Range
		}
		return 32, false, .None
	case Type_Int:
		vv, ok := v^.(Val_Int)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		if tv.bits >= 8 && tv.bits <= 256 && !int_fits_bits(vv.value, tv.bits) {
			return 0, false, .Out_Of_Range
		}
		return 32, false, .None
	case Type_Address:
		if _, ok := v^.(Val_Address); !ok {
			return 0, false, .Type_Mismatch
		}
		return 32, false, .None
	case Type_Bool:
		if _, ok := v^.(Val_Bool); !ok {
			return 0, false, .Type_Mismatch
		}
		return 32, false, .None
	case Type_Fixed_Bytes:
		vv, ok := v^.(Val_Fixed_Bytes)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		if int(vv.len) != int(tv.len) {
			return 0, false, .Invalid_Length
		}
		return 32, false, .None
	case Type_Bytes:
		vv, ok := v^.(Val_Bytes)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		padded, pov := sized_padded(len(vv.data))
		if pov {
			overflow^ = true
			return 0, true, .None
		}
		total := 0
		sized_add(&total, 32, overflow)
		sized_add(&total, padded, overflow)
		return total, true, .None
	case Type_String:
		vv, ok := v^.(Val_String)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		padded, pov := sized_padded(len(vv.value))
		if pov {
			overflow^ = true
			return 0, true, .None
		}
		total := 0
		sized_add(&total, 32, overflow)
		sized_add(&total, padded, overflow)
		return total, true, .None
	case Type_Fixed_Array:
		vv, ok := v^.(Val_Array)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		if tv.elem == nil {
			return 0, false, .Invalid_Type
		}
		if len(vv.items) != tv.len {
			return 0, false, .Invalid_Length
		}
		if tv.len == 0 {
			return 0, false, .None
		}
		elem_dyn, _ := type_traits_ptr(tv.elem)
		total := 0
		for i in 0 ..< len(vv.items) {
			child_span, child_dyn, cerr := validate_value_sized(tv.elem, &vv.items[i], depth + 1, overflow)
			if cerr != .None {
				return 0, false, cerr
			}
			if child_dyn {
				sized_add(&total, 32, overflow)
			}
			sized_add(&total, child_span, overflow)
		}
		return total, elem_dyn, .None
	case Type_Array:
		vv, ok := v^.(Val_Array)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		if tv.elem == nil {
			return 0, false, .Invalid_Type
		}
		total := 0
		sized_add(&total, 32, overflow)
		for i in 0 ..< len(vv.items) {
			child_span, child_dyn, cerr := validate_value_sized(tv.elem, &vv.items[i], depth + 1, overflow)
			if cerr != .None {
				return 0, false, cerr
			}
			if child_dyn {
				sized_add(&total, 32, overflow)
			}
			sized_add(&total, child_span, overflow)
		}
		return total, true, .None
	case Type_Tuple:
		vv, ok := v^.(Val_Tuple)
		if !ok {
			return 0, false, .Type_Mismatch
		}
		if len(vv.fields) != len(tv.components) {
			return 0, false, .Invalid_Length
		}
		total := 0
		is_dyn := false
		for i in 0 ..< len(tv.components) {
			child_span, child_dyn, cerr := validate_value_sized(&tv.components[i].type, &vv.fields[i], depth + 1, overflow)
			if cerr != .None {
				return 0, false, cerr
			}
			if child_dyn {
				is_dyn = true
				sized_add(&total, 32, overflow)
			}
			sized_add(&total, child_span, overflow)
		}
		return total, is_dyn, .None
	}
	return 0, false, .None
}

// validate_params_sized_raw validates params and accumulates their encoded size.
@(private, require_results)
validate_params_sized_raw :: proc(param_types: []Abi_Type, values: []Abi_Value) -> (size: int, overflow: bool, err: Error) {
	if len(param_types) != len(values) {
		return 0, false, .Type_Mismatch
	}
	total := 0
	ovf := false
	for i in 0 ..< len(param_types) {
		if terr := validate_type_ptr(&param_types[i], 0); terr != .None {
			return 0, false, terr
		}
		span, dyn, verr := validate_value_sized(&param_types[i], &values[i], 0, &ovf)
		if verr != .None {
			return 0, false, verr
		}
		if dyn {
			sized_add(&total, 32, &ovf)
		}
		sized_add(&total, span, &ovf)
	}
	return total, ovf, .None
}

// validate_params_sized validates param_types and values and returns the
// exact encode_params size; validation errors keep validate_params order.
@(require_results)
validate_params_sized :: proc(param_types: []Abi_Type, values: []Abi_Value) -> (int, Error) {
	size, overflow, err := validate_params_sized_raw(param_types, values)
	if err != .None {
		return 0, err
	}
	if overflow {
		return 0, .Out_Of_Range
	}
	return size, .None
}
