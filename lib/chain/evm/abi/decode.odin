package abi

import "base:intrinsics"
import "base:runtime"
import "core:encoding/endian"
import math_bits "core:math/bits"
import types "onaz:chain/evm/types"

// Strict Solidity ABI decoding: bounds-checked offsets and lengths,
// canonical padding checks (address/bool/uintN/intN/bytesN), and
// zero-length fixed arrays treated as static. Every partial result
// is destroyed on error paths so callers never leak. Public entry
// points validate their types once; the budget path relies on that.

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

@(private)
Decode_Traits :: struct {
	dyn:        bool,
	head_words: int,
}

// type_traits_ptr computes type_is_dynamic and type_head_words in one walk.
@(private, require_results)
type_traits_ptr :: #force_inline proc(t: ^Abi_Type) -> (is_dynamic: bool, head_words: int) {
	switch &v in t^ {
	case Type_Bytes, Type_String, Type_Array:
		return true, 1
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes:
		return false, 1
	case Type_Fixed_Array, Type_Tuple:
		return type_traits_composite(t)
	}
	return false, 1
}

// type_traits_composite walks fixed arrays and tuples for type_traits_ptr.
@(private, require_results)
type_traits_composite :: proc(t: ^Abi_Type) -> (is_dynamic: bool, head_words: int) {
	switch &v in t^ {
	case Type_Bytes, Type_String, Type_Array:
		return true, 1
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes:
		return false, 1
	case Type_Fixed_Array:
		if v.len == 0 || v.elem == nil {
			return false, 0
		}
		ed, ew := type_traits_ptr(v.elem)
		if ed {
			return true, 1
		}
		if ew > 0 && v.len > max(int) / ew {
			return false, max(int)
		}
		return false, ew * v.len
	case Type_Tuple:
		total := 0
		overflow := false
		for i in 0 ..< len(v.components) {
			cd, cw := type_traits_ptr(&v.components[i].type)
			if cd {
				return true, 1
			}
			if !overflow {
				if cw > 0 && total > max(int) - cw {
					overflow = true
					total = max(int)
				} else {
					total += cw
				}
			}
		}
		return false, total
	}
	return false, 1
}

// type_traits is type_traits_ptr for callers that hold the type by value.
@(private, require_results)
type_traits :: #force_inline proc(t: Abi_Type) -> (bool, int) {
	tt := t
	return type_traits_ptr(&tt)
}

// SMALL_SEQ_TRAITS is how many element layouts are cached on the stack.
@(private)
SMALL_SEQ_TRAITS :: 8

@(private, require_results)
decode_budget_consume :: #force_inline proc(b: ^Decode_Budget, zero_width: bool) -> bool {
	if b.values >= MAX_DECODE_VALUES || (zero_width && b.zero_width >= MAX_ZERO_WIDTH_VALUES) {
		return false
	}
	b.values += 1
	if zero_width {
		b.zero_width += 1
	}
	return true
}

@(private, require_results)
decode_budget_allows_repeat :: proc(b: ^Decode_Budget, count: int, zero_width: bool) -> bool {
	if count < 0 || count > MAX_DECODE_VALUES - b.values {
		return false
	}
	if zero_width && count > MAX_ZERO_WIDTH_VALUES - b.zero_width {
		return false
	}
	return true
}

@(require_results)
read_word_bytes :: #force_inline proc(data: []u8, pos: int) -> ([32]u8, Error) {
	out: [32]u8
	if pos < 0 || pos > len(data) || len(data) - pos < WORD_BYTES {
		return out, .Input_Too_Short
	}
	copy(out[:], data[pos:pos + WORD_BYTES])
	return out, .None
}

// word_to_u64 reads a word that must fit u64; non-zero top bytes are Invalid_Length.
@(require_results)
word_to_u64 :: #force_inline proc(data: []u8, pos: int) -> (u64, Error) {
	p, werr := word_window(data, pos)
	if werr != .None {
		return 0, werr
	}
	// p addresses 32 bytes from word_window; top 24 bytes must be zero, low 8
	// are big-endian; unaligned_load accepts any alignment.
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 8)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 16)) != 0 {
		return 0, .Invalid_Length
	}
	return math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24))), .None
}

// read_offset_word reads a dynamic offset word: top 24 zero, low 8 big-endian.
@(private, require_results)
read_offset_word :: #force_inline proc(data: []u8, pos: int) -> (u64, Error) {
	p, werr := word_window(data, pos)
	if werr != .None {
		return 0, werr
	}
	// p addresses 32 bytes from word_window; offsets must fit u64; unaligned loads.
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 8)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 16)) != 0 {
		return 0, .Invalid_Offset
	}
	return math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24))), .None
}

// load_u256_at loads 32 bytes at p (proven readable by word_window) as a U256.
@(private, require_results)
load_u256_at :: #force_inline proc(p: uintptr) -> types.U256 {
	// p addresses 32 readable bytes; four big-endian limb loads, any alignment.
	return types.U256{limbs = {
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 16))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 8))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p))),
	}}
}

// decode_uint_word_into reads one uintN word with padding validation.
@(private, require_results)
decode_uint_word_into :: #force_inline proc(data: []u8, pos: int, bits: u16, out: ^Abi_Value) -> Error {
	p, werr := word_window(data, pos)
	if werr != .None {
		return werr
	}
	u := load_u256_at(p)
	unused := WORD_BYTES - int(bits) / 8
	if unused > 0 && !word_high_zero(u, unused) {
		return .Invalid_Padding
	}
	out^ = Val_Uint{value = u}
	return .None
}

// decode_address_word_into reads one address word with padding validation.
@(private, require_results)
decode_address_word_into :: #force_inline proc(data: []u8, pos: int, out: ^Abi_Value) -> Error {
	p, werr := word_window(data, pos)
	if werr != .None {
		return werr
	}
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u32)(p + 8)) != 0 {
		return .Invalid_Padding
	}
	out^ = Val_Address{value = (^types.Address)(p + 12)^}
	return .None
}

// bytes_all_zero checks a slice bytewise in 8-byte chunks.
// #no_bounds_check proof: each 8-byte read is guarded by i + 8 <= n, and the
// tail loop by i < n; unaligned_load handles any slice alignment.
@(private, require_results)
bytes_all_zero :: #force_inline proc(data: []u8) -> bool #no_bounds_check {
	n := len(data)
	i := 0
	for ; i + 8 <= n; i += 8 {
		if endian.unchecked_get_u64le(data[i:]) != 0 {
			return false
		}
	}
	for ; i < n; i += 1 {
		if data[i] != 0 {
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
	delete(vals, allocator)
}

// decode_seq decodes a tuple-like sequence whose head block starts
// at base in data. type_depth is the nesting depth of the element
// types (0 at the top level) for MAX_DEPTH enforcement.
@(require_results)
decode_seq :: proc(param_types: []Abi_Type, data: []u8, base: int, allocator := context.allocator, type_depth := 0) -> ([]Abi_Value, Error) {
	for i in 0 ..< len(param_types) {
		if err := validate_type(param_types[i], type_depth); err != .None {
			return nil, err
		}
	}
	budget := Decode_Budget{}
	return decode_seq_inner(param_types, nil, data, base, allocator, type_depth, &budget)
}

// seq_type_ptr returns the element type of a sequence view without copying.
@(private, require_results)
seq_type_ptr :: #force_inline proc(seq_types: []Abi_Type, seq_params: []Abi_Param, use_params: bool, i: int) -> ^Abi_Type {
	if use_params {
		return &seq_params[i].type
	}
	return &seq_types[i]
}

// decode_seq_inner decodes one head/tail sequence of types or params.
// The caller has validated the types and owns budget.
@(private, require_results)
decode_seq_inner :: proc(
	seq_types: []Abi_Type,
	seq_params: []Abi_Param,
	data: []u8,
	base: int,
	allocator: runtime.Allocator,
	type_depth: int,
	budget: ^Decode_Budget,
) -> ([]Abi_Value, Error) {
	if type_depth > MAX_DEPTH {
		return nil, .Max_Depth_Exceeded
	}
	if budget == nil {
		return nil, .Invalid_Type
	}
	use_params := len(seq_params) > 0
	count := len(seq_types)
	if use_params {
		count = len(seq_params)
	}
	small := count <= SMALL_SEQ_TRAITS
	// Plain array; entries below count are written before read.
	traits: [SMALL_SEQ_TRAITS]Decode_Traits = ---
	words := 0
	for i in 0 ..< count {
		t := seq_type_ptr(seq_types, seq_params, use_params, i)
		hw := 0
		if small {
			dyn, thw := type_traits_ptr(t)
			traits[i] = Decode_Traits{dyn = dyn, head_words = thw}
			hw = thw
		} else {
			hw = type_head_words(t^)
		}
		if hw > 0 && words > max(int) / hw - 1 {
			return nil, .Invalid_Length
		}
		words += hw
	}
	if words > max(int) / WORD_BYTES {
		return nil, .Invalid_Length
	}
	head_bytes := words * WORD_BYTES
	if base < 0 || base > len(data) || head_bytes > len(data) - base {
		return nil, .Input_Too_Short
	}
	if count == 0 {
		return nil, .None
	}
	out, oerr := non_zero_make([]Abi_Value, count, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	head_end := base + head_bytes
	cursor := base
	for i in 0 ..< count {
		t := seq_type_ptr(seq_types, seq_params, use_params, i)
		dyn := false
		hw := 0
		if small {
			dyn = traits[i].dyn
			hw = traits[i].head_words
		} else {
			dyn, hw = type_traits_ptr(t)
		}
		if dyn {
			off64, werr := read_offset_word(data, cursor)
			if werr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, werr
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
			if derr := decode_value_known_into(t, data, target, allocator, type_depth, budget, dyn, hw, &out[i]); derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			cursor += WORD_BYTES
		} else {
			derr: Error
			handled := false
			#partial switch &tv in t^ {
			case Type_Uint:
				handled = true
				if !decode_budget_consume(budget, false) {
					derr = .Invalid_Length
				} else {
					derr = decode_uint_word_into(data, cursor, tv.bits, &out[i])
				}
			case Type_Address:
				handled = true
				if !decode_budget_consume(budget, false) {
					derr = .Invalid_Length
				} else {
					derr = decode_address_word_into(data, cursor, &out[i])
				}
			}
			if !handled {
				derr = decode_value_known_into(t, data, cursor, allocator, type_depth, budget, dyn, hw, &out[i])
			}
			if derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			cursor += hw * WORD_BYTES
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

@(private, require_results)
check_repeated_count_words :: proc(words: int, count: u64, data: []u8, seq_pos: int) -> Error {
	if seq_pos < 0 || seq_pos > len(data) {
		return .Input_Too_Short
	}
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

// check_repeated_count bounds-checks a repeated-element count
// against the bytes available from seq_pos before any allocation:
// dynamic elements need one head word each, static elements need
// their head words, and zero-width elements are capped so a tiny
// input cannot force a huge allocation.
@(require_results)
check_repeated_count :: proc(elem: Abi_Type, count: u64, data: []u8, seq_pos: int) -> Error {
	words := type_head_words(elem)
	return check_repeated_count_words(words, count, data, seq_pos)
}

// decode_repeated_items decodes count copies of elem starting at base.
@(private, require_results)
decode_repeated_items :: proc(
	elem: ^Abi_Type,
	count: int,
	data: []u8,
	base: int,
	allocator: runtime.Allocator,
	seq_depth: int,
	budget: ^Decode_Budget,
	dyn: bool,
	elem_words: int,
) -> ([]Abi_Value, Error) {
	if seq_depth > MAX_DEPTH {
		return nil, .Max_Depth_Exceeded
	}
	if budget == nil {
		return nil, .Invalid_Type
	}
	head_words := 0
	if elem_words > 0 {
		if count > max(int) / elem_words {
			return nil, .Invalid_Length
		}
		head_words = elem_words * count
	}
	if head_words > max(int) / WORD_BYTES {
		return nil, .Invalid_Length
	}
	head_bytes := head_words * WORD_BYTES
	if base < 0 || base > len(data) || head_bytes > len(data) - base {
		return nil, .Input_Too_Short
	}
	if count == 0 {
		return nil, .None
	}
	out, oerr := non_zero_make([]Abi_Value, count, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	head_end := base + head_bytes
	cursor := base
	if !dyn {
		// Tight loop for integer arrays, the common large array.
		#partial switch &tv in elem^ {
		case Type_Uint:
			for i in 0 ..< count {
				if !decode_budget_consume(budget, false) {
					destroy_partial_values(out, i, allocator)
					return nil, .Invalid_Length
				}
				if derr := decode_uint_word_into(data, cursor, tv.bits, &out[i]); derr != .None {
					destroy_partial_values(out, i, allocator)
					return nil, derr
				}
				cursor += WORD_BYTES
			}
			return out, .None
		}
	}
	for i in 0 ..< count {
		if dyn {
			off64, werr := read_offset_word(data, cursor)
			if werr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, werr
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
			if derr := decode_value_known_into(elem, data, target, allocator, seq_depth, budget, dyn, elem_words, &out[i]); derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			cursor += WORD_BYTES
		} else {
			if derr := decode_value_known_into(elem, data, cursor, allocator, seq_depth, budget, dyn, elem_words, &out[i]); derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			cursor += elem_words * WORD_BYTES
		}
	}
	return out, .None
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
	return decode_composite_inner(t, data, pos, allocator, depth, &budget)
}

@(private, require_results)
decode_composite_inner :: proc(
	t: Abi_Type,
	data: []u8,
	pos: int,
	allocator: runtime.Allocator,
	depth: int,
	budget: ^Decode_Budget,
) -> (Abi_Value, Error) {
	if budget == nil {
		return {}, .Invalid_Type
	}
	out: Abi_Value
	tt := t
	if err := decode_composite_into(&tt, data, pos, allocator, depth, budget, &out); err != .None {
		return {}, err
	}
	return out, .None
}

@(private, require_results)
decode_composite_into :: proc(
	t: ^Abi_Type,
	data: []u8,
	pos: int,
	allocator: runtime.Allocator,
	depth: int,
	budget: ^Decode_Budget,
	out: ^Abi_Value,
) -> Error {
	if budget == nil {
		return .Invalid_Type
	}
	switch &tv in t^ {
	case Type_Fixed_Array:
		if tv.len == 0 {
			out^ = Val_Array{items = nil}
			return .None
		}
		elem := tv.elem
		dyn, hw := type_traits_ptr(elem)
		if cerr := check_repeated_count_words(hw, u64(tv.len), data, pos); cerr != .None {
			return cerr
		}
		zw := !dyn && hw == 0
		if !decode_budget_allows_repeat(budget, tv.len, zw) {
			return .Invalid_Length
		}
		vals, derr := decode_repeated_items(elem, tv.len, data, pos, allocator, depth + 1, budget, dyn, hw)
		if derr != .None {
			return derr
		}
		out^ = Val_Array{items = vals}
		return .None
	case Type_Array:
		n64, lerr := word_to_u64(data, pos)
		if lerr != .None {
			return lerr
		}
		if n64 > u64(max(int)) {
			return .Invalid_Length
		}
		elem := tv.elem
		dyn, hw := type_traits_ptr(elem)
		if cerr := check_repeated_count_words(hw, n64, data, pos + WORD_BYTES); cerr != .None {
			return cerr
		}
		zw := !dyn && hw == 0
		if !decode_budget_allows_repeat(budget, int(n64), zw) {
			return .Invalid_Length
		}
		vals, derr := decode_repeated_items(elem, int(n64), data, pos + WORD_BYTES, allocator, depth + 1, budget, dyn, hw)
		if derr != .None {
			return derr
		}
		out^ = Val_Array{items = vals}
		return .None
	case Type_Tuple:
		vals, derr := decode_seq_inner(nil, tv.components, data, pos, allocator, depth + 1, budget)
		if derr != .None {
			return derr
		}
		out^ = Val_Tuple{fields = vals}
		return .None
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes, Type_Bytes, Type_String:
		return .Invalid_Type
	}
	return .Invalid_Type
}

// decode_value_at decodes the value of type t whose encoding starts
// at pos in data (for dynamic types pos is the tail location).
@(require_results)
decode_value_at :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0) -> (Abi_Value, Error) {
	if verr := validate_type(t, depth); verr != .None {
		return {}, verr
	}
	budget := Decode_Budget{}
	return decode_value_at_budget(t, data, pos, allocator, depth, &budget)
}

// decode_value_at_budget is the validated-type entry used by callers that
// already checked their type trees (calldata_view).
@(private, require_results)
decode_value_at_budget :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0, budget: ^Decode_Budget = nil) -> (Abi_Value, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	if budget == nil {
		return {}, .Invalid_Type
	}
	dyn, hw := type_traits(t)
	out: Abi_Value
	tt := t
	if err := decode_value_known_into(&tt, data, pos, allocator, depth, budget, dyn, hw, &out); err != .None {
		return {}, err
	}
	return out, .None
}

@(private, require_results)
decode_value_known_into :: proc(
	t: ^Abi_Type,
	data: []u8,
	pos: int,
	allocator: runtime.Allocator,
	depth: int,
	budget: ^Decode_Budget,
	dyn: bool,
	hw: int,
	out: ^Abi_Value,
) -> Error {
	zero_width := !dyn && hw == 0
	if !decode_budget_consume(budget, zero_width) {
		return .Invalid_Length
	}
	switch &tv in t^ {
	case Type_Uint:
		return decode_uint_word_into(data, pos, tv.bits, out)
	case Type_Int:
		p, werr := word_window(data, pos)
		if werr != .None {
			return werr
		}
		u := load_u256_at(p)
		if tv.bits < 256 {
			low_idx := WORD_BYTES - int(tv.bits) / 8
			sign := intrinsics.unaligned_load((^u8)(p + uintptr(low_idx)))
			if sign & 0x80 != 0 {
				if !word_high_all_ones(u, low_idx) {
					return .Invalid_Padding
				}
			} else if !word_high_zero(u, low_idx) {
				return .Invalid_Padding
			}
		}
		out^ = Val_Int{value = types.I256{limbs = u.limbs}}
		return .None
	case Type_Address:
		return decode_address_word_into(data, pos, out)
	case Type_Bool:
		p, werr := word_window(data, pos)
		if werr != .None {
			return werr
		}
		// p addresses 32 bytes; top 31 zero, last byte 0 or 1.
		if intrinsics.unaligned_load((^u64)(p)) != 0 ||
			intrinsics.unaligned_load((^u64)(p + 8)) != 0 ||
			intrinsics.unaligned_load((^u64)(p + 16)) != 0 {
			return .Invalid_Padding
		}
		tail := math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24)))
		if tail >> 8 != 0 {
			return .Invalid_Padding
		}
		last := u8(tail)
		if last > 1 {
			return .Invalid_Bool
		}
		out^ = Val_Bool{value = last == 1}
		return .None
	case Type_Fixed_Bytes:
		p, werr := word_window(data, pos)
		if werr != .None {
			return werr
		}
		n := int(tv.len)
		if !word_low_zero(load_u256_at(p), WORD_BYTES - n) {
			return .Invalid_Padding
		}
		out^ = Val_Fixed_Bytes{data = (^[32]u8)(p)^, len = tv.len}
		return .None
	case Type_Bytes:
		raw, derr := decode_len_prefixed_bytes(data, pos, allocator)
		if derr != .None {
			return derr
		}
		out^ = Val_Bytes{data = raw}
		return .None
	case Type_String:
		raw, derr := decode_len_prefixed_bytes(data, pos, allocator)
		if derr != .None {
			return derr
		}
		out^ = Val_String{value = string(raw)}
		return .None
	case Type_Fixed_Array, Type_Array, Type_Tuple:
		return decode_composite_into(t, data, pos, allocator, depth, budget, out)
	}
	return .Invalid_Type
}

// decode_params strictly decodes data against param_types. The
// returned slice and every nested value are owned by the caller;
// release them with values_destroy. On error nothing is returned
// and no allocation is leaked.
@(require_results)
decode_params :: proc(param_types: []Abi_Type, data: []u8, allocator := context.allocator) -> ([]Abi_Value, Error) {
	for i in 0 ..< len(param_types) {
		if err := validate_type(param_types[i], 0); err != .None {
			return nil, err
		}
	}
	budget := Decode_Budget{}
	return decode_seq_inner(param_types, nil, data, 0, allocator, 0, &budget)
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
	for i in 0 ..< len(param_types) {
		if err := validate_type(param_types[i], 0); err != .None {
			return nil, err
		}
	}
	budget := Decode_Budget{}
	return decode_seq_inner(param_types, nil, calldata, 4, allocator, 0, &budget)
}
