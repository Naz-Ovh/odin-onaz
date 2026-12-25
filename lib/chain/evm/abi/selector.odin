package abi

import "core:strings"

// Opt-in selector lookup over existing Contract_Abi definitions. One-off
// lookups canonicalize definitions with caller scratch; sorted indexed lookups
// live in selector_index.odin. No selector proc allocates heap memory;
// collisions always report Ambiguous rather than picking a first match.

SELECTOR_BYTES :: 4

// Selector_Status reports one-off and indexed lookup results.
Selector_Status :: enum {
	Unknown,
	Found,
	Ambiguous,
	Invalid_Selector,
	Invalid_Definition,
	Invalid_Index,
	Buffer_Too_Small,
	Aliasing,
}

// Selector_Index_Status reports index build and scratch-size query results.
Selector_Index_Status :: enum {
	Ok,
	Invalid_Definition,
	Invalid_Index,
	Buffer_Too_Small,
	Aliasing,
}

@(private, require_results)
selector_signature_stack :: proc(
	name: string,
	inputs: []Abi_Param,
	scratch: []u8,
) -> (string, Error) {
	if !valid_sig_name(name) {
		return "", .Invalid_Signature
	}
	b := strings.builder_from_bytes(scratch)
	if bwrite_string(&b, name) != .None {
		return "", .Buffer_Too_Small
	}
	if bwrite_byte(&b, '(') != .None {
		return "", .Buffer_Too_Small
	}
	for i in 0 ..< len(inputs) {
		if i > 0 && bwrite_byte(&b, ',') != .None {
			return "", .Buffer_Too_Small
		}
		if err := validate_type(inputs[i].type); err != .None {
			return "", err
		}
		if err := append_canonical(&b, inputs[i].type); err != .None {
			if err == .Alloc_Failed {
				return "", .Buffer_Too_Small
			}
			return "", err
		}
	}
	if bwrite_byte(&b, ')') != .None {
		return "", .Buffer_Too_Small
	}
	return strings.to_string(b), .None
}

@(private, require_results)
selector_from_definition :: proc(
	name: string,
	inputs: []Abi_Param,
	scratch: []u8,
) -> ([4]u8, Error) {
	sig, err := selector_signature_stack(name, inputs, scratch)
	if err != .None {
		return {}, err
	}
	return function_selector(sig), .None
}

@(private, require_results)
selector_target_bytes :: proc(selector: []u8) -> ([4]u8, bool) {
	if len(selector) != SELECTOR_BYTES {
		return {}, false
	}
	target: [4]u8
	copy(target[:], selector)
	return target, true
}

@(private, require_results)
selector_index_status_from_error :: proc(err: Error) -> Selector_Index_Status {
	if err == .None {
		return .Ok
	}
	if err == .Buffer_Too_Small {
		return .Buffer_Too_Small
	}
	return .Invalid_Definition
}

@(private, require_results)
selector_lookup_status_from_error :: proc(err: Error) -> Selector_Status {
	if err == .Buffer_Too_Small {
		return .Buffer_Too_Small
	}
	return .Invalid_Definition
}

@(private, require_results)
selector_decimal_len :: proc(value: u64) -> int {
	if value == 0 {
		return 1
	}
	length := 0
	for remaining := value; remaining > 0; remaining /= 10 {
		length += 1
	}
	return length
}

@(private, require_results)
selector_checked_add_len :: proc(total: ^int, delta: int) -> Error {
	if delta < 0 || total^ > max(int) - delta {
		return .Out_Of_Range
	}
	total^ += delta
	return .None
}

// selector_type_canonical_len mirrors append_canonical into a checked length
// count after validate_type has accepted the type.
@(private, require_results)
selector_type_canonical_len :: proc(t: Abi_Type, depth := 0) -> (int, Error) {
	if depth > MAX_DEPTH {
		return 0, .Max_Depth_Exceeded
	}
	switch v in t {
	case Type_Uint:
		return 4 + selector_decimal_len(u64(v.bits)), .None
	case Type_Int:
		return 3 + selector_decimal_len(u64(v.bits)), .None
	case Type_Fixed_Bytes:
		return 5 + selector_decimal_len(u64(v.len)), .None
	case Type_Address:
		return 7, .None
	case Type_Bool:
		return 4, .None
	case Type_Bytes:
		return 5, .None
	case Type_String:
		return 6, .None
	case Type_Fixed_Array:
		if v.elem == nil || v.len < 0 {
			return 0, .Invalid_Type
		}
		elem_len, elem_err := selector_type_canonical_len(v.elem^, depth + 1)
		if elem_err != .None {
			return 0, elem_err
		}
		total := elem_len
		if err := selector_checked_add_len(&total, 2 + selector_decimal_len(u64(v.len))); err != .None {
			return 0, err
		}
		return total, .None
	case Type_Array:
		if v.elem == nil {
			return 0, .Invalid_Type
		}
		elem_len, elem_err := selector_type_canonical_len(v.elem^, depth + 1)
		if elem_err != .None {
			return 0, elem_err
		}
		total := elem_len
		if err := selector_checked_add_len(&total, 2); err != .None {
			return 0, err
		}
		return total, .None
	case Type_Tuple:
		total := 2
		for i in 0 ..< len(v.components) {
			if i > 0 {
				if err := selector_checked_add_len(&total, 1); err != .None {
					return 0, err
				}
			}
			comp_len, comp_err := selector_type_canonical_len(v.components[i].type, depth + 1)
			if comp_err != .None {
				return 0, comp_err
			}
			if err := selector_checked_add_len(&total, comp_len); err != .None {
				return 0, err
			}
		}
		return total, .None
	}
	return 0, .Invalid_Type
}

@(private, require_results)
selector_required_signature_bytes :: proc(
	name: string,
	inputs: []Abi_Param,
) -> (int, Error) {
	if !valid_sig_name(name) {
		return 0, .Invalid_Signature
	}
	total := len(name)
	if err := selector_checked_add_len(&total, 2); err != .None {
		return 0, err
	}
	for i in 0 ..< len(inputs) {
		if i > 0 {
			if err := selector_checked_add_len(&total, 1); err != .None {
				return 0, err
			}
		}
		if err := validate_type(inputs[i].type); err != .None {
			return 0, err
		}
		part_len, part_err := selector_type_canonical_len(inputs[i].type)
		if part_err != .None {
			return 0, part_err
		}
		if err := selector_checked_add_len(&total, part_len); err != .None {
			return 0, err
		}
	}
	return total, .None
}

@(private, require_results)
selector_required_scratch_defs :: proc(definitions: []$D) -> (int, Selector_Index_Status) {
	max_len := 0
	for i in 0 ..< len(definitions) {
		required, err := selector_required_signature_bytes(
			definitions[i].name, definitions[i].inputs,
		)
		if err != .None {
			return 0, selector_index_status_from_error(err)
		}
		if required > max_len {
			max_len = required
		}
	}
	return max_len, .Ok
}

// selector_functions_required_scratch returns the exact scratch byte count
// needed for one-off lookup or index build over functions (0 for empty inputs).
@(require_results)
selector_functions_required_scratch :: proc(
	functions: []Abi_Function,
) -> (int, Selector_Index_Status) {
	return selector_required_scratch_defs(functions)
}

// selector_errors_required_scratch returns the exact scratch byte count needed
// for one-off lookup or index build over custom errors (0 for empty inputs).
@(require_results)
selector_errors_required_scratch :: proc(
	errors: []Abi_Error,
) -> (int, Selector_Index_Status) {
	return selector_required_scratch_defs(errors)
}

@(private, require_results)
selector_ranges_overlap :: proc(
	a: rawptr,
	a_len: uintptr,
	b: rawptr,
	b_len: uintptr,
) -> bool {
	if a == nil || b == nil || a_len == 0 || b_len == 0 {
		return false
	}
	a_start := uintptr(a)
	b_start := uintptr(b)
	if a_start <= b_start {
		return b_start - a_start < a_len
	}
	return a_start - b_start < b_len
}

@(private, require_results)
selector_contract_storage_aliases :: proc(c: ^Contract_Abi, scratch: []u8) -> bool {
	if c == nil || len(scratch) == 0 {
		return false
	}
	scratch_ptr := raw_data(scratch)
	scratch_len := uintptr(len(scratch))
	return selector_ranges_overlap(
		raw_data(c.functions),
		uintptr(len(c.functions)) * uintptr(size_of(Abi_Function)),
		scratch_ptr,
		scratch_len,
	) || selector_ranges_overlap(
		raw_data(c.errors),
		uintptr(len(c.errors)) * uintptr(size_of(Abi_Error)),
		scratch_ptr,
		scratch_len,
	)
}

@(private, require_results)
selector_lookup_one_off :: proc(
	definitions: []$D,
	selector: []u8,
	scratch: []u8,
) -> (int, Selector_Status) {
	target, selector_ok := selector_target_bytes(selector)
	if !selector_ok {
		return 0, .Invalid_Selector
	}
	matches := 0
	match_index := 0
	for i in 0 ..< len(definitions) {
		computed, err := selector_from_definition(
			definitions[i].name, definitions[i].inputs, scratch,
		)
		if err != .None {
			return 0, selector_lookup_status_from_error(err)
		}
		if computed == target {
			matches += 1
			if matches == 1 {
				match_index = i
			}
		}
	}
	switch matches {
	case 0:
		return 0, .Unknown
	case 1:
		return match_index, .Found
	case:
		return 0, .Ambiguous
	}
}

// selector_lookup_function returns a borrowed unique function for the exact
// four-byte selector using caller scratch. Unknown, ambiguous collisions,
// malformed selectors, malformed definitions and undersized scratch are
// reported distinctly; no overload is picked by name.
// Contract: scratch must not overlap the definitions slice or anything it
// references (names, input slices, nested types). Overlap with the slice
// storage itself is reported as Aliasing; overlap with referenced memory is
// caller misuse and is not detected.
@(require_results)
selector_lookup_function :: proc(
	c: ^Contract_Abi,
	selector: []u8,
	scratch: []u8,
) -> (^Abi_Function, Selector_Status) {
	if len(selector) != SELECTOR_BYTES {
		return nil, .Invalid_Selector
	}
	if c == nil {
		return nil, .Unknown
	}
	if selector_contract_storage_aliases(c, scratch) {
		return nil, .Aliasing
	}
	index, status := selector_lookup_one_off(c.functions, selector, scratch)
	if status == .Found {
		return &c.functions[index], status
	}
	return nil, status
}

// selector_lookup_error returns a borrowed unique custom error definition for
// the exact four-byte selector using caller scratch. Unknown, ambiguous
// collisions, malformed selectors, malformed definitions and undersized
// scratch are reported distinctly. Contract: scratch must not overlap the
// definitions slice or anything it references (names, input slices, nested
// types); overlap with referenced memory is caller misuse and is not detected.
@(require_results)
selector_lookup_error :: proc(
	c: ^Contract_Abi,
	selector: []u8,
	scratch: []u8,
) -> (^Abi_Error, Selector_Status) {
	if len(selector) != SELECTOR_BYTES {
		return nil, .Invalid_Selector
	}
	if c == nil {
		return nil, .Unknown
	}
	if selector_contract_storage_aliases(c, scratch) {
		return nil, .Aliasing
	}
	index, status := selector_lookup_one_off(c.errors, selector, scratch)
	if status == .Found {
		return &c.errors[index], status
	}
	return nil, status
}
