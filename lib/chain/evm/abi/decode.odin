package abi

import types "onaz:chain/evm/types"

// Strict Solidity ABI decoding: bounds-checked offsets and lengths,
// canonical padding checks (address/bool/uintN/intN/bytesN), and
// zero-length fixed arrays treated as static. Every partial result
// is destroyed on error paths so callers never leak.

// Per-decode work budgets. Every decoded value consumes one element;
// zero-width values (empty tuples and zero-length fixed arrays) also
// consume the zero-width budget. Zero-width values occupy no input
// bytes, so without these caps a tiny payload could expand without
// bound through nested arrays or tuples.
MAX_DECODE_VALUES :: 1_048_576
MAX_ZERO_WIDTH_VALUES :: 1024

@(private)
Decode_Budget :: struct {
	values:     int,
	zero_width: int,
}

@(private, require_results)
type_is_zero_width :: proc(t: Abi_Type) -> bool {
	return !type_is_dynamic(t) && type_head_words(t) == 0
}

@(private, require_results)
decode_budget_consume :: proc(b: ^Decode_Budget, t: Abi_Type) -> bool {
	zw := type_is_zero_width(t)
	if b.values >= MAX_DECODE_VALUES || (zw && b.zero_width >= MAX_ZERO_WIDTH_VALUES) {
		return false
	}
	b.values += 1
	if zw {
		b.zero_width += 1
	}
	return true
}

@(private, require_results)
decode_budget_allows_repeat :: proc(b: ^Decode_Budget, count: int, elem: Abi_Type) -> bool {
	if count < 0 || count > MAX_DECODE_VALUES - b.values {
		return false
	}
	if type_is_zero_width(elem) && count > MAX_ZERO_WIDTH_VALUES - b.zero_width {
		return false
	}
	return true
}

@(require_results)
read_word_bytes :: proc(data: []u8, pos: int) -> ([32]u8, Error) {
	out: [32]u8
	if pos < 0 || pos > len(data) || len(data) - pos < WORD_BYTES {
		return out, .Input_Too_Short
	}
	copy(out[:], data[pos:pos + WORD_BYTES])
	return out, .None
}

@(require_results)
word_to_u64 :: proc(data: []u8, pos: int) -> (u64, Error) {
	word, err := read_word_bytes(data, pos)
	if err != .None {
		return 0, err
	}
	v := types.u256_from_be_bytes(word)
	n, terr := types.u256_to_u64(v)
	if terr != .None {
		return 0, .Invalid_Length
	}
	return n, .None
}

@(private)
bytes_all_zero :: proc(data: []u8) -> bool {
	for b in data {
		if b != 0 {
			return false
		}
	}
	return true
}

@(private)
destroy_partial_values :: proc(vals: []Abi_Value, count: int, allocator := context.allocator) {
	for i in 0 ..< count {
		value_destroy(&vals[i], allocator)
	}
	if len(vals) > 0 {
		delete(vals, allocator)
	}
}

// decode_seq decodes a tuple-like sequence whose head block starts
// at base in data. type_depth is the nesting depth of the element
// types (0 at the top level) for MAX_DEPTH enforcement.
@(require_results)
decode_seq :: proc(param_types: []Abi_Type, data: []u8, base: int, allocator := context.allocator, type_depth := 0) -> ([]Abi_Value, Error) {
	budget := Decode_Budget{}
	return decode_seq_budget(param_types, data, base, allocator, type_depth, &budget)
}

@(private, require_results)
decode_seq_budget :: proc(param_types: []Abi_Type, data: []u8, base: int, allocator := context.allocator, type_depth := 0, budget: ^Decode_Budget = nil) -> ([]Abi_Value, Error) {
	if type_depth > MAX_DEPTH {
		return nil, .Max_Depth_Exceeded
	}
	if budget == nil {
		return nil, .Invalid_Type
	}
	head_bytes, herr := seq_head_bytes(param_types)
	if herr != .None {
		return nil, .Invalid_Length
	}
	if base < 0 || base > len(data) || head_bytes > len(data) - base {
		return nil, .Input_Too_Short
	}
	if len(param_types) == 0 {
		return nil, .None
	}
	out, oerr := make([]Abi_Value, len(param_types), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	head_end := base + head_bytes
	cursor := base
	for i in 0 ..< len(param_types) {
		t := param_types[i]
		if type_is_dynamic(t) {
			off_v_word, werr := read_word_bytes(data, cursor)
			if werr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, werr
			}
			off_v := types.u256_from_be_bytes(off_v_word)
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
			val, derr := decode_value_at_budget(t, data, target, allocator, type_depth, budget)
			if derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			out[i] = val
			cursor += WORD_BYTES
		} else {
			val, derr := decode_value_at_budget(t, data, cursor, allocator, type_depth, budget)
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

// decode_len_prefixed_bytes decodes a bytes/string tail at pos:
// a length word, the payload, and zero right-padding to a 32-byte
// multiple (the padding bytes must be present).
@(require_results)
decode_len_prefixed_bytes :: proc(data: []u8, pos: int, allocator := context.allocator) -> ([]u8, Error) {
	n64, lerr := word_to_u64(data, pos)
	if lerr != .None {
		return nil, lerr
	}
	body_start := pos + WORD_BYTES
	if body_start > len(data) {
		return nil, .Input_Too_Short
	}
	remaining := len(data) - body_start
	if n64 > u64(remaining) {
		return nil, .Input_Too_Short
	}
	n := int(n64)
	padded64 := ((n64 + u64(WORD_BYTES - 1)) / u64(WORD_BYTES)) * u64(WORD_BYTES)
	if padded64 > u64(remaining) {
		return nil, .Input_Too_Short
	}
	padded := int(padded64)
	if !bytes_all_zero(data[body_start + n:body_start + padded]) {
		return nil, .Invalid_Padding
	}
	return clone_bytes(data[body_start:body_start + n], allocator)
}

// check_repeated_count bounds-checks a repeated-element count
// against the bytes available from seq_pos before any allocation:
// dynamic elements need one head word each, static elements need
// their head words, and zero-width elements are capped so a tiny
// input cannot force a huge allocation.
@(require_results)
check_repeated_count :: proc(elem: Abi_Type, count: u64, data: []u8, seq_pos: int) -> Error {
	if seq_pos < 0 || seq_pos > len(data) {
		return .Input_Too_Short
	}
	words := type_head_words(elem)
	if words < 0 || words > max(int) / WORD_BYTES {
		return .Invalid_Length
	}
	if words == 0 {
		if count > MAX_ZERO_WIDTH_VALUES {
			return .Invalid_Length
		}
		return .None
	}
	per_elem := u64(words * WORD_BYTES)
	remaining := u64(len(data) - seq_pos)
	if count > remaining / per_elem {
		return .Input_Too_Short
	}
	return .None
}

// decode_composite_at decodes fixed-array, dynamic-array and
// tuple values at pos. It validates t at depth before decoding; the
// internal budget path relies on that one entry check.
@(require_results)
decode_composite_at :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0) -> (Abi_Value, Error) {
	if verr := validate_type(t, depth); verr != .None {
		return {}, verr
	}
	budget := Decode_Budget{}
	return decode_composite_at_budget(t, data, pos, allocator, depth, &budget)
}

@(private, require_results)
decode_composite_at_budget :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0, budget: ^Decode_Budget = nil) -> (Abi_Value, Error) {
	if budget == nil {
		return {}, .Invalid_Type
	}
	switch tv in t {
	case Type_Fixed_Array:
		if tv.len == 0 {
			return Val_Array{items = nil}, .None
		}
		if cerr := check_repeated_count(tv.elem^, u64(tv.len), data, pos); cerr != .None {
			return {}, cerr
		}
		if !decode_budget_allows_repeat(budget, tv.len, tv.elem^) {
			return {}, .Invalid_Length
		}
		tmp, terr := make_repeated_types(tv.elem^, tv.len, allocator)
		if terr != .None {
			return {}, terr
		}
		vals, derr := decode_seq_budget(tmp, data, pos, allocator, depth + 1, budget)
		delete(tmp, allocator)
		if derr != .None {
			return {}, derr
		}
		return Val_Array{items = vals}, .None
	case Type_Array:
		n64, lerr := word_to_u64(data, pos)
		if lerr != .None {
			return {}, lerr
		}
		if n64 > u64(max(int)) {
			return {}, .Invalid_Length
		}
		if cerr := check_repeated_count(tv.elem^, n64, data, pos + WORD_BYTES); cerr != .None {
			return {}, cerr
		}
		if !decode_budget_allows_repeat(budget, int(n64), tv.elem^) {
			return {}, .Invalid_Length
		}
		tmp, terr := make_repeated_types(tv.elem^, int(n64), allocator)
		if terr != .None {
			return {}, terr
		}
		vals, derr := decode_seq_budget(tmp, data, pos + WORD_BYTES, allocator, depth + 1, budget)
		delete(tmp, allocator)
		if derr != .None {
			return {}, derr
		}
		return Val_Array{items = vals}, .None
	case Type_Tuple:
		tmp, terr := types_from_params(tv.components, allocator)
		if terr != .None {
			return {}, terr
		}
		vals, derr := decode_seq_budget(tmp, data, pos, allocator, depth + 1, budget)
		delete(tmp, allocator)
		if derr != .None {
			return {}, derr
		}
		return Val_Tuple{fields = vals}, .None
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes, Type_Bytes, Type_String:
		return {}, .Invalid_Type
	}
	return {}, .Invalid_Type
}

// decode_value_at decodes the value of type t whose encoding starts
// at pos in data (for dynamic types pos is the tail location).
@(require_results)
decode_value_at :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0) -> (Abi_Value, Error) {
	budget := Decode_Budget{}
	return decode_value_at_budget(t, data, pos, allocator, depth, &budget)
}

@(private, require_results)
decode_value_at_budget :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0, budget: ^Decode_Budget = nil) -> (Abi_Value, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	if verr := validate_type(t, depth); verr != .None {
		return {}, verr
	}
	if budget == nil {
		return {}, .Invalid_Type
	}
	if !decode_budget_consume(budget, t) {
		return {}, .Invalid_Length
	}
	switch tv in t {
	case Type_Uint:
		word, werr := read_word_bytes(data, pos)
		if werr != .None {
			return {}, werr
		}
		unused := WORD_BYTES - int(tv.bits) / 8
		if !bytes_all_zero(word[:unused]) {
			return {}, .Invalid_Padding
		}
		return Val_Uint{value = types.u256_from_be_bytes(word)}, .None
	case Type_Int:
		word, werr := read_word_bytes(data, pos)
		if werr != .None {
			return {}, werr
		}
		if tv.bits < 256 {
			low_idx := WORD_BYTES - int(tv.bits) / 8
			want: u8 = 0xFF if (word[low_idx] >> 7) & 1 == 1 else 0
			for i in 0 ..< low_idx {
				if word[i] != want {
					return {}, .Invalid_Padding
				}
			}
		}
		return Val_Int{value = types.I256{limbs = types.u256_from_be_bytes(word).limbs}}, .None
	case Type_Address:
		word, werr := read_word_bytes(data, pos)
		if werr != .None {
			return {}, werr
		}
		if !bytes_all_zero(word[:12]) {
			return {}, .Invalid_Padding
		}
		addr: types.Address
		copy(addr[:], word[12:])
		return Val_Address{value = addr}, .None
	case Type_Bool:
		word, werr := read_word_bytes(data, pos)
		if werr != .None {
			return {}, werr
		}
		if !bytes_all_zero(word[:31]) {
			return {}, .Invalid_Padding
		}
		if word[31] > 1 {
			return {}, .Invalid_Bool
		}
		return Val_Bool{value = word[31] == 1}, .None
	case Type_Fixed_Bytes:
		word, werr := read_word_bytes(data, pos)
		if werr != .None {
			return {}, werr
		}
		n := int(tv.len)
		if !bytes_all_zero(word[n:]) {
			return {}, .Invalid_Padding
		}
		return Val_Fixed_Bytes{data = word, len = tv.len}, .None
	case Type_Bytes:
		raw, derr := decode_len_prefixed_bytes(data, pos, allocator)
		if derr != .None {
			return {}, derr
		}
		return Val_Bytes{data = raw}, .None
	case Type_String:
		raw, derr := decode_len_prefixed_bytes(data, pos, allocator)
		if derr != .None {
			return {}, derr
		}
		return Val_String{value = string(raw)}, .None
	case Type_Fixed_Array, Type_Array, Type_Tuple:
		return decode_composite_at_budget(t, data, pos, allocator, depth, budget)
	}
	return {}, .Invalid_Type
}

// decode_params strictly decodes data against param_types. The
// returned slice and every nested value are owned by the caller;
// release them with values_destroy. On error nothing is returned
// and no allocation is leaked.
@(require_results)
decode_params :: proc(param_types: []Abi_Type, data: []u8, allocator := context.allocator) -> ([]Abi_Value, Error) {
	for t in param_types {
		if err := validate_type(t); err != .None {
			return nil, err
		}
	}
	budget := Decode_Budget{}
	return decode_seq_budget(param_types, data, 0, allocator, 0, &budget)
}

// decode_call verifies the 4-byte selector of calldata and decodes
// the argument block after it (offsets are relative to that block).
@(require_results)
decode_call :: proc(selector: [4]u8, param_types: []Abi_Type, calldata: []u8, allocator := context.allocator) -> ([]Abi_Value, Error) {
	if len(calldata) < 4 {
		return nil, .Input_Too_Short
	}
	actual: [4]u8
	copy(actual[:], calldata[:4])
	if actual != selector {
		return nil, .Selector_Mismatch
	}
	for t in param_types {
		if err := validate_type(t); err != .None {
			return nil, err
		}
	}
	budget := Decode_Budget{}
	return decode_seq_budget(param_types, calldata, 4, allocator, 0, &budget)
}
