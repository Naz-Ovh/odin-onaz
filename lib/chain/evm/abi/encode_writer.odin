package abi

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
	Repeated,
}

@(private)
Seq_View :: struct {
	kind:   Seq_Kind,
	types:  []Abi_Type,
	params: []Abi_Param,
	elem:   Abi_Type,
}

@(private, require_results)
seq_view_len :: proc(view: Seq_View, values: []Abi_Value) -> int {
	switch view.kind {
	case .Types:
		return len(view.types)
	case .Params:
		return len(view.params)
	case .Repeated:
		return len(values)
	}
	return 0
}

@(private, require_results)
seq_view_type :: proc(view: Seq_View, index: int) -> Abi_Type {
	switch view.kind {
	case .Types:
		return view.types[index]
	case .Params:
		return view.params[index].type
	case .Repeated:
		return view.elem
	}
	return Type_Uint{}
}

@(private, require_results)
seq_view_head_bytes :: proc(view: Seq_View, count: int) -> (int, Error) {
	switch view.kind {
	case .Types:
		return seq_head_bytes(view.types)
	case .Params:
		return params_head_bytes(view.params)
	case .Repeated:
		hw := type_head_words(view.elem)
		if count < 0 {
			return 0, .Out_Of_Range
		}
		words := 0
		if hw > 0 {
			if count > max(int) / hw {
				return 0, .Out_Of_Range
			}
			words = hw * count
		}
		if words > max(int) / WORD_BYTES {
			return 0, .Out_Of_Range
		}
		return words * WORD_BYTES, .None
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
checked_add_pos :: proc(pos, delta: int) -> (int, Error) {
	if pos < 0 || delta < 0 || pos > max(int) - delta {
		return 0, .Out_Of_Range
	}
	return pos + delta, .None
}

@(private, require_results)
padded_bytes_len :: proc(n: int) -> (int, Error) {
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
put_bytes_at :: proc(dst: []u8, pos: int, data: []u8) -> Error {
	if pos < 0 || pos > len(dst) || len(data) > len(dst) - pos {
		return .Buffer_Too_Small
	}
	copy(dst[pos:pos + len(data)], data)
	return .None
}

@(private, require_results)
put_zeros_at :: proc(dst: []u8, pos, n: int) -> Error {
	if n < 0 || pos < 0 || pos > len(dst) || n > len(dst) - pos {
		return .Buffer_Too_Small
	}
	for i in 0 ..< n {
		dst[pos + i] = 0
	}
	return .None
}

@(private, require_results)
put_byte_at :: proc(dst: []u8, pos: int, b: u8) -> Error {
	if pos < 0 || pos >= len(dst) {
		return .Buffer_Too_Small
	}
	dst[pos] = b
	return .None
}

@(private, require_results)
put_word_at :: proc(dst: []u8, pos: int, mode: Encode_Mode, word: [WORD_BYTES]u8) -> (int, Error) {
	next, aerr := checked_add_pos(pos, WORD_BYTES)
	if aerr != .None {
		return pos, aerr
	}
	if mode == .Write {
		if pos > len(dst) - WORD_BYTES {
			return pos, .Buffer_Too_Small
		}
		for i in 0 ..< WORD_BYTES {
			dst[pos + i] = word[i]
		}
	}
	return next, .None
}

@(private, require_results)
put_word_u64_at :: proc(dst: []u8, pos: int, v: u64, mode: Encode_Mode) -> Error {
	if mode == .Count {
		return .None
	}
	word := types.u256_to_be_bytes(types.u256_from_u64(v))
	return put_bytes_at(dst, pos, word[:])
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
		if err := put_word_u64_at(dst, pos, u64(n), mode); err != .None {
			return pos, err
		}
		if err := put_bytes_at(dst, after_len, data); err != .None {
			return pos, err
		}
		if err := put_zeros_at(dst, after_len + n, padded - n); err != .None {
			return pos, err
		}
	}
	return next, .None
}

// encode_seq_view_at encodes a tuple-like sequence at base. Count mode
// returns the end position without writing; Write mode fills dst.
@(private, require_results)
encode_seq_view_at :: proc(
	view: Seq_View,
	values: []Abi_Value,
	dst: []u8,
	base: int,
	mode: Encode_Mode,
	depth: int,
) -> (int, Error) {
	if depth > MAX_DEPTH {
		return base, .Max_Depth_Exceeded
	}
	if seq_view_len(view, values) != len(values) {
		return base, .Type_Mismatch
	}
	count := len(values)
	repeated := view.kind == .Repeated
	elem_dyn := false
	head_bytes := 0
	if repeated {
		ew := 0
		elem_dyn, ew = type_traits(view.elem)
		words := 0
		if ew > 0 {
			if count > max(int) / ew {
				return base, .Out_Of_Range
			}
			words = ew * count
		}
		if words > max(int) / WORD_BYTES {
			return base, .Out_Of_Range
		}
		head_bytes = words * WORD_BYTES
	} else {
		hb, herr := seq_view_head_bytes(view, count)
		if herr != .None {
			return base, herr
		}
		head_bytes = hb
	}
	tail_cur, aerr := checked_add_pos(base, head_bytes)
	if aerr != .None {
		return base, aerr
	}
	head_cur := base
	for i in 0 ..< count {
		t: Abi_Type
		is_dyn := false
		if repeated {
			t = view.elem
			is_dyn = elem_dyn
		} else {
			t = seq_view_type(view, i)
			is_dyn, _ = type_traits(t)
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
			next_tail, terr := encode_value_at(t, values[i], dst, tail_cur, mode, depth, hint)
			if terr != .None {
				return base, terr
			}
			tail_cur = next_tail
		} else {
			next_head, verr := encode_value_at(t, values[i], dst, head_cur, mode, depth, hint)
			if verr != .None {
				return base, verr
			}
			head_cur = next_head
		}
	}
	return tail_cur, .None
}

// encode_uint_value_at encodes a uint value as one word.
@(private, require_results)
encode_uint_value_at :: #force_inline proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Uint)
	if !ok {
		return pos, .Type_Mismatch
	}
	word := types.u256_to_be_bytes(vv.value)
	return put_word_at(dst, pos, mode, word)
}

// encode_int_value_at encodes an int value as one word.
@(private, require_results)
encode_int_value_at :: #force_inline proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Int)
	if !ok {
		return pos, .Type_Mismatch
	}
	word := types.u256_to_be_bytes(types.U256{limbs = vv.value.limbs})
	return put_word_at(dst, pos, mode, word)
}

// encode_address_value_at encodes an address as one left-padded word.
@(private, require_results)
encode_address_value_at :: #force_inline proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Address)
	if !ok {
		return pos, .Type_Mismatch
	}
	word: [WORD_BYTES]u8
	addr := vv.value
	copy(word[12:], addr[:])
	return put_word_at(dst, pos, mode, word)
}

// encode_bool_value_at encodes a bool as one word.
@(private, require_results)
encode_bool_value_at :: #force_inline proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Bool)
	if !ok {
		return pos, .Type_Mismatch
	}
	word: [WORD_BYTES]u8
	if vv.value {
		word[31] = 1
	}
	return put_word_at(dst, pos, mode, word)
}

// encode_fixed_bytes_value_at encodes fixed bytes as one right-padded word.
@(private, require_results)
encode_fixed_bytes_value_at :: #force_inline proc(size: u8, v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Fixed_Bytes)
	if !ok {
		return pos, .Type_Mismatch
	}
	n := int(size)
	if n > WORD_BYTES {
		return pos, .Invalid_Type
	}
	word: [WORD_BYTES]u8
	copy(word[:n], vv.data[:n])
	return put_word_at(dst, pos, mode, word)
}

// encode_bytes_value_at encodes dynamic bytes with length and padding.
@(private, require_results)
encode_bytes_value_at :: #force_inline proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_Bytes)
	if !ok {
		return pos, .Type_Mismatch
	}
	return encode_bytes_tail_at(vv.data, dst, pos, mode)
}

// encode_string_value_at encodes a string with length and padding.
@(private, require_results)
encode_string_value_at :: #force_inline proc(v: Abi_Value, dst: []u8, pos: int, mode: Encode_Mode) -> (int, Error) {
	vv, ok := v.(Val_String)
	if !ok {
		return pos, .Type_Mismatch
	}
	// Same byte length and alignment; read-only during this call, disjoint from dst.
	return encode_bytes_tail_at(transmute([]u8)vv.value, dst, pos, mode)
}

// encode_fixed_array_value_at encodes a fixed array under t.
@(private, require_results)
encode_fixed_array_value_at :: #force_inline proc(
	t: Abi_Type,
	tv: Type_Fixed_Array,
	v: Abi_Value,
	dst: []u8,
	pos: int,
	mode: Encode_Mode,
	depth: int,
	dyn_hint: i8,
) -> (int, Error) {
	vv, ok := v.(Val_Array)
	if !ok {
		return pos, .Type_Mismatch
	}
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
		is_dyn = 1 if type_is_dynamic(t) else 0
	}
	if is_dyn != 0 {
		view := Seq_View{kind = .Repeated, elem = tv.elem^}
		return encode_seq_view_at(view, vv.items, dst, pos, mode, depth + 1)
	}
	cur := pos
	for item in vv.items {
		next, err := encode_value_at(tv.elem^, item, dst, cur, mode, depth + 1, 0)
		if err != .None {
			return pos, err
		}
		cur = next
	}
	return cur, .None
}

// encode_value_at encodes v under t at pos. Count mode returns the end
// position; Write mode writes the full encoding (including nested
// sequence offsets) into dst.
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
	if depth > MAX_DEPTH {
		return pos, .Max_Depth_Exceeded
	}
	switch tv in t {
	case Type_Uint:
		return encode_uint_value_at(v, dst, pos, mode)
	case Type_Int:
		return encode_int_value_at(v, dst, pos, mode)
	case Type_Address:
		return encode_address_value_at(v, dst, pos, mode)
	case Type_Bool:
		return encode_bool_value_at(v, dst, pos, mode)
	case Type_Fixed_Bytes:
		return encode_fixed_bytes_value_at(tv.len, v, dst, pos, mode)
	case Type_Bytes:
		return encode_bytes_value_at(v, dst, pos, mode)
	case Type_String:
		return encode_string_value_at(v, dst, pos, mode)
	case Type_Fixed_Array:
		return encode_fixed_array_value_at(t, tv, v, dst, pos, mode, depth, dyn_hint)
	case Type_Array:
		vv, ok := v.(Val_Array)
		if !ok {
			return pos, .Type_Mismatch
		}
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
		view := Seq_View{kind = .Repeated, elem = tv.elem^}
		return encode_seq_view_at(view, vv.items, dst, after_len, mode, depth + 1)
	case Type_Tuple:
		vv, ok := v.(Val_Tuple)
		if !ok {
			return pos, .Type_Mismatch
		}
		if len(vv.fields) != len(tv.components) {
			return pos, .Invalid_Length
		}
		is_dyn := dyn_hint
		if is_dyn < 0 {
			is_dyn = 1 if type_is_dynamic(t) else 0
		}
		if is_dyn != 0 {
			view := Seq_View{kind = .Params, params = tv.components}
			return encode_seq_view_at(view, vv.fields, dst, pos, mode, depth + 1)
		}
		cur := pos
		for i in 0 ..< len(tv.components) {
			next, err := encode_value_at(tv.components[i].type, vv.fields[i], dst, cur, mode, depth + 1, 0)
			if err != .None {
				return pos, err
			}
			cur = next
		}
		return cur, .None
	}
	return pos, .None
}
