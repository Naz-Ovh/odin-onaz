package abi

import types "onaz:chain/evm/types"

// old_find_matching_paren returns the index of the ')' matching the '(' at
// open_pos, or -1 when no match precedes the end of sig.
old_find_matching_paren :: proc(sig: string, open_pos: int) -> int {
	nest := 0
	for i in open_pos ..< len(sig) {
		if sig[i] == '(' {
			nest += 1
		} else if sig[i] == ')' {
			nest -= 1
			if nest == 0 {
				return i
			}
		}
	}
	return -1
}

// old_count_suffix_wraps counts the well-formed [k]/[] suffix groups starting at pos.
old_count_suffix_wraps :: proc(sig: string, pos: int) -> int {
	p := pos
	wraps := 0
	for {
		skip_spaces(sig, &p)
		if p >= len(sig) || sig[p] != '[' {
			break
		}
		p += 1
		skip_spaces(sig, &p)
		if p < len(sig) && sig[p] == ']' {
			p += 1
			wraps += 1
			continue
		}
		start := p
		for p < len(sig) && is_digit_b(sig[p]) {
			p += 1
		}
		if p == start {
			break
		}
		skip_spaces(sig, &p)
		if p >= len(sig) || sig[p] != ']' {
			break
		}
		p += 1
		wraps += 1
	}
	return wraps
}

// old_apply_type_suffixes consumes trailing [k] / [] suffixes, wrapping
// base left-to-right so uint256[2][] is a dynamic array of [2] arrays.
// Takes ownership of base on every path.
old_apply_type_suffixes :: proc(sig: string, pos: ^int, depth: int, base: Abi_Type, allocator := context.allocator) -> (Abi_Type, Error) {
	cur := base
	cur_depth := depth
	for {
		skip_spaces(sig, pos)
		if pos^ >= len(sig) || sig[pos^] != '[' {
			break
		}
		cur_depth += 1
		if cur_depth > MAX_DEPTH {
			type_destroy(&cur, allocator)
			return {}, .Max_Depth_Exceeded
		}
		pos^ += 1
		skip_spaces(sig, pos)
		if pos^ < len(sig) && sig[pos^] == ']' {
			pos^ += 1
			wrapped, werr := wrap_array_type(cur, false, 0, allocator)
			if werr != .None {
				type_destroy(&cur, allocator)
				return {}, werr
			}
			cur = wrapped
			continue
		}
		start := pos^
		for pos^ < len(sig) && is_digit_b(sig[pos^]) {
			pos^ += 1
		}
		if pos^ == start {
			type_destroy(&cur, allocator)
			return {}, .Invalid_Type
		}
		n64, ok := parse_digits_u64(sig[start:pos^])
		if !ok || n64 > u64(max(int)) {
			type_destroy(&cur, allocator)
			return {}, .Out_Of_Range
		}
		skip_spaces(sig, pos)
		if pos^ >= len(sig) || sig[pos^] != ']' {
			type_destroy(&cur, allocator)
			return {}, .Invalid_Type
		}
		pos^ += 1
		wrapped, werr := wrap_array_type(cur, true, int(n64), allocator)
		if werr != .None {
			type_destroy(&cur, allocator)
			return {}, werr
		}
		cur = wrapped
	}
	return cur, .None
}

// old_parse_tuple_type parses '(' ... ')' starting at pos (which points at
// '(') into a Type_Tuple. The empty tuple () is accepted.
old_parse_tuple_type :: proc(sig: string, pos: ^int, depth: int, allocator := context.allocator) -> (Abi_Type, Error) {
	pos^ += 1
	dyn: [dynamic]Abi_Param
	dyn.allocator = allocator
	skip_spaces(sig, pos)
	if pos^ < len(sig) && sig[pos^] == ')' {
		pos^ += 1
		delete(dyn)
		return Type_Tuple{components = nil}, .None
	}
	for {
		comp, cerr := old_parse_type_at(sig, pos, depth + 1, allocator)
		if cerr != .None {
			destroy_param_types(dyn[:], allocator)
			delete(dyn)
			return {}, cerr
		}
		_, aerr := append(&dyn, Abi_Param{name = "", type = comp, indexed = false})
		if aerr != nil {
			destroy_param_types(dyn[:], allocator)
			delete(dyn)
			type_destroy(&comp, allocator)
			return {}, .Alloc_Failed
		}
		skip_spaces(sig, pos)
		if pos^ < len(sig) && sig[pos^] == ',' {
			pos^ += 1
			continue
		}
		if pos^ < len(sig) && sig[pos^] == ')' {
			pos^ += 1
			break
		}
		destroy_param_types(dyn[:], allocator)
		delete(dyn)
		return {}, .Invalid_Type
	}
	out, oerr := make([]Abi_Param, len(dyn), allocator)
	if oerr != nil {
		destroy_param_types(dyn[:], allocator)
		delete(dyn)
		return {}, .Alloc_Failed
	}
	copy(out, dyn[:])
	delete(dyn)
	return Type_Tuple{components = out}, .None
}

old_parse_type_at :: proc(sig: string, pos: ^int, depth: int, allocator := context.allocator) -> (Abi_Type, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	skip_spaces(sig, pos)
	if pos^ >= len(sig) {
		return {}, .Invalid_Type
	}
	base: Abi_Type
	if sig[pos^] == '(' {
		close_pos := old_find_matching_paren(sig, pos^)
		wraps := 0
		if close_pos >= 0 {
			wraps = old_count_suffix_wraps(sig, close_pos + 1)
		}
		if wraps > MAX_DEPTH - depth {
			return {}, .Max_Depth_Exceeded
		}
		tuple_t, terr := old_parse_tuple_type(sig, pos, depth + wraps, allocator)
		if terr != .None {
			return {}, terr
		}
		base = tuple_t
	} else if is_alpha_b(sig[pos^]) {
		start := pos^
		for pos^ < len(sig) && is_alnum_b(sig[pos^]) {
			pos^ += 1
		}
		parsed, perr := parse_base_word(sig[start:pos^])
		if perr != .None {
			return {}, perr
		}
		base = parsed
	} else {
		return {}, .Invalid_Type
	}
	return old_apply_type_suffixes(sig, pos, depth, base, allocator)
}

// old_parse_type parses a Solidity ABI type string such as "uint256[]",
// "bytes3[2]" or "(address,(uint256,bytes)[])". The aliases "uint" and
// "int" mean uint256/int256. Array suffixes bind left-to-right, so
// "uint256[2][]" is a dynamic array of fixed [2] arrays. Nesting deeper
// than MAX_DEPTH yields .Max_Depth_Exceeded. The result owns its
// nested allocations; release it with type_destroy.
@(require_results)
old_parse_type :: proc(sig: string, allocator := context.allocator) -> (Abi_Type, Error) {
	if len(sig) == 0 {
		return {}, .Invalid_Type
	}
	pos := 0
	t, err := old_parse_type_at(sig, &pos, 0, allocator)
	if err != .None {
		return {}, err
	}
	skip_spaces(sig, &pos)
	if pos != len(sig) {
		type_destroy(&t, allocator)
		return {}, .Invalid_Type
	}
	return t, .None
}


// --- old decoder reference (kept verbatim from before the T24 rewrite) ---

Old_Decode_Budget :: struct {
	values:     int,
	zero_width: int,
}

old_type_is_zero_width :: proc(t: Abi_Type) -> bool {
	return !type_is_dynamic(t) && type_head_words(t) == 0
}

old_decode_budget_consume :: proc(b: ^Old_Decode_Budget, t: Abi_Type) -> bool {
	zw := old_type_is_zero_width(t)
	if b.values >= MAX_DECODE_VALUES || (zw && b.zero_width >= MAX_ZERO_WIDTH_VALUES) {
		return false
	}
	b.values += 1
	if zw {
		b.zero_width += 1
	}
	return true
}

old_decode_budget_allows_repeat :: proc(b: ^Old_Decode_Budget, count: int, elem: Abi_Type) -> bool {
	if count < 0 || count > MAX_DECODE_VALUES - b.values {
		return false
	}
	if old_type_is_zero_width(elem) && count > MAX_ZERO_WIDTH_VALUES - b.zero_width {
		return false
	}
	return true
}

old_check_repeated_count :: proc(elem: Abi_Type, count: u64, data: []u8, seq_pos: int) -> Error {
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

old_decode_seq_budget :: proc(param_types: []Abi_Type, data: []u8, base: int, allocator := context.allocator, type_depth := 0, budget: ^Old_Decode_Budget = nil) -> ([]Abi_Value, Error) {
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
			val, derr := old_decode_value_at_budget(t, data, target, allocator, type_depth, budget)
			if derr != .None {
				destroy_partial_values(out, i, allocator)
				return nil, derr
			}
			out[i] = val
			cursor += WORD_BYTES
		} else {
			val, derr := old_decode_value_at_budget(t, data, cursor, allocator, type_depth, budget)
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

old_decode_composite_at_budget :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0, budget: ^Old_Decode_Budget = nil) -> (Abi_Value, Error) {
	if budget == nil {
		return {}, .Invalid_Type
	}
	switch tv in t {
	case Type_Fixed_Array:
		if tv.len == 0 {
			return Val_Array{items = nil}, .None
		}
		if cerr := old_check_repeated_count(tv.elem^, u64(tv.len), data, pos); cerr != .None {
			return {}, cerr
		}
		if !old_decode_budget_allows_repeat(budget, tv.len, tv.elem^) {
			return {}, .Invalid_Length
		}
		tmp, terr := make_repeated_types(tv.elem^, tv.len, allocator)
		if terr != .None {
			return {}, terr
		}
		vals, derr := old_decode_seq_budget(tmp, data, pos, allocator, depth + 1, budget)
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
		if cerr := old_check_repeated_count(tv.elem^, n64, data, pos + WORD_BYTES); cerr != .None {
			return {}, cerr
		}
		if !old_decode_budget_allows_repeat(budget, int(n64), tv.elem^) {
			return {}, .Invalid_Length
		}
		tmp, terr := make_repeated_types(tv.elem^, int(n64), allocator)
		if terr != .None {
			return {}, terr
		}
		vals, derr := old_decode_seq_budget(tmp, data, pos + WORD_BYTES, allocator, depth + 1, budget)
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
		vals, derr := old_decode_seq_budget(tmp, data, pos, allocator, depth + 1, budget)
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

old_decode_value_at_budget :: proc(t: Abi_Type, data: []u8, pos: int, allocator := context.allocator, depth := 0, budget: ^Old_Decode_Budget = nil) -> (Abi_Value, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	if verr := validate_type(t, depth); verr != .None {
		return {}, verr
	}
	if budget == nil {
		return {}, .Invalid_Type
	}
	if !old_decode_budget_consume(budget, t) {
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
		return old_decode_composite_at_budget(t, data, pos, allocator, depth, budget)
	}
	return {}, .Invalid_Type
}

old_decode_params :: proc(param_types: []Abi_Type, data: []u8, allocator := context.allocator) -> ([]Abi_Value, Error) {
	for t in param_types {
		if err := validate_type(t); err != .None {
			return nil, err
		}
	}
	budget := Old_Decode_Budget{}
	return old_decode_seq_budget(param_types, data, 0, allocator, 0, &budget)
}
