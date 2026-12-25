package abi

import "core:strings"
import types "onaz:chain/evm/types"

// Type parsing, canonicalisation, selectors/topics, and the destroy
// helpers for Abi_Type and Abi_Value values.

@(private, require_results)
is_digit_b :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private, require_results)
is_alpha_b :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '$'
}

@(private, require_results)
is_alnum_b :: proc(c: u8) -> bool {
	return is_alpha_b(c) || is_digit_b(c)
}

@(private)
skip_spaces :: proc(sig: string, pos: ^int) {
	for pos^ < len(sig) && (sig[pos^] == ' ' || sig[pos^] == 9) {
		pos^ += 1
	}
}

// parse_digits_u64 parses a non-empty run of decimal digits, reporting
// false on overflow beyond u64.
@(private, require_results)
parse_digits_u64 :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	v: u64
	for i in 0 ..< len(s) {
		if !is_digit_b(s[i]) {
			return 0, false
		}
		d := u64(s[i] - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

@(private, require_results)
parse_base_word :: proc(word: string) -> (Abi_Type, Error) {
	switch word {
	case "address":
		return Type_Address{}, .None
	case "bool":
		return Type_Bool{}, .None
	case "string":
		return Type_String{}, .None
	case "bytes":
		return Type_Bytes{}, .None
	case "uint":
		return Type_Uint{bits = 256}, .None
	case "int":
		return Type_Int{bits = 256}, .None
	}
	if strings.has_prefix(word, "uint") && len(word) > 4 {
		bits64, ok := parse_digits_u64(word[4:])
		if !ok {
			return {}, .Out_Of_Range
		}
		if bits64 < 8 || bits64 > 256 || bits64 % 8 != 0 {
			return {}, .Invalid_Type
		}
		return Type_Uint{bits = u16(bits64)}, .None
	}
	if strings.has_prefix(word, "int") && len(word) > 3 {
		bits64, ok := parse_digits_u64(word[3:])
		if !ok {
			return {}, .Out_Of_Range
		}
		if bits64 < 8 || bits64 > 256 || bits64 % 8 != 0 {
			return {}, .Invalid_Type
		}
		return Type_Int{bits = u16(bits64)}, .None
	}
	if strings.has_prefix(word, "bytes") && len(word) > 5 {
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

// find_matching_paren returns the index of the ')' matching the '(' at
// open_pos, or -1 when no match precedes the end of sig.
@(private, require_results)
find_matching_paren :: proc(sig: string, open_pos: int) -> int {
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

// count_suffix_wraps counts the well-formed [k]/[] suffix groups starting at pos.
@(private, require_results)
count_suffix_wraps :: proc(sig: string, pos: int) -> int {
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

// apply_type_suffixes consumes trailing [k] / [] suffixes, wrapping
// base left-to-right so uint256[2][] is a dynamic array of [2] arrays.
// Takes ownership of base on every path.
@(private, require_results)
apply_type_suffixes :: proc(sig: string, pos: ^int, depth: int, base: Abi_Type, allocator := context.allocator) -> (Abi_Type, Error) {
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

@(private)
destroy_param_types :: proc(params: []Abi_Param, allocator := context.allocator) {
	for i in 0 ..< len(params) {
		type_destroy(&params[i].type, allocator)
	}
}

// parse_tuple_type parses '(' ... ')' starting at pos (which points at
// '(') into a Type_Tuple. The empty tuple () is accepted.
@(private, require_results)
parse_tuple_type :: proc(sig: string, pos: ^int, depth: int, allocator := context.allocator) -> (Abi_Type, Error) {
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
		comp, cerr := parse_type_at(sig, pos, depth + 1, allocator)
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

@(private, require_results)
parse_type_at :: proc(sig: string, pos: ^int, depth: int, allocator := context.allocator) -> (Abi_Type, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	skip_spaces(sig, pos)
	if pos^ >= len(sig) {
		return {}, .Invalid_Type
	}
	base: Abi_Type
	if sig[pos^] == '(' {
		close_pos := find_matching_paren(sig, pos^)
		wraps := 0
		if close_pos >= 0 {
			wraps = count_suffix_wraps(sig, close_pos + 1)
		}
		if wraps > MAX_DEPTH - depth {
			return {}, .Max_Depth_Exceeded
		}
		tuple_t, terr := parse_tuple_type(sig, pos, depth + wraps, allocator)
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
	return apply_type_suffixes(sig, pos, depth, base, allocator)
}

// parse_type parses a Solidity ABI type string such as "uint256[]",
// "bytes3[2]" or "(address,(uint256,bytes)[])". The aliases "uint" and
// "int" mean uint256/int256. Array suffixes bind left-to-right, so
// "uint256[2][]" is a dynamic array of fixed [2] arrays. Nesting deeper
// than MAX_DEPTH yields .Max_Depth_Exceeded. The result owns its
// nested allocations; release it with type_destroy.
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
	skip_spaces(sig, &pos)
	if pos != len(sig) {
		type_destroy(&t, allocator)
		return {}, .Invalid_Type
	}
	return t, .None
}

// validate_type checks a (possibly hand-built) type for well-formed
// bit widths, byte lengths, non-nil element pointers and depth.
@(require_results)
validate_type :: proc(t: Abi_Type, depth := 0) -> Error {
	if depth > MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	switch v in t {
	case Type_Uint:
		if v.bits < 8 || v.bits > 256 || v.bits % 8 != 0 {
			return .Invalid_Type
		}
	case Type_Int:
		if v.bits < 8 || v.bits > 256 || v.bits % 8 != 0 {
			return .Invalid_Type
		}
	case Type_Fixed_Bytes:
		if v.len < 1 || v.len > 32 {
			return .Invalid_Type
		}
	case Type_Fixed_Array:
		if v.elem == nil {
			return .Invalid_Type
		}
		if v.len < 0 {
			return .Invalid_Type
		}
		return validate_type(v.elem^, depth + 1)
	case Type_Array:
		if v.elem == nil {
			return .Invalid_Type
		}
		return validate_type(v.elem^, depth + 1)
	case Type_Tuple:
		for comp in v.components {
			if err := validate_type(comp.type, depth + 1); err != .None {
				return err
			}
		}
	case Type_Address, Type_Bool, Type_Bytes, Type_String:
	}
	return .None
}

@(private, require_results)
bwrite_string :: proc(b: ^strings.Builder, s: string) -> Error {
	_, aerr := strings.write_string(b, s)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(private, require_results)
bwrite_byte :: proc(b: ^strings.Builder, c: u8) -> Error {
	_, aerr := strings.write_byte(b, c)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(private, require_results)
bwrite_int :: proc(b: ^strings.Builder, n: int) -> Error {
	_, aerr := strings.write_int(b, n)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(private, require_results)
append_canonical :: proc(b: ^strings.Builder, t: Abi_Type) -> Error {
	switch v in t {
	case Type_Uint:
		if err := bwrite_string(b, "uint"); err != .None { return err }
		return bwrite_int(b, int(v.bits))
	case Type_Int:
		if err := bwrite_string(b, "int"); err != .None { return err }
		return bwrite_int(b, int(v.bits))
	case Type_Fixed_Bytes:
		if err := bwrite_string(b, "bytes"); err != .None { return err }
		return bwrite_int(b, int(v.len))
	case Type_Address:
		return bwrite_string(b, "address")
	case Type_Bool:
		return bwrite_string(b, "bool")
	case Type_Bytes:
		return bwrite_string(b, "bytes")
	case Type_String:
		return bwrite_string(b, "string")
	case Type_Fixed_Array:
		if v.elem == nil { return .Invalid_Type }
		if err := append_canonical(b, v.elem^); err != .None { return err }
		if err := bwrite_byte(b, '['); err != .None { return err }
		if err := bwrite_int(b, v.len); err != .None { return err }
		return bwrite_byte(b, ']')
	case Type_Array:
		if v.elem == nil { return .Invalid_Type }
		if err := append_canonical(b, v.elem^); err != .None { return err }
		if err := bwrite_string(b, "[]"); err != .None { return err }
		return .None
	case Type_Tuple:
		if err := bwrite_byte(b, '('); err != .None { return err }
		for i in 0 ..< len(v.components) {
			if i > 0 {
				if err := bwrite_byte(b, ','); err != .None { return err }
			}
			if err := append_canonical(b, v.components[i].type); err != .None { return err }
		}
		return bwrite_byte(b, ')')
	}
	return .None
}

// type_canonical renders the canonical Solidity spelling of t
// (aliases expanded, no spaces). The result is owned by the caller;
// release it with delete(result, allocator).
@(require_results)
type_canonical :: proc(t: Abi_Type, allocator := context.allocator) -> (string, Error) {
	if err := validate_type(t); err != .None {
		return "", err
	}
	b, berr := strings.builder_make(allocator)
	if berr != nil {
		return "", .Alloc_Failed
	}
	if err := append_canonical(&b, t); err != .None {
		strings.builder_destroy(&b)
		return "", err
	}
	return strings.to_string(b), .None
}

// type_is_dynamic reports whether t is a dynamic ABI type. A
// zero-length fixed array is static (head size 0) even when its
// element type is dynamic.
type_is_dynamic :: proc(t: Abi_Type) -> bool {
	switch v in t {
	case Type_Bytes, Type_String, Type_Array:
		return true
	case Type_Fixed_Array:
		if v.len == 0 || v.elem == nil {
			return false
		}
		return type_is_dynamic(v.elem^)
	case Type_Tuple:
		for comp in v.components {
			if type_is_dynamic(comp.type) {
				return true
			}
		}
		return false
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes:
		return false
	}
	return false
}

// type_head_words returns the number of 32-byte words t occupies in a
// head block: 1 for dynamic types and scalar static types, the
// element/product sum for static fixed arrays and tuples, and 0 for
// zero-length fixed arrays.
type_head_words :: proc(t: Abi_Type) -> int {
	if type_is_dynamic(t) {
		return 1
	}
	switch v in t {
	case Type_Fixed_Array:
		if v.len == 0 || v.elem == nil {
			return 0
		}
		ew := type_head_words(v.elem^)
		if ew > 0 && v.len > max(int) / ew {
			return max(int)
		}
		return ew * v.len
	case Type_Tuple:
		total := 0
		for comp in v.components {
			cw := type_head_words(comp.type)
			if total > max(int) - cw {
				return max(int)
			}
			total += cw
		}
		return total
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes, Type_Bytes, Type_String, Type_Array:
		return 1
	}
	return 1
}

@(private)
param_destroy :: proc(p: ^Abi_Param, allocator := context.allocator) {
	if p == nil {
		return
	}
	if len(p.name) > 0 {
		delete(p.name, allocator)
	}
	type_destroy(&p.type, allocator)
	p.name = ""
	p.indexed = false
}

// type_destroy releases every allocation owned by the type stored in
// t (nested element pointers and tuple component slices) using
// allocator, then zeroes t. It does not free t itself, so the slot
// may be a caller-owned variable or slice element. Safe on a zero
// type and on nil. Only pass allocator-owned types (for example from
// parse_type or parse_json_abi).
type_destroy :: proc(t: ^Abi_Type, allocator := context.allocator) {
	if t == nil {
		return
	}
	switch &v in t^ {
	case Type_Fixed_Array:
		if v.elem != nil {
			type_destroy(v.elem, allocator)
			free(v.elem, allocator)
			v.elem = nil
		}
	case Type_Array:
		if v.elem != nil {
			type_destroy(v.elem, allocator)
			free(v.elem, allocator)
			v.elem = nil
		}
	case Type_Tuple:
		for i in 0 ..< len(v.components) {
			param_destroy(&v.components[i], allocator)
		}
		if len(v.components) > 0 {
			delete(v.components, allocator)
		}
		v.components = nil
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes, Type_Bytes, Type_String:
	}
	t^ = Type_Uint{}
}

// value_destroy releases every allocation owned by the value stored
// in v (bytes/string backings and nested item/field slices) using
// allocator, then zeroes v. It does not free v itself. Only pass
// allocator-owned values (for example from decode_params,
// decode_event_log or decode_revert); strings and slices built from
// literals or caller storage must not be destroyed.
value_destroy :: proc(v: ^Abi_Value, allocator := context.allocator) {
	if v == nil {
		return
	}
	switch &val in v^ {
	case Val_Bytes:
		if len(val.data) > 0 {
			delete(val.data, allocator)
		}
		val.data = nil
	case Val_String:
		if len(val.value) > 0 {
			delete(val.value, allocator)
		}
		val.value = ""
	case Val_Array:
		for i in 0 ..< len(val.items) {
			value_destroy(&val.items[i], allocator)
		}
		if len(val.items) > 0 {
			delete(val.items, allocator)
		}
		val.items = nil
	case Val_Tuple:
		for i in 0 ..< len(val.fields) {
			value_destroy(&val.fields[i], allocator)
		}
		if len(val.fields) > 0 {
			delete(val.fields, allocator)
		}
		val.fields = nil
	case Val_Uint, Val_Int, Val_Address, Val_Bool, Val_Fixed_Bytes:
	}
	v^ = Val_Uint{}
}

// values_destroy destroys every value in vals and then frees the
// slice backing itself, using allocator. vals must be an
// allocator-owned slice (for example the result of decode_params or
// decode_event_log).
values_destroy :: proc(vals: []Abi_Value, allocator := context.allocator) {
	for i in 0 ..< len(vals) {
		value_destroy(&vals[i], allocator)
	}
	if len(vals) > 0 {
		delete(vals, allocator)
	}
}

// function_selector returns the first 4 bytes of keccak256(signature).
function_selector :: proc(signature: string) -> [4]u8 {
	h := types.keccak256(transmute([]u8)signature)
	out: [4]u8
	copy(out[:], h[:4])
	return out
}

// event_topic returns keccak256(signature), the topic0 of an event.
event_topic :: proc(signature: string) -> types.Hash {
	return types.keccak256(transmute([]u8)signature)
}

@(private, require_results)
valid_sig_name :: proc(name: string) -> bool {
	if len(name) == 0 || !is_alpha_b(name[0]) {
		return false
	}
	for i in 1 ..< len(name) {
		if !is_alnum_b(name[i]) {
			return false
		}
	}
	return true
}

// clone_string copies s into allocator (empty input yields "").
@(require_results)
clone_string :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	out, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	return out, .None
}

// clone_bytes copies data into allocator (empty input yields nil).
@(require_results)
clone_bytes :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	if len(data) == 0 {
		return nil, .None
	}
	out, oerr := make([]u8, len(data), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, data)
	return out, .None
}

@(private, require_results)
params_canonical_sig :: proc(kind_name: string, inputs: []Abi_Param, allocator := context.allocator) -> (string, Error) {
	if !valid_sig_name(kind_name) {
		return "", .Invalid_Signature
	}
	b, berr := strings.builder_make(allocator)
	if berr != nil {
		return "", .Alloc_Failed
	}
	if err := bwrite_string(&b, kind_name); err != .None {
		strings.builder_destroy(&b)
		return "", err
	}
	if err := bwrite_byte(&b, '('); err != .None {
		strings.builder_destroy(&b)
		return "", err
	}
	for i in 0 ..< len(inputs) {
		if i > 0 {
			if err := bwrite_byte(&b, ','); err != .None {
				strings.builder_destroy(&b)
				return "", err
			}
		}
		if err := validate_type(inputs[i].type); err != .None {
			strings.builder_destroy(&b)
			return "", err
		}
		if err := append_canonical(&b, inputs[i].type); err != .None {
			strings.builder_destroy(&b)
			return "", err
		}
	}
	if err := bwrite_byte(&b, ')'); err != .None {
		strings.builder_destroy(&b)
		return "", err
	}
	return strings.to_string(b), .None
}

// function_canonical_sig renders "name(type,...)" from fn.inputs
// (parameter names are not part of the signature).
@(require_results)
function_canonical_sig :: proc(fn: Abi_Function, allocator := context.allocator) -> (string, Error) {
	return params_canonical_sig(fn.name, fn.inputs, allocator)
}

// event_canonical_sig renders "name(type,...)" from ev.inputs.
@(require_results)
event_canonical_sig :: proc(ev: Abi_Event, allocator := context.allocator) -> (string, Error) {
	return params_canonical_sig(ev.name, ev.inputs, allocator)
}

// function_selector_from_abi computes the selector of fn from its
// canonical signature.
@(require_results)
function_selector_from_abi :: proc(fn: Abi_Function, allocator := context.allocator) -> ([4]u8, Error) {
	sig, err := function_canonical_sig(fn, allocator)
	if err != .None {
		return {}, err
	}
	defer {
		if len(sig) > 0 {
			delete(sig, allocator)
		}
	}
	return function_selector(sig), .None
}

// event_topic_from_abi computes topic0 for ev from its canonical
// signature.
@(require_results)
event_topic_from_abi :: proc(ev: Abi_Event, allocator := context.allocator) -> (types.Hash, Error) {
	sig, err := event_canonical_sig(ev, allocator)
	if err != .None {
		return {}, err
	}
	defer {
		if len(sig) > 0 {
			delete(sig, allocator)
		}
	}
	return event_topic(sig), .None
}
