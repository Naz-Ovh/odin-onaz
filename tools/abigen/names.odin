package main

import "core:strings"

// Identifier and casing helpers shared by the ABI wrapper generator.

@(private)
is_lower :: proc(c: u8) -> bool {
	return c >= 'a' && c <= 'z'
}

@(private)
is_upper :: proc(c: u8) -> bool {
	return c >= 'A' && c <= 'Z'
}

@(private)
is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private)
is_keyword :: proc(s: string) -> bool {
	switch s {
	case "asm", "auto_cast", "bit_field", "break", "case", "cast",
		"context", "continue", "defer", "distinct", "do", "dynamic",
		"else", "enum", "fallthrough", "for", "foreign", "if", "import",
		"in", "inline", "map", "matrix", "not_in", "or_else", "or_return",
		"package", "proc", "return", "struct", "switch", "transmute",
		"typeid", "union", "using", "when", "where", "while",
		"true", "false", "nil", "null", "is", "not", "and", "or", "xor",
		"sizeof", "offset_of", "align_of", "type_of", "base", "core",
		"vendor", "string", "cstring", "bool", "byte", "rune",
		"u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64",
		"uint", "int", "uintptr", "f32", "f64", "complex64", "complex128",
		"rawptr", "any", "delete", "new", "make", "len", "cap", "append",
		"copy", "resize", "free":
		return true
	}
	return false
}

// GENERATOR_RESERVED lists names emitted into generated proc bodies; contract
// parameters matching one are renamed by make_param_names. Loop variables in
// static encoders use the uppercase "Loop_" prefix, which to_snake cannot emit.
@(private)
GENERATOR_RESERVED :: [?]string{
	"abi",
	"types",
	"allocator",
	"out",
	"oerr",
	"w",
	"werr",
	"derr",
	"fb",
	"type_strs",
	"param_types",
	"terr",
	"values",
	"vals",
	"ferr",
	"tmp",
	"inputs",
	"event",
	"actual",
	"i",
	"k",
	"t",
	"items",
	"item",
	"ierr",
	"fields",
	"current",
	"vv",
	"ok",
	"arr",
	"tup",
	"total",
	"next",
	"sz",
	"serr",
	"n",
	"base",
	"base_pos",
	"tail_pos",
	"next_head",
	"r",
	"view",
	"verr",
	"count",
	"lerr",
	"target",
	"cursor",
	"head_end",
	"r_off",
	"budget_values",
	"budget_zero",
}

@(private, require_results)
has_numeric_suffix :: proc(name, prefix: string) -> bool {
	if len(name) <= len(prefix) || !strings.has_prefix(name, prefix) {
		return false
	}
	for i in len(prefix) ..< len(name) {
		if !is_digit(name[i]) {
			return false
		}
	}
	return true
}

// is_reserved_generator_name reports whether a sanitized ABI parameter name
// collides with a local, loop variable, import or generated helper name.
@(private, require_results)
is_reserved_generator_name :: proc(name, helper_prefix: string) -> bool {
	for reserved in GENERATOR_RESERVED {
		if name == reserved {
			return true
		}
	}
	if has_numeric_suffix(name, "val_") ||
		has_numeric_suffix(name, "err_") ||
		has_numeric_suffix(name, "item_") ||
		has_numeric_suffix(name, "i_") {
		return true
	}
	if len(helper_prefix) > 0 && strings.has_prefix(name, helper_prefix) {
		rest := name[len(helper_prefix):]
		if rest == "_parse_types" || rest == "_destroy_types" {
			return true
		}
		if has_numeric_suffix(rest, "_to_abi_") ||
			has_numeric_suffix(rest, "_from_abi_") ||
			has_numeric_suffix(rest, "_destroy_") ||
			has_numeric_suffix(rest, "_free_borrowed_") ||
			has_numeric_suffix(rest, "_enc_size_") ||
			has_numeric_suffix(rest, "_enc_write_") ||
			has_numeric_suffix(rest, "_dec_") {
			return true
		}
	}
	return false
}

@(private)
append_byte :: proc(b: ^[dynamic]u8, c: u8) {
	_, _ = append(b, c)
}

// to_snake converts a Solidity identifier to an Odin snake_case
// identifier. CamelCase and acronyms split on word boundaries, and
// punctuation is treated as a separator.
@(private)
to_snake :: proc(s: string, allocator := context.allocator) -> string {
	out: [dynamic]u8
	out.allocator = allocator
	defer delete(out)
	last_us := false
	any := false
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if is_upper(c) {
			next_lower := i + 1 < len(s) && is_lower(s[i + 1])
			prev_lower_or_digit := i > 0 && (is_lower(s[i - 1]) || is_digit(s[i - 1]))
			prev_upper := i > 0 && is_upper(s[i - 1])
			if any && !last_us && (prev_lower_or_digit || (prev_upper && next_lower)) {
				append_byte(&out, '_')
			}
			append_byte(&out, c + 32)
			last_us = false
			any = true
		} else if is_lower(c) || is_digit(c) {
			if !any && is_digit(c) {
				append_byte(&out, '_')
			}
			append_byte(&out, c)
			last_us = false
			any = true
		} else if c == '_' || c == '-' || c == '$' || c == ' ' {
			if any && !last_us {
				append_byte(&out, '_')
				last_us = true
			}
		}
	}
	for len(out) > 0 && out[len(out) - 1] == '_' {
		resize(&out, len(out) - 1)
	}
	if len(out) == 0 {
		return ""
	}
	res, err := strings.clone_from_bytes(out[:], allocator)
	if err != nil {
		return ""
	}
	return res
}

// to_ada converts an identifier to Odin Ada_Case (words separated by
// underscores, each word capitalised).
@(private)
to_ada :: proc(s: string, allocator := context.allocator) -> string {
	snake := to_snake(s, allocator)
	out: [dynamic]u8
	out.allocator = allocator
	defer delete(out)
	word_start := true
	for i := 0; i < len(snake); i += 1 {
		c := snake[i]
		if c == '_' {
			append_byte(&out, '_')
			word_start = true
			continue
		}
		if word_start {
			if is_lower(c) {
				c -= 32
			}
			word_start = false
		}
		append_byte(&out, c)
	}
	if len(out) == 0 {
		return ""
	}
	res, err := strings.clone_from_bytes(out[:], allocator)
	if err != nil {
		return ""
	}
	return res
}

// to_upper_snake converts an identifier to SCREAMING_SNAKE_CASE.
@(private)
to_upper_snake :: proc(s: string, allocator := context.allocator) -> string {
	snake := to_snake(s, allocator)
	out: [dynamic]u8
	out.allocator = allocator
	defer delete(out)
	for i := 0; i < len(snake); i += 1 {
		c := snake[i]
		if is_lower(c) {
			c -= 32
		}
		append_byte(&out, c)
	}
	if len(out) == 0 {
		return ""
	}
	res, err := strings.clone_from_bytes(out[:], allocator)
	if err != nil {
		return ""
	}
	return res
}

// safe_field_name sanitises an ABI field/parameter name for Odin and
// falls back to fallback when the result is empty or a keyword.
@(private)
safe_field_name :: proc(raw: string, fallback: string, allocator := context.allocator) -> string {
	name := to_snake(raw, allocator)
	if len(name) == 0 || is_keyword(name) {
		if len(name) == 0 {
			return fallback
		}
		return concat_name(name, "_", allocator)
	}
	return name
}

// concat_name concatenates two strings into allocator.
@(private)
concat_name :: proc(a, b: string, allocator := context.allocator) -> string {
	out: [dynamic]u8
	out.allocator = allocator
	defer delete(out)
	for i := 0; i < len(a); i += 1 {
		append_byte(&out, a[i])
	}
	for i := 0; i < len(b); i += 1 {
		append_byte(&out, b[i])
	}
	res, err := strings.clone_from_bytes(out[:], allocator)
	if err != nil {
		return ""
	}
	return res
}

// make_unique_name appends _2, _3, ... until candidate is not in used.
@(private)
make_unique_name :: proc(candidate: string, used: ^[dynamic]string, allocator := context.allocator) -> string {
	name := candidate
	suffix := 2
	for name_in_used(used, name) {
		digits := fmt_int(suffix, allocator)
		name = concat_name(concat_name(candidate, "_", allocator), digits, allocator)
		suffix += 1
	}
	append(used, name)
	return name
}

@(private, require_results)
name_in_used :: proc(used: ^[dynamic]string, name: string) -> bool {
	for item in used^ {
		if item == name {
			return true
		}
	}
	return false
}

// fmt_int renders a decimal non-negative integer.
@(private)
fmt_int :: proc(v: int, allocator := context.allocator) -> string {
	if v == 0 {
		res, err := strings.clone_from_bytes([]u8{'0'}, allocator)
		if err != nil {
			return ""
		}
		return res
	}
	buf: [32]u8
	pos := len(buf)
	n := v
	for n > 0 {
		pos -= 1
		buf[pos] = u8('0' + (n % 10))
		n /= 10
	}
	res, err := strings.clone_from_bytes(buf[pos:], allocator)
	if err != nil {
		return ""
	}
	return res
}

@(private)
valid_identifier :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	if !(is_lower(s[0]) || is_upper(s[0]) || s[0] == '_') {
		return false
	}
	for i := 1; i < len(s); i += 1 {
		c := s[i]
		if !(is_lower(c) || is_upper(c) || is_digit(c) || c == '_') {
			return false
		}
	}
	return true
}
