package abi

import "core:strings"
import types "onaz:chain/evm/types"

// Type parsing, canonicalisation, selectors/topics and destroy helpers.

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

@(private, require_results)
skip_spaces_str :: #force_inline proc(sig: string, pos: int) -> int {
	p := pos
	n := len(sig)
	for p < n && (sig[p] == ' ' || sig[p] == 9) {
		p += 1
	}
	return p
}

// validate_type checks widths, lengths, element pointers and depth.
@(require_results)
validate_type :: proc(t: Abi_Type, depth := 0) -> Error {
	tt := t
	return validate_type_ptr(&tt, depth)
}

@(private, require_results)
validate_type_ptr :: proc(t: ^Abi_Type, depth: int) -> Error {
	if depth > MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	switch v in t^ {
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
		return validate_type_ptr(v.elem, depth + 1)
	case Type_Array:
		if v.elem == nil {
			return .Invalid_Type
		}
		return validate_type_ptr(v.elem, depth + 1)
	case Type_Tuple:
		for i in 0 ..< len(v.components) {
			if err := validate_type_ptr(&v.components[i].type, depth + 1); err != .None {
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

// type_canonical returns the owned canonical spelling of t.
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

// type_is_dynamic reports whether t is dynamic; a zero-length fixed array is
// static even with a dynamic element type.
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

// type_head_words returns words in a head block: 1 for dynamic/scalar
// types, the static product/sum for arrays/tuples, 0 for zero-width.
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

@(private)
type_release :: proc(t: ^Abi_Type, allocator := context.allocator) {
	switch &v in t^ {
	case Type_Fixed_Array:
		if v.elem != nil {
			type_release(v.elem, allocator)
			free(v.elem, allocator)
		}
	case Type_Array:
		if v.elem != nil {
			type_release(v.elem, allocator)
			free(v.elem, allocator)
		}
	case Type_Tuple:
		for i in 0 ..< len(v.components) {
			p := &v.components[i]
			if len(p.name) > 0 {
				delete(p.name, allocator)
			}
			type_release(&p.type, allocator)
		}
		delete(v.components, allocator)
	case Type_Uint, Type_Int, Type_Address, Type_Bool, Type_Fixed_Bytes, Type_Bytes, Type_String:
	}
}

// type_destroy releases allocations owned by t using allocator and zeroes
// t, without freeing the slot itself. Safe on nil and zero t.
type_destroy :: proc(t: ^Abi_Type, allocator := context.allocator) {
	if t == nil {
		return
	}
	type_release(t, allocator)
	t^ = Type_Uint{}
}

@(private)
value_release :: proc(v: ^Abi_Value, allocator := context.allocator) {
	switch &val in v^ {
	case Val_Bytes:
		delete(val.data, allocator)
	case Val_String:
		if len(val.value) > 0 {
			delete(val.value, allocator)
		}
	case Val_Array:
		for i in 0 ..< len(val.items) {
			value_release(&val.items[i], allocator)
		}
		delete(val.items, allocator)
	case Val_Tuple:
		for i in 0 ..< len(val.fields) {
			value_release(&val.fields[i], allocator)
		}
		delete(val.fields, allocator)
	case Val_Uint, Val_Int, Val_Address, Val_Bool, Val_Fixed_Bytes:
	}
}

// value_destroy releases allocations owned by v using allocator and zeroes
// v, without freeing the slot itself. Safe on nil and zero v.
value_destroy :: proc(v: ^Abi_Value, allocator := context.allocator) {
	if v == nil {
		return
	}
	value_release(v, allocator)
	v^ = Val_Uint{}
}

// values_destroy destroys every value in vals and frees its backing slice.
values_destroy :: proc(vals: []Abi_Value, allocator := context.allocator) {
	for i in 0 ..< len(vals) {
		value_destroy(&vals[i], allocator)
	}
	delete(vals, allocator)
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
	out, oerr := non_zero_make([]u8, len(data), allocator)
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

// function_canonical_sig renders "name(type,...)" from fn.inputs.
@(require_results)
function_canonical_sig :: proc(fn: Abi_Function, allocator := context.allocator) -> (string, Error) {
	return params_canonical_sig(fn.name, fn.inputs, allocator)
}

// event_canonical_sig renders "name(type,...)" from ev.inputs.
@(require_results)
event_canonical_sig :: proc(ev: Abi_Event, allocator := context.allocator) -> (string, Error) {
	return params_canonical_sig(ev.name, ev.inputs, allocator)
}

// function_selector_from_abi computes the selector of fn.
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

// event_topic_from_abi computes topic0 for ev.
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
