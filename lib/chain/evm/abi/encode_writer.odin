package abi

import "base:intrinsics"
import math_bits "core:math/bits"
import types "onaz:chain/evm/types"

// Shared ABI write core: Count mode computes encoded sizes and Write mode
// fills an exact slice. Offsets are relative to the start of the enclosing
// tuple or parameter block (or after a dynamic array length word).

@(private)
Encode_Mode :: enum {
	Count,
	Write,
}

@(private)
Seq_Kind :: enum {
	Types,
	Params,
}

@(private)
Seq_View :: struct {
	kind:   Seq_Kind,
	types:  []Abi_Type,
	params: []Abi_Param,
}

// seq_view_len returns the element count a view declares from types or params.
@(private, require_results)
seq_view_len :: #force_inline proc(view: ^Seq_View) -> int {
	switch view.kind {
	case .Types:
		return len(view.types)
	case .Params:
		return len(view.params)
	}
	return 0
}

// seq_view_type_ptr returns the element type of a view without copying.
@(private, require_results)
seq_view_type_ptr :: #force_inline proc(view: ^Seq_View, index: int) -> ^Abi_Type {
	switch view.kind {
	case .Types:
		return &view.types[index]
	case .Params:
		return &view.params[index].type
	}
	return nil
}

// seq_view_head_bytes returns the size of the head block of a view.
@(private, require_results)
seq_view_head_bytes :: proc(view: ^Seq_View) -> (int, Error) {
	switch view.kind {
	case .Types:
		return seq_head_bytes(view.types)
	case .Params:
		return params_head_bytes(view.params)
	}
	return 0, .Invalid_Type
}

@(private, require_results)
params_head_bytes :: proc(params: []Abi_Param) -> (int, Error) {
	words := 0
	for p in params {
		hw := type_head_words(p.type)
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
checked_add_pos :: #force_inline proc(pos, delta: int) -> (int, Error) {
	if pos < 0 || delta < 0 || pos > max(int) - delta {
		return 0, .Out_Of_Range
	}
	return pos + delta, .None
}

@(private, require_results)
padded_bytes_len :: #force_inline proc(n: int) -> (int, Error) {
	if n < 0 {
		return 0, .Out_Of_Range
	}
	rem := n % WORD_BYTES
	if rem == 0 {
		return n, .None
	}
	extra := WORD_BYTES - rem
	if n > max(int) - extra {
		return 0, .Out_Of_Range
	}
	return n + extra, .None
}

@(private, require_results)
put_bytes_at :: #force_inline proc(dst: []u8, pos: int, data: []u8) -> Error {
	if pos < 0 || pos > len(dst) || len(data) > len(dst) - pos {
		return .Buffer_Too_Small
	}
	if len(data) > 0 {
		copy(dst[pos:pos + len(data)], data)
	}
	return .None
}

@(private, require_results)
put_zeros_at :: #force_inline proc(dst: []u8, pos, n: int) -> Error {
	if n < 0 || pos < 0 || pos > len(dst) || n > len(dst) - pos {
		return .Buffer_Too_Small
	}
	if n > 0 {
		intrinsics.mem_zero(rawptr(uintptr(raw_data(dst)) + uintptr(pos)), n)
	}
	return .None
}

@(private, require_results)
put_byte_at :: #force_inline proc(dst: []u8, pos: int, b: u8) -> Error {
	if pos < 0 || pos >= len(dst) {
		return .Buffer_Too_Small
	}
	dst[pos] = b
	return .None
}

// word_write_ptr validates a 32-byte write at pos in dst and returns the address.
@(private, require_results)
word_write_ptr :: #force_inline proc(dst: []u8, pos: int) -> (p: uintptr, next: int, err: Error) {
	nxt, aerr := checked_add_pos(pos, WORD_BYTES)
	if aerr != .None {
		return 0, pos, aerr
	}
	if pos > len(dst) - WORD_BYTES {
		return 0, pos, .Buffer_Too_Small
	}
	return uintptr(raw_data(dst)) + uintptr(pos), nxt, .None
}

// put_u256_be_at writes one big-endian U256 word from its limbs.
@(private, require_results)
put_u256_be_at :: #force_inline proc(dst: []u8, pos: int, v: types.U256) -> (int, Error) {
	p, next, err := word_write_ptr(dst, pos)
	if err != .None {
		return pos, err
	}
	// p addresses 32 writable bytes; limbs high to low, to_be_u64 for each 8.
	intrinsics.unaligned_store((^u64)(p), math_bits.to_be_u64(v.limbs[3]))
	intrinsics.unaligned_store((^u64)(p + 8), math_bits.to_be_u64(v.limbs[2]))
	intrinsics.unaligned_store((^u64)(p + 16), math_bits.to_be_u64(v.limbs[1]))
	intrinsics.unaligned_store((^u64)(p + 24), math_bits.to_be_u64(v.limbs[0]))
	return next, .None
}

@(private, require_results)
put_word_u64_at :: #force_inline proc(dst: []u8, pos: int, v: u64, mode: Encode_Mode) -> Error {
	if mode == .Count {
		return .None
	}
	if pos < 0 || pos > len(dst) || WORD_BYTES > len(dst) - pos {
		return .Buffer_Too_Small
	}
	// pos proven in range for 32 bytes; zero top 24 and store low 8 big-endian.
	p := uintptr(raw_data(dst)) + uintptr(pos)
	intrinsics.unaligned_store((^u64)(p), 0)
	intrinsics.unaligned_store((^u64)(p + 8), 0)
	intrinsics.unaligned_store((^u64)(p + 16), 0)
	intrinsics.unaligned_store((^u64)(p + 24), math_bits.to_be_u64(v))
	return .None
}

// encode_uint_at_ptr encodes one Val_Uint under Type_Uint.
@(private, require_results)
encode_uint_at_ptr :: #force_inline proc(v: ^Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v^.(Val_Uint)
	if !ok {
		return pos, .Type_Mismatch
	}
	if mode == .Count {
		return checked_add_pos(pos, WORD_BYTES)
	}
	return put_u256_be_at(dst, pos, vv.value)
}

// encode_address_at_ptr encodes one Val_Address under Type_Address.
@(private, require_results)
encode_address_at_ptr :: #force_inline proc(v: ^Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v^.(Val_Address)
	if !ok {
		return pos, .Type_Mismatch
	}
	if mode == .Count {
		return checked_add_pos(pos, WORD_BYTES)
	}
	p, next, err := word_write_ptr(dst, pos)
	if err != .None {
		return pos, err
	}
	// p addresses 32 writable bytes; bytes 0..11 zero, address bytes 12..31.
	intrinsics.unaligned_store((^u64)(p), 0)
	intrinsics.unaligned_store((^u32)(p + 8), 0)
	s := uintptr(raw_data(vv.value[:]))
	intrinsics.unaligned_store((^u64)(p + 12), intrinsics.unaligned_load((^u64)(s)))
	intrinsics.unaligned_store((^u64)(p + 20), intrinsics.unaligned_load((^u64)(s + 8)))
	intrinsics.unaligned_store((^u32)(p + 28), intrinsics.unaligned_load((^u32)(s + 16)))
	return next, .None
}

// encode_uint_elements_at writes an integer array from pos; handled is false for other types.
@(private, require_results)
encode_uint_elements_at :: proc(elem: ^Abi_Type, values: []Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (handled: bool, next: int, err: Error) {
	#partial switch &tv in elem^ {
	case Type_Uint:
		cur := pos
		for i in 0 ..< len(values) {
			n, verr := encode_uint_at_ptr(&values[i], dst, cur, mode)
			if verr != .None {
				return true, pos, verr
			}
			cur = n
		}
		return true, cur, .None
	}
	return false, pos, .None
}

// encode_bytes_tail_count returns the encoded bytes/string tail end position.
@(private, require_results)
encode_bytes_tail_count :: #force_inline proc(data: []u8, pos: int) -> (int, Error) {
	n := len(data)
	padded, perr := padded_bytes_len(n)
	if perr != .None {
		return pos, perr
	}
	after_len, aerr := checked_add_pos(pos, WORD_BYTES)
	if aerr != .None {
		return pos, aerr
	}
	next, nerr := checked_add_pos(after_len, padded)
	if nerr != .None {
		return pos, nerr
	}
	return next, .None
}

@(private, require_results)
encode_bytes_tail_at :: proc(data: []u8, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	n := len(data)
	padded, perr := padded_bytes_len(n)
	if perr != .None {
		return pos, perr
	}
	after_len, aerr := checked_add_pos(pos, WORD_BYTES)
	if aerr != .None {
		return pos, aerr
	}
	next, nerr := checked_add_pos(after_len, padded)
	if nerr != .None {
		return pos, nerr
	}
	if mode == .Write {
		// next is checked above; one bound check covers the length word, payload and padding.
		if next > len(dst) {
			return pos, .Buffer_Too_Small
		}
		base := uintptr(raw_data(dst)) + uintptr(pos)
		intrinsics.unaligned_store((^u64)(base), 0)
		intrinsics.unaligned_store((^u64)(base + 8), 0)
		intrinsics.unaligned_store((^u64)(base + 16), 0)
		intrinsics.unaligned_store((^u64)(base + 24), math_bits.to_be_u64(u64(n)))
		if n > 0 {
			copy(dst[after_len:after_len + n], data)
		}
		if padded > n {
			intrinsics.mem_zero(rawptr(base + WORD_BYTES + uintptr(n)), padded - n)
		}
	}
	return next, .None
}

// encode_seq_view_at encodes a tuple-like sequence at base. Count mode
// returns the end position without writing; Write mode fills dst.
@(private, require_results)
encode_seq_view_at :: proc(
	view: ^Seq_View,
	values: []Abi_Value,
	dst: []u8,
	base: int,
	mode: Encode_Mode,
	depth: int,
) -> (int, Error) {
	if depth > MAX_DEPTH {
		return base, .Max_Depth_Exceeded
	}
	if seq_view_len(view) != len(values) {
		return base, .Type_Mismatch
	}
	count := len(values)
	head_bytes := 0
	small := count <= SMALL_SEQ_TRAITS
	// Plain arrays; entries below count are written before read.
	dyn_flags: [SMALL_SEQ_TRAITS]bool = ---
	type_ptrs: [SMALL_SEQ_TRAITS]^Abi_Type = ---
	if small {
		words := 0
		if view.kind == .Types {
			for i in 0 ..< count {
				t := &view.types[i]
				type_ptrs[i] = t
				d, hw := type_traits_ptr(t)
				dyn_flags[i] = d
				if hw > 0 && words > max(int) / hw - 1 {
					return base, .Out_Of_Range
				}
				words += hw
			}
		} else {
			for i in 0 ..< count {
				t := &view.params[i].type
				type_ptrs[i] = t
				d, hw := type_traits_ptr(t)
				dyn_flags[i] = d
				if hw > 0 && words > max(int) / hw - 1 {
					return base, .Out_Of_Range
				}
				words += hw
			}
		}
		if words > max(int) / WORD_BYTES {
			return base, .Out_Of_Range
		}
		head_bytes = words * WORD_BYTES
	} else {
		hb, herr := seq_view_head_bytes(view)
		if herr != .None {
			return base, herr
		}
		head_bytes = hb
	}
	head_end, aerr := checked_add_pos(base, head_bytes)
	if aerr != .None {
		return base, aerr
	}
	tail_cur := head_end
	head_cur := base
	for i in 0 ..< count {
		t: ^Abi_Type
		is_dyn: bool
		if small {
			t = type_ptrs[i]
			is_dyn = dyn_flags[i]
		} else {
			t = seq_view_type_ptr(view, i)
			is_dyn, _ = type_traits_ptr(t)
		}
		hint: i8 = 1 if is_dyn else 0
		if is_dyn {
			offset := tail_cur - base
			if mode == .Write {
				if err := put_word_u64_at(dst, head_cur, u64(offset), mode); err != .None {
					return base, err
				}
			}
			next_head, herr_head := checked_add_pos(head_cur, WORD_BYTES)
			if herr_head != .None {
				return base, herr_head
			}
			head_cur = next_head
			next_tail, terr := encode_value_at_ptr(t, &values[i], dst, tail_cur, mode, depth, hint)
			if terr != .None {
				return base, terr
			}
			tail_cur = next_tail
		} else {
			derr: Error
			handled := false
			#partial switch &tv in t^ {
			case Type_Uint:
				handled = true
				next_head, verr := encode_uint_at_ptr(&values[i], dst, head_cur, mode)
				derr = verr
				if verr == .None {
					head_cur = next_head
				}
			case Type_Address:
				handled = true
				next_head, verr := encode_address_at_ptr(&values[i], dst, head_cur, mode)
				derr = verr
				if verr == .None {
					head_cur = next_head
				}
			}
			if !handled {
				next_head, verr := encode_value_at_ptr(t, &values[i], dst, head_cur, mode, depth, hint)
				derr = verr
				if verr == .None {
					head_cur = next_head
				}
			}
			if derr != .None {
				return base, derr
			}
		}
	}
	return sequence_end(head_cur, head_end, tail_cur, base)
}

// sequence_end returns tail when the heads filled their block exactly; a gap
// would leave old memory of the uncleared output buffer in the encoding.
@(private, require_results)
sequence_end :: #force_inline proc(head, head_end, tail, base: int) -> (int, Error) {
	if head != head_end {
		return base, .Out_Of_Range
	}
	return tail, .None
}

// encode_repeated_at encodes the elements of one array at base; offsets are
// relative to base, as in encode_seq_view_at.
@(private, require_results)
encode_repeated_at :: proc(elem: ^Abi_Type, values: []Abi_Value, dst: []u8, base: int, mode: Encode_Mode, depth: int) -> (int, Error) {
	if depth > MAX_DEPTH {
		return base, .Max_Depth_Exceeded
	}
	count := len(values)
	dyn, elem_words := type_traits_ptr(elem)
	if elem_words > 0 && count > max(int) / WORD_BYTES / elem_words {
		return base, .Out_Of_Range
	}
	head_end, aerr := checked_add_pos(base, elem_words * count * WORD_BYTES)
	if aerr != .None {
		return base, aerr
	}
	head_cur := base
	if !dyn {
		handled, next, uerr := encode_uint_elements_at(elem, values, dst, base, mode)
		if uerr != .None {
			return base, uerr
		}
		if handled {
			return sequence_end(next, head_end, head_end, base)
		}
		for i in 0 ..< count {
			next_head, verr := encode_value_at_ptr(elem, &values[i], dst, head_cur, mode, depth, 0)
			if verr != .None {
				return base, verr
			}
			head_cur = next_head
		}
		return sequence_end(head_cur, head_end, head_end, base)
	}
	tail_cur := head_end
	for i in 0 ..< count {
		if err := put_word_u64_at(dst, head_cur, u64(tail_cur - base), mode); err != .None {
			return base, err
		}
		head_cur += WORD_BYTES
		next_tail, terr := encode_value_at_ptr(elem, &values[i], dst, tail_cur, mode, depth, 1)
		if terr != .None {
			return base, terr
		}
		tail_cur = next_tail
	}
	return sequence_end(head_cur, head_end, tail_cur, base)
}

// encode_value_at_ptr encodes v under t at pos without copying type/value.
@(private, require_results)
encode_value_at_ptr :: proc(
	t: ^Abi_Type,
	v: ^Abi_Value,
	dst: []u8,
	pos: int,
	mode: Encode_Mode,
	depth: int,
	dyn_hint: i8 = -1,
) -> (int, Error) {
	if depth > MAX_DEPTH {
		return pos, .Max_Depth_Exceeded
	}
	switch &tv in t^ {
	case Type_Uint:
		return encode_uint_at_ptr(v, dst, pos, mode)
	case Type_Int:
		#partial switch &vv in v^ {
		case Val_Int:
			if mode == .Count {
				return checked_add_pos(pos, WORD_BYTES)
			}
			return put_u256_be_at(dst, pos, types.U256{limbs = vv.value.limbs})
		case:
			return pos, .Type_Mismatch
		}
	case Type_Address:
		return encode_address_at_ptr(v, dst, pos, mode)
	case Type_Bool:
		#partial switch &vv in v^ {
		case Val_Bool:
			if mode == .Count {
				return checked_add_pos(pos, WORD_BYTES)
			}
			p, next, err := word_write_ptr(dst, pos)
			if err != .None {
				return pos, err
			}
			intrinsics.unaligned_store((^u64)(p), 0)
			intrinsics.unaligned_store((^u64)(p + 8), 0)
			intrinsics.unaligned_store((^u64)(p + 16), 0)
			intrinsics.unaligned_store((^u64)(p + 24), math_bits.to_be_u64(1 if vv.value else 0))
			return next, .None
		case:
			return pos, .Type_Mismatch
		}
	case Type_Fixed_Bytes:
		#partial switch &vv in v^ {
		case Val_Fixed_Bytes:
			n := int(tv.len)
			if n > WORD_BYTES {
				return pos, .Invalid_Type
			}
			if mode == .Count {
				return checked_add_pos(pos, WORD_BYTES)
			}
			p, next, err := word_write_ptr(dst, pos)
			if err != .None {
				return pos, err
			}
			if n == WORD_BYTES {
				intrinsics.mem_copy(rawptr(p), rawptr(uintptr(raw_data(vv.data[:]))), WORD_BYTES)
			} else {
				if n > 0 {
					intrinsics.mem_copy(rawptr(p), rawptr(uintptr(raw_data(vv.data[:]))), n)
				}
				intrinsics.mem_zero(rawptr(p + uintptr(n)), WORD_BYTES - n)
			}
			return next, .None
		case:
			return pos, .Type_Mismatch
		}
	case Type_Bytes:
		#partial switch &vv in v^ {
		case Val_Bytes:
			if mode == .Count {
				return encode_bytes_tail_count(vv.data, pos)
			}
			return encode_bytes_tail_at(vv.data, dst, pos, mode)
		case:
			return pos, .Type_Mismatch
		}
	case Type_String:
		#partial switch &vv in v^ {
		case Val_String:
			// Same byte length and alignment; read-only during this call, disjoint from dst.
			if mode == .Count {
				return encode_bytes_tail_count(transmute([]u8)vv.value, pos)
			}
			return encode_bytes_tail_at(transmute([]u8)vv.value, dst, pos, mode)
		case:
			return pos, .Type_Mismatch
		}
	case Type_Fixed_Array:
		return encode_fixed_array_at(t, &tv, v, dst, pos, mode, depth, dyn_hint)
	case Type_Array:
		return encode_array_at(&tv, v, dst, pos, mode, depth)
	case Type_Tuple:
		return encode_tuple_at(t, &tv, v, dst, pos, mode, depth, dyn_hint)
	}
	return pos, .None
}

@(private, require_results)
encode_fixed_array_at :: proc(
	t: ^Abi_Type,
	tv: ^Type_Fixed_Array,
	v: ^Abi_Value,
	dst: []u8,
	pos: int,
	mode: Encode_Mode,
	depth: int,
	dyn_hint: i8,
) -> (int, Error) {
	#partial switch &vv in v^ {
	case Val_Array:
		if tv.elem == nil {
			return pos, .Invalid_Type
		}
		if tv.len == 0 {
			return pos, .None
		}
		if len(vv.items) != tv.len {
			return pos, .Invalid_Length
		}
		is_dyn := dyn_hint
		if is_dyn < 0 {
			is_dyn = 1 if type_is_dynamic(t^) else 0
		}
		if is_dyn != 0 {
			return encode_repeated_at(tv.elem, vv.items, dst, pos, mode, depth + 1)
		}
		handled, next, herr := encode_uint_elements_at(tv.elem, vv.items, dst, pos, mode)
		if handled {
			if herr != .None {
				return pos, herr
			}
			return next, .None
		}
		cur := pos
		for i in 0 ..< len(vv.items) {
			next2, err := encode_value_at_ptr(tv.elem, &vv.items[i], dst, cur, mode, depth + 1, 0)
			if err != .None {
				return pos, err
			}
			cur = next2
		}
		return cur, .None
	case:
		return pos, .Type_Mismatch
	}
}

@(private, require_results)
encode_array_at :: proc(
	tv: ^Type_Array,
	v: ^Abi_Value,
	dst: []u8,
	pos: int,
	mode: Encode_Mode,
	depth: int,
) -> (int, Error) {
	#partial switch &vv in v^ {
	case Val_Array:
		if tv.elem == nil {
			return pos, .Invalid_Type
		}
		after_len, aerr := checked_add_pos(pos, WORD_BYTES)
		if aerr != .None {
			return pos, aerr
		}
		if mode == .Write {
			if err := put_word_u64_at(dst, pos, u64(len(vv.items)), mode); err != .None {
				return pos, err
			}
		}
		return encode_repeated_at(tv.elem, vv.items, dst, after_len, mode, depth + 1)
	case:
		return pos, .Type_Mismatch
	}
}

@(private, require_results)
encode_tuple_at :: proc(
	t: ^Abi_Type,
	tv: ^Type_Tuple,
	v: ^Abi_Value,
	dst: []u8,
	pos: int,
	mode: Encode_Mode,
	depth: int,
	dyn_hint: i8,
) -> (int, Error) {
	#partial switch &vv in v^ {
	case Val_Tuple:
		if len(vv.fields) != len(tv.components) {
			return pos, .Invalid_Length
		}
		is_dyn := dyn_hint
		if is_dyn < 0 {
			is_dyn = 1 if type_is_dynamic(t^) else 0
		}
		if is_dyn != 0 {
			view := Seq_View{kind = .Params, params = tv.components}
			return encode_seq_view_at(&view, vv.fields, dst, pos, mode, depth + 1)
		}
		cur := pos
		for i in 0 ..< len(tv.components) {
			next, err := encode_value_at_ptr(&tv.components[i].type, &vv.fields[i], dst, cur, mode, depth + 1, 0)
			if err != .None {
				return pos, err
			}
			cur = next
		}
		return cur, .None
	case:
		return pos, .Type_Mismatch
	}
}

// encode_value_at is the by-value wrapper kept for the packed encoder.
@(private, require_results)
encode_value_at :: proc(
	t: Abi_Type,
	v: Abi_Value,
	dst: []u8,
	pos: int,
	mode: Encode_Mode,
	depth: int,
	dyn_hint: i8 = -1,
) -> (int, Error) {
	tt := t
	vv := v
	return encode_value_at_ptr(&tt, &vv, dst, pos, mode, depth, dyn_hint)
}
