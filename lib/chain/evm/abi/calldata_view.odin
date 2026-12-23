package abi

import "base:runtime"
import types "onaz:chain/evm/types"

// Selector-aware calldata decoding over a borrowed sorted function index.
// On success function/inputs/names borrow the immutable index definitions while
// values are owned by the caller and released with calldata_view_destroy using
// the same allocator. Unknown selectors, ambiguous collisions and malformed
// calldata never guess a definition and return zero owned values.

Calldata_View_Status :: enum u8 {
	Ok,
	Unknown_Selector,
	Ambiguous_Selector,
	Invalid_Index,
	Malformed,
	Alloc_Failed,
}

Calldata_View :: struct {
	function: ^Abi_Function,
	inputs:   []Abi_Param,
	values:   []Abi_Value,
	selector: [4]u8,
	error:    Error,
}

@(private, require_results)
calldata_inputs_head_bytes :: proc(inputs: []Abi_Param) -> (int, Error) {
	words := 0
	for input in inputs {
		hw := type_head_words(input.type)
		if hw < 0 {
			return 0, .Invalid_Type
		}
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

@(private, require_results)
calldata_repeated_head_bytes :: proc(elem: Abi_Type, count: int) -> (int, Error) {
	if count < 0 {
		return 0, .Invalid_Length
	}
	words := type_head_words(elem)
	if words < 0 {
		return 0, .Invalid_Type
	}
	if words == 0 {
		return 0, .None
	}
	if count > max(int) / words {
		return 0, .Out_Of_Range
	}
	total_words := count * words
	if total_words > max(int) / WORD_BYTES {
		return 0, .Out_Of_Range
	}
	return total_words * WORD_BYTES, .None
}

@(private, require_results)
calldata_validate_dynamic_at :: proc(
	t: Abi_Type,
	data: []u8,
	pos: int,
	depth: int,
) -> (end: int, err: Error) {
	if depth > MAX_DEPTH {
		return 0, .Max_Depth_Exceeded
	}
	if pos < 0 || pos > len(data) {
		return 0, .Input_Too_Short
	}
	switch tv in t {
	case Type_Bytes, Type_String:
		if len(data) - pos < WORD_BYTES {
			return 0, .Input_Too_Short
		}
		n64, lerr := word_to_u64(data, pos)
		if lerr != .None {
			return 0, lerr
		}
		body := pos + WORD_BYTES
		remaining := len(data) - body
		if n64 > u64(remaining) {
			return 0, .Input_Too_Short
		}
		padded := ((n64 + u64(WORD_BYTES) - 1) / u64(WORD_BYTES)) * u64(WORD_BYTES)
		if padded > u64(remaining) {
			return 0, .Input_Too_Short
		}
		n := int(n64)
		pad := int(padded)
		if !bytes_all_zero(data[body + n:body + pad]) {
			return 0, .Invalid_Padding
		}
		return body + pad, .None
	case Type_Array:
		if len(data) - pos < WORD_BYTES {
			return 0, .Input_Too_Short
		}
		count64, lerr := word_to_u64(data, pos)
		if lerr != .None || count64 > u64(max(int)) {
			return 0, .Invalid_Length
		}
		if tv.elem == nil {
			return 0, .Invalid_Type
		}
		if cerr := check_repeated_count(tv.elem^, count64, data, pos + WORD_BYTES); cerr != .None {
			return 0, cerr
		}
		return calldata_validate_seq_repeated(tv.elem^, int(count64), data, pos + WORD_BYTES, depth + 1)
	case Type_Fixed_Array:
		if tv.elem == nil || tv.len < 0 {
			return 0, .Invalid_Type
		}
		if tv.len == 0 {
			return pos, .None
		}
		if cerr := check_repeated_count(tv.elem^, u64(tv.len), data, pos); cerr != .None {
			return 0, cerr
		}
		return calldata_validate_seq_repeated(tv.elem^, tv.len, data, pos, depth + 1)
	case Type_Tuple:
		return calldata_validate_seq_params(tv.components, data, pos, depth + 1)
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes:
		return 0, .Invalid_Type
	}
	return 0, .Invalid_Type
}

@(private, require_results)
calldata_validate_seq_repeated :: proc(
	elem: Abi_Type,
	count: int,
	data: []u8,
	base: int,
	depth: int,
) -> (end: int, err: Error) {
	if depth > MAX_DEPTH {
		return 0, .Max_Depth_Exceeded
	}
	if base < 0 || base > len(data) || count < 0 {
		return 0, .Input_Too_Short
	}
	if cerr := check_repeated_count(elem, u64(count), data, base); cerr != .None {
		return 0, cerr
	}
	head_bytes, herr := calldata_repeated_head_bytes(elem, count)
	if herr != .None {
		return 0, herr
	}
	if head_bytes > len(data) - base {
		return 0, .Input_Too_Short
	}
	tail := base + head_bytes
	if !type_is_dynamic(elem) {
		return tail, .None
	}
	cursor := base
	for _ in 0 ..< count {
		off_word, werr := read_word_bytes(data, cursor)
		if werr != .None {
			return 0, werr
		}
		off_v := types.u256_from_be_bytes(off_word)
		off64, terr := types.u256_to_u64(off_v)
		if terr != .None || off64 != u64(tail - base) {
			return 0, .Invalid_Offset
		}
		next, derr := calldata_validate_dynamic_at(elem, data, tail, depth)
		if derr != .None {
			return 0, derr
		}
		tail = next
		cursor += WORD_BYTES
	}
	return tail, .None
}

@(private, require_results)
calldata_validate_seq_params :: proc(
	inputs: []Abi_Param,
	data: []u8,
	base: int,
	depth: int,
) -> (end: int, err: Error) {
	if depth > MAX_DEPTH {
		return 0, .Max_Depth_Exceeded
	}
	if base < 0 || base > len(data) {
		return 0, .Input_Too_Short
	}
	head_bytes, herr := calldata_inputs_head_bytes(inputs)
	if herr != .None {
		return 0, herr
	}
	if head_bytes > len(data) - base {
		return 0, .Input_Too_Short
	}
	tail := base + head_bytes
	cursor := base
	for input in inputs {
		t := input.type
		if type_is_dynamic(t) {
			off_word, werr := read_word_bytes(data, cursor)
			if werr != .None {
				return 0, werr
			}
			off_v := types.u256_from_be_bytes(off_word)
			off64, terr := types.u256_to_u64(off_v)
			if terr != .None || off64 != u64(tail - base) {
				return 0, .Invalid_Offset
			}
			next, derr := calldata_validate_dynamic_at(t, data, tail, depth)
			if derr != .None {
				return 0, derr
			}
			tail = next
			cursor += WORD_BYTES
		} else {
			cursor += type_head_words(t) * WORD_BYTES
		}
	}
	return tail, .None
}

@(private, require_results)
calldata_validate_layout :: proc(inputs: []Abi_Param, data: []u8, base: int) -> Error {
	end, err := calldata_validate_seq_params(inputs, data, base, 0)
	if err != .None {
		return err
	}
	if end != len(data) {
		return .Invalid_Length
	}
	return .None
}

@(private, require_results)
calldata_decode_inputs :: proc(
	inputs: []Abi_Param,
	data: []u8,
	base: int,
	allocator: runtime.Allocator,
) -> ([]Abi_Value, Error) {
	for input in inputs {
		if err := validate_type(input.type); err != .None {
			return nil, err
		}
	}
	head_bytes, herr := calldata_inputs_head_bytes(inputs)
	if herr != .None {
		return nil, herr
	}
	if base < 0 || base > len(data) || head_bytes > len(data) - base {
		return nil, .Input_Too_Short
	}
	if lerr := calldata_validate_layout(inputs, data, base); lerr != .None {
		return nil, lerr
	}
	if len(inputs) == 0 {
		return nil, .None
	}
	out, oerr := make([]Abi_Value, len(inputs), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	head_end := base + head_bytes
	cursor := base
	budget := Decode_Budget{}
	for input, i in inputs {
		t := input.type
		if type_is_dynamic(t) {
			off_word, werr := read_word_bytes(data, cursor)
			if werr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, werr
			}
			off_v := types.u256_from_be_bytes(off_word)
			off64, terr := types.u256_to_u64(off_v)
			if terr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, .Invalid_Offset
			}
			if off64 % WORD_BYTES != 0 || off64 > u64(len(data) - base) {
				destroy_partial_values(out, i, allocator)
				return nil, .Invalid_Offset
			}
			target := base + int(off64)
			if target < head_end {
				destroy_partial_values(out, i, allocator)
				return nil, .Invalid_Offset
			}
			val, derr := decode_value_at_budget(t, data, target, allocator, 0, &budget)
			if derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			out[i] = val
			cursor += WORD_BYTES
		} else {
			val, derr := decode_value_at_budget(t, data, cursor, allocator, 0, &budget)
			if derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			out[i] = val
			cursor += type_head_words(t) * WORD_BYTES
		}
	}
	return out, .None
}

@(private, require_results)
calldata_status_from_lookup :: proc(status: Selector_Status) -> Calldata_View_Status {
	switch status {
	case .Unknown:
		return .Unknown_Selector
	case .Ambiguous:
		return .Ambiguous_Selector
	case .Found:
		return .Ok
	case .Invalid_Selector:
		return .Malformed
	case .Invalid_Definition, .Invalid_Index, .Buffer_Too_Small, .Aliasing:
		return .Invalid_Index
	}
	return .Invalid_Index
}

// calldata_view_decode resolves calldata's 4-byte selector in index, then
// strictly decodes arguments with existing ABI value decoding. Borrowed
// function/inputs remain valid while index.definitions are alive and unchanged;
// values are owned and must be released with calldata_view_destroy.
@(require_results)
calldata_view_decode :: proc(
	index: ^Function_Selector_Index,
	calldata: []u8,
	allocator := context.allocator,
) -> (Calldata_View, Calldata_View_Status) {
	if len(calldata) < SELECTOR_BYTES {
		return Calldata_View{error = .Input_Too_Short}, .Malformed
	}
	fn, lookup := selector_index_lookup_function(index, calldata[:SELECTOR_BYTES])
	if lookup != .Found {
		status := calldata_status_from_lookup(lookup)
		err: Error = .None
		if status == .Malformed {
			err = .Selector_Mismatch
		}
		return Calldata_View{error = err}, status
	}
	values, derr := calldata_decode_inputs(fn.inputs, calldata, SELECTOR_BYTES, allocator)
	if derr != .None {
		status: Calldata_View_Status = .Malformed
		if derr == .Alloc_Failed {
			status = .Alloc_Failed
		}
		return Calldata_View{error = derr}, status
	}
	selector: [4]u8
	for i in 0 ..< SELECTOR_BYTES {
		selector[i] = calldata[i]
	}
	return Calldata_View{
		function = fn,
		inputs   = fn.inputs,
		values   = values,
		selector = selector,
	}, .Ok
}

// calldata_view_param_name returns a borrowed parameter name from the resolved
// function definition, or false for a zero view or out-of-range ordinal.
@(require_results)
calldata_view_param_name :: proc(view: ^Calldata_View, ordinal: int) -> (string, bool) {
	if view == nil || view.function == nil || ordinal < 0 || ordinal >= len(view.inputs) {
		return "", false
	}
	return view.inputs[ordinal].name, true
}

// calldata_view_destroy releases owned decoded values and zeroes the view;
// borrowed index definitions and input names are not freed.
calldata_view_destroy :: proc(view: ^Calldata_View, allocator := context.allocator) {
	if view == nil {
		return
	}
	if len(view.values) > 0 {
		values_destroy(view.values, allocator)
	}
	view^ = {}
}
