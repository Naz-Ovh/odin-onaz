package abi

@(private)
skip_spaces :: proc(sig: string, pos: ^int) {
	for pos^ < len(sig) && (sig[pos^] == ' ' || sig[pos^] == 9) {
		pos^ += 1
	}
}

// parse_digits_u64 parses non-empty decimal digits; false on u64 overflow.
@(private, require_results)
parse_digits_u64 :: proc(s: string) -> (u64, bool) {
	n := len(s)
	if n == 0 {
		return 0, false
	}
	v: u64
	// Every index is bounded by i < len(s) in the loop condition.
	for i in 0 ..< n {
		c := s[i]
		if !is_digit_b(c) {
			return 0, false
		}
		d := u64(c - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

// parse_base_word parses an elementary Solidity type word.
@(private, require_results)
parse_base_word :: proc(word: string) -> (Abi_Type, Error) {
	n := len(word)
	// Every index is guarded by a length comparison in its branch.
	switch n {
	case 3:
		if word[0] == 'i' && word[1] == 'n' && word[2] == 't' {
			return Type_Int{bits = 256}, .None
		}
	case 4:
		if word[0] == 'u' && word[1] == 'i' && word[2] == 'n' && word[3] == 't' {
			return Type_Uint{bits = 256}, .None
		}
		if word[0] == 'b' && word[1] == 'o' && word[2] == 'o' && word[3] == 'l' {
			return Type_Bool{}, .None
		}
	case 5:
		if word[0] == 'b' && word[1] == 'y' && word[2] == 't' && word[3] == 'e' && word[4] == 's' {
			return Type_Bytes{}, .None
		}
	case 6:
		if word[0] == 's' && word[1] == 't' && word[2] == 'r' && word[3] == 'i' && word[4] == 'n' && word[5] == 'g' {
			return Type_String{}, .None
		}
	case 7:
		if word[0] == 'a' && word[1] == 'd' && word[2] == 'd' && word[3] == 'r' &&
			word[4] == 'e' && word[5] == 's' && word[6] == 's' {
			return Type_Address{}, .None
		}
	}
	if n > 4 && word[0] == 'u' && word[1] == 'i' && word[2] == 'n' && word[3] == 't' {
		bits64, ok := parse_digits_u64(word[4:])
		if !ok {
			return {}, .Out_Of_Range
		}
		if bits64 < 8 || bits64 > 256 || bits64 % 8 != 0 {
			return {}, .Invalid_Type
		}
		return Type_Uint{bits = u16(bits64)}, .None
	}
	if n > 3 && word[0] == 'i' && word[1] == 'n' && word[2] == 't' {
		bits64, ok := parse_digits_u64(word[3:])
		if !ok {
			return {}, .Out_Of_Range
		}
		if bits64 < 8 || bits64 > 256 || bits64 % 8 != 0 {
			return {}, .Invalid_Type
		}
		return Type_Int{bits = u16(bits64)}, .None
	}
	if n > 5 && word[0] == 'b' && word[1] == 'y' && word[2] == 't' && word[3] == 'e' && word[4] == 's' {
		n64, ok := parse_digits_u64(word[5:])
		if !ok {
			return {}, .Out_Of_Range
		}
		if n64 < 1 || n64 > 32 {
			return {}, .Invalid_Type
		}
		return Type_Fixed_Bytes{len = u8(n64)}, .None
	}
	return {}, .Invalid_Type
}

@(private, require_results)
wrap_array_type :: proc(base: Abi_Type, is_fixed: bool, fixed_len: int, allocator := context.allocator) -> (Abi_Type, Error) {
	elem_ptr, aerr := new(Abi_Type, allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	elem_ptr^ = base
	if is_fixed {
		return Type_Fixed_Array{elem = elem_ptr, len = fixed_len}, .None
	}
	return Type_Array{elem = elem_ptr}, .None
}

// apply_type_suffixes wraps base left-to-right in trailing [k]/[] suffixes
// and returns the final relative depth. It takes ownership of base.
@(private, require_results)
apply_type_suffixes :: proc(sig: string, pos: ^int, depth: int, base_depth: int, base: Abi_Type, allocator := context.allocator) -> (Abi_Type, Error, int) {
	cur := base
	wraps := 0
	p := pos^
	n := len(sig)
	for {
		p = skip_spaces_str(sig, p)
		if p >= n || sig[p] != '[' {
			break
		}
		wraps += 1
		if depth + wraps > MAX_DEPTH {
			type_destroy(&cur, allocator)
			pos^ = p
			return {}, .Max_Depth_Exceeded, base_depth + wraps
		}
		p += 1
		p = skip_spaces_str(sig, p)
		depth_on_error := max(base_depth + wraps - 1, wraps)
		if p < n && sig[p] == ']' {
			p += 1
			if depth + base_depth + wraps > MAX_DEPTH {
				type_destroy(&cur, allocator)
				pos^ = p
				return {}, .Max_Depth_Exceeded, base_depth + wraps
			}
			wrapped, werr := wrap_array_type(cur, false, 0, allocator)
			if werr != .None {
				type_destroy(&cur, allocator)
				pos^ = p
				return {}, werr, depth_on_error
			}
			cur = wrapped
			continue
		}
		start := p
		for p < n && is_digit_b(sig[p]) {
			p += 1
		}
		if p == start {
			type_destroy(&cur, allocator)
			pos^ = p
			return {}, .Invalid_Type, depth_on_error
		}
		n64, ok := parse_digits_u64(sig[start:p])
		if !ok || n64 > u64(max(int)) {
			type_destroy(&cur, allocator)
			pos^ = p
			return {}, .Out_Of_Range, depth_on_error
		}
		p = skip_spaces_str(sig, p)
		if p >= n || sig[p] != ']' {
			type_destroy(&cur, allocator)
			pos^ = p
			return {}, .Invalid_Type, depth_on_error
		}
		p += 1
		if depth + base_depth + wraps > MAX_DEPTH {
			type_destroy(&cur, allocator)
			pos^ = p
			return {}, .Max_Depth_Exceeded, base_depth + wraps
		}
		wrapped, werr := wrap_array_type(cur, true, int(n64), allocator)
		if werr != .None {
			type_destroy(&cur, allocator)
			pos^ = p
			return {}, werr, depth_on_error
		}
		cur = wrapped
	}
	pos^ = p
	return cur, .None, base_depth + wraps
}

@(private)
destroy_param_types :: proc(params: []Abi_Param, allocator := context.allocator) {
	for i in 0 ..< len(params) {
		type_destroy(&params[i].type, allocator)
	}
}

// SMALL_TUPLE_COMPONENTS is how many components parse on the stack before spilling.
@(private)
SMALL_TUPLE_COMPONENTS :: 8

// parse_tuple_type parses "(...)" at pos into a Type_Tuple and reports its
// deepest relative nesting through sub_depth.
@(private, require_results)
// #no_bounds_check: the component loop guards every sig reads by p < n,
// buf writes by count < SMALL_TUPLE_COMPONENTS, and dyn writes by reserve/resize.
parse_tuple_type :: proc(sig: string, pos: ^int, depth: int, allocator := context.allocator, sub_depth: ^int = nil) -> (Abi_Type, Error) #no_bounds_check {
	n := len(sig)
	p := skip_spaces_str(sig, pos^ + 1)
	if p < n && sig[p] == ')' {
		pos^ = p + 1
		if sub_depth != nil {
			sub_depth^ = 0
		}
		return Type_Tuple{components = nil}, .None
	}
	if sub_depth != nil {
		sub_depth^ = 1
	}
	// Plain arrays; entries below count are written before read.
	buf: [SMALL_TUPLE_COMPONENTS]Abi_Param = ---
	dyn: [dynamic]Abi_Param
	use_dyn := false
	count := 0
	max_child := 0
	committed := false
	defer if !committed {
		if use_dyn {
			destroy_param_types(dyn[:], allocator)
			delete(dyn)
		} else {
			destroy_param_types(buf[:count], allocator)
		}
	}
	for {
		child_depth := 0
		comp: Abi_Type
		used_fast := false
		if p < n && is_alpha_b(sig[p]) {
			word_start := p
			fp := p + 1
			for fp < n && is_alnum_b(sig[fp]) {
				fp += 1
			}
			parsed, perr := parse_base_word(sig[word_start:fp])
			if perr == .None {
				q := skip_spaces_str(sig, fp)
				if q >= n || sig[q] != '[' {
					comp = parsed
					p = q
					used_fast = true
				}
			}
		}
		if !used_fast {
			pos^ = p
			cerr: Error
			comp, cerr = parse_type_at(sig, pos, depth + 1, allocator, &child_depth)
			p = pos^
			if child_depth > max_child {
				max_child = child_depth
				if sub_depth != nil {
					sub_depth^ = 1 + max_child
				}
			}
			if cerr != .None {
				pos^ = p
				return {}, cerr
			}
		}
		if use_dyn {
			if _, aerr := append(&dyn, Abi_Param{name = "", type = comp, indexed = false}); aerr != nil {
				type_destroy(&comp, allocator)
				pos^ = p
				return {}, .Alloc_Failed
			}
		} else if count < SMALL_TUPLE_COMPONENTS {
			buf[count].name = ""
			buf[count].type = comp
			buf[count].indexed = false
		} else {
			dyn.allocator = allocator
			if rerr := reserve(&dyn, SMALL_TUPLE_COMPONENTS * 2); rerr != nil {
				type_destroy(&comp, allocator)
				pos^ = p
				return {}, .Alloc_Failed
			}
			if rerr := resize(&dyn, count); rerr != nil {
				delete(dyn)
				type_destroy(&comp, allocator)
				pos^ = p
				return {}, .Alloc_Failed
			}
			copy(dyn[:count], buf[:count])
			use_dyn = true
			if _, aerr := append(&dyn, Abi_Param{name = "", type = comp, indexed = false}); aerr != nil {
				type_destroy(&comp, allocator)
				pos^ = p
				return {}, .Alloc_Failed
			}
		}
		count += 1
		if p < n && sig[p] == ',' {
			p = skip_spaces_str(sig, p + 1)
			continue
		}
		if p < n && sig[p] == ')' {
			p += 1
			break
		}
		pos^ = p
		return {}, .Invalid_Type
	}
	if use_dyn {
		out, oerr := non_zero_make([]Abi_Param, len(dyn), allocator)
		if oerr != nil {
			pos^ = p
			return {}, .Alloc_Failed
		}
		copy(out, dyn[:])
		committed = true
		delete(dyn)
		pos^ = p
		return Type_Tuple{components = out}, .None
	}
	out, oerr := non_zero_make([]Abi_Param, count, allocator)
	if oerr != nil {
		pos^ = p
		return {}, .Alloc_Failed
	}
	copy(out, buf[:count])
	committed = true
	pos^ = p
	return Type_Tuple{components = out}, .None
}

// parse_type_at parses one type at depth, with a fast path for plain words.
@(private, require_results)
parse_type_at :: proc(sig: string, pos: ^int, depth: int, allocator := context.allocator, sub_depth: ^int = nil) -> (Abi_Type, Error) {
	p := pos^
	if p < 0 {
		if sub_depth != nil {
			sub_depth^ = 0
		}
		return {}, .Invalid_Type
	}
	if depth > MAX_DEPTH {
		if sub_depth != nil {
			sub_depth^ = 0
		}
		return {}, .Max_Depth_Exceeded
	}
	n := len(sig)
	p = skip_spaces_str(sig, p)
	if p >= n {
		pos^ = p
		if sub_depth != nil {
			sub_depth^ = 0
		}
		return {}, .Invalid_Type
	}
	base: Abi_Type
	base_depth := 0
	if sig[p] == '(' {
		tuple_start := p
		pos^ = p
		tuple_t, terr := parse_tuple_type(sig, pos, depth, allocator, &base_depth)
		if terr != .None {
			if terr == .Max_Depth_Exceeded {
				if sub_depth != nil {
					sub_depth^ = base_depth
				}
				return {}, terr
			}
			total := tuple_wraps_after_match(sig, tuple_start) + base_depth
			if sub_depth != nil {
				sub_depth^ = total
			}
			if depth + total > MAX_DEPTH {
				return {}, .Max_Depth_Exceeded
			}
			return {}, terr
		}
		if depth + base_depth > MAX_DEPTH {
			type_destroy(&tuple_t, allocator)
			if sub_depth != nil {
				sub_depth^ = base_depth
			}
			return {}, .Max_Depth_Exceeded
		}
		base = tuple_t
	} else if is_alpha_b(sig[p]) {
		start := p
		p += 1
		for p < n && is_alnum_b(sig[p]) {
			p += 1
		}
		parsed, perr := parse_base_word(sig[start:p])
		if perr != .None {
			pos^ = p
			if sub_depth != nil {
				sub_depth^ = 0
			}
			return {}, perr
		}
		pos^ = p
		base = parsed
	} else {
		pos^ = p
		if sub_depth != nil {
			sub_depth^ = 0
		}
		return {}, .Invalid_Type
	}
	wrapped, werr, total_depth := apply_type_suffixes(sig, pos, depth, base_depth, base, allocator)
	if sub_depth != nil {
		sub_depth^ = total_depth
	}
	if werr != .None {
		if werr != .Max_Depth_Exceeded && depth + total_depth > MAX_DEPTH {
			return {}, .Max_Depth_Exceeded
		}
		return {}, werr
	}
	return wrapped, .None
}

// parse_type parses a Solidity ABI type string; suffixes bind left-to-right
// and nesting deeper than MAX_DEPTH yields .Max_Depth_Exceeded. Release the
// owned result with type_destroy.
@(require_results)
parse_type :: proc(sig: string, allocator := context.allocator) -> (Abi_Type, Error) {
	if len(sig) == 0 {
		return {}, .Invalid_Type
	}
	pos := 0
	t, err := parse_type_at(sig, &pos, 0, allocator)
	if err != .None {
		return {}, err
	}
	if pos != len(sig) {
		type_destroy(&t, allocator)
		return {}, .Invalid_Type
	}
	return t, .None
}
