// Remaining primitive codecs, signature validation, and the generic
// owned Value tree. Portable: no OS calls. Complements wire.odin.
package dbus

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"

// Maximum container nesting in a signature or value (D-Bus spec: 32).
MAX_DEPTH :: 32

w_i16 :: proc(w: ^Writer, v: i16) {
	w_align(w, 2)
	u := u16(v)
	append(&w.buf, u8(u), u8(u >> 8))
}

w_u16 :: proc(w: ^Writer, v: u16) {
	w_align(w, 2)
	append(&w.buf, u8(v), u8(v >> 8))
}

w_i64 :: proc(w: ^Writer, v: i64) {
	w_u64(w, u64(v))
}

w_u64 :: proc(w: ^Writer, v: u64) {
	w_align(w, 8)
	append(&w.buf, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24),
		u8(v >> 32), u8(v >> 40), u8(v >> 48), u8(v >> 56))
}

w_f64 :: proc(w: ^Writer, v: f64) {
	w_u64(w, transmute(u64)v)
}

w_unix_fd :: proc(w: ^Writer, v: u32) {
	w_u32(w, v)
}

r_u16 :: proc(r: ^Reader) -> u16 {
	if !r_align(r, 2) {
		return 0
	}
	b := r_take(r, 2)
	if !r.ok {
		return 0
	}
	return u16(b[0]) | u16(b[1]) << 8
}

r_i16 :: proc(r: ^Reader) -> i16 {
	return i16(r_u16(r))
}

r_u64 :: proc(r: ^Reader) -> u64 {
	if !r_align(r, 8) {
		return 0
	}
	b := r_take(r, 8)
	if !r.ok {
		return 0
	}
	return u64(b[0]) | u64(b[1]) << 8 | u64(b[2]) << 16 | u64(b[3]) << 24 |
		u64(b[4]) << 32 | u64(b[5]) << 40 | u64(b[6]) << 48 | u64(b[7]) << 56
}

r_i64 :: proc(r: ^Reader) -> i64 {
	return i64(r_u64(r))
}

r_f64 :: proc(r: ^Reader) -> f64 {
	return transmute(f64)r_u64(r)
}

r_unix_fd :: proc(r: ^Reader) -> u32 {
	return r_u32(r)
}

r_object_path :: proc(r: ^Reader) -> string {
	return r_string(r)
}

// w_array_begin writes the u32 length placeholder and aligns to the
// element alignment; pair with w_array_end to patch the length.
w_array_begin :: proc(w: ^Writer, elem_align: int) -> (len_pos: int, start: int) {
	w_align(w, 4)
	len_pos = len(w.buf)
	append(&w.buf, 0, 0, 0, 0)
	w_align(w, elem_align)
	return len_pos, len(w.buf)
}

w_array_end :: proc(w: ^Writer, len_pos, start: int) {
	n := u32(len(w.buf) - start)
	w.buf[len_pos] = u8(n)
	w.buf[len_pos + 1] = u8(n >> 8)
	w.buf[len_pos + 2] = u8(n >> 16)
	w.buf[len_pos + 3] = u8(n >> 24)
}

// Signature validation. A dict entry {kv} is only valid directly as
// an array element; its key must be a basic type. Structs must be
// non-empty and closed. Container nesting is bounded by MAX_DEPTH.
parse_dict_entry :: proc(sig: []u8, depth: int) -> (int, bool) {
	if depth > MAX_DEPTH || len(sig) < 4 || sig[0] != '{' {
		return 0, false
	}
	if !is_basic_char(sig[1]) {
		return 0, false
	}
	n, ok := parse_complete(sig[2:], depth + 1)
	if !ok {
		return 0, false
	}
	end := 2 + n
	if end >= len(sig) || sig[end] != '}' {
		return 0, false
	}
	return end + 1, true
}

is_basic_char :: proc(c: u8) -> bool {
	switch c {
	case 'y', 'b', 'n', 'q', 'i', 'u', 'x', 't', 'd', 'h', 's', 'o', 'g':
		return true
	case:
		return false
	}
}

// parse_complete returns the byte length of one complete type at
// the start of sig, or false when malformed or nested past MAX_DEPTH.
parse_complete :: proc(sig: []u8, depth: int) -> (int, bool) {
	if len(sig) == 0 || depth > MAX_DEPTH {
		return 0, false
	}
	switch sig[0] {
	case 'y', 'b', 'n', 'q', 'i', 'u', 'x', 't', 'd', 'h', 's', 'o', 'g', 'v':
		return 1, true
	case 'a':
		if len(sig) < 2 {
			return 0, false
		}
		if sig[1] == '{' {
			n, ok := parse_dict_entry(sig[1:], depth + 1)
			return 1 + n, ok
		}
		n, ok := parse_complete(sig[1:], depth + 1)
		return 1 + n, ok
	case '(':
		idx := 1
		fields := 0
		for idx < len(sig) && sig[idx] != ')' {
			n, ok := parse_complete(sig[idx:], depth + 1)
			if !ok {
				return 0, false
			}
			idx += n
			fields += 1
		}
		if fields == 0 || idx >= len(sig) {
			return 0, false
		}
		return idx + 1, true
	case:
		return 0, false
	}
}

// valid_signature reports whether sig is a well-formed D-Bus type
// signature (zero or more complete types, at most 255 bytes).
valid_signature :: proc(sig: string) -> bool {
	if len(sig) > 255 || !utf8.valid_string(sig) {
		return false
	}
	b := transmute([]u8)sig
	idx := 0
	for idx < len(b) {
		n, ok := parse_complete(b[idx:], 0)
		if !ok {
			return false
		}
		idx += n
	}
	return true
}

// valid_complete_type reports whether sig is exactly one complete type.
valid_complete_type :: proc(sig: string) -> bool {
	if len(sig) == 0 || len(sig) > 255 {
		return false
	}
	n, ok := parse_complete(transmute([]u8)sig, 0)
	return ok && n == len(sig)
}

// One struct value: its fields in signature order.
Struct_Value :: struct {
	fields: []Value,
}

// One variant value: the contained signature and boxed value.
Variant_Value :: struct {
	sig: string,
	val: ^Value,
}

// One dict entry (an array of these is a dict).
Dict_Entry :: struct {
	key, val: Value,
}

// Value is an owned D-Bus value tree. Strings inside a Value from
// read_value/value_clone are allocated copies; free them with
// value_free using the same allocator. A string member serves
// s, o and g writes (the signature picks the wire form); a u32
// member serves both u and h. The zero Value is u8(0); read_value
// reports failure through its bool result, not a nil Value.
Value :: union {
	u8,
	bool,
	i16,
	u16,
	i32,
	u32,
	i64,
	u64,
	f64,
	string,
	[]Value,
	[]Dict_Entry,
	Struct_Value,
	Variant_Value,
}

// name of the dynamic member kind, for tests and debugging.
value_kind :: proc(v: Value) -> string {
	switch _ in v {
	case u8: return "y"
	case bool: return "b"
	case i16: return "n"
	case u16: return "q"
	case i32: return "i"
	case u32: return "u"
	case i64: return "x"
	case u64: return "t"
	case f64: return "d"
	case string: return "s"
	case []Value: return "a"
	case []Dict_Entry: return "a{"
	case Struct_Value: return "("
	case Variant_Value: return "v"
	}
	return ""
}

// value_clone deep-copies v with allocator (strings included).
value_clone :: proc(v: Value, allocator: runtime.Allocator) -> Value {
	switch val in v {
	case string:
		cloned, err := strings.clone(val, allocator)
		if err != nil {
			return ""
		}
		return cloned
	case []Value:
		out := make([dynamic]Value, allocator)
		for item in val {
			append(&out, value_clone(item, allocator))
		}
		return out[:]
	case []Dict_Entry:
		out := make([dynamic]Dict_Entry, allocator)
		for entry in val {
			append(&out, Dict_Entry{key = value_clone(entry.key, allocator), val = value_clone(entry.val, allocator)})
		}
		return out[:]
	case Struct_Value:
		out := make([dynamic]Value, allocator)
		for field in val.fields {
			append(&out, value_clone(field, allocator))
		}
		return Struct_Value{fields = out[:]}
	case Variant_Value:
		if val.val == nil {
			return u8(0)
		}
		sig_clone, err := strings.clone(val.sig, allocator)
		if err != nil {
			return u8(0)
		}
		boxed := new(Value, allocator)
		boxed^ = value_clone(val.val^, allocator)
		return Variant_Value{sig = sig_clone, val = boxed}
	case u8, bool, i16, u16, i32, u32, i64, u64, f64:
		return v
	}
	return v
}

// value_free releases every allocation owned by a Value produced by
// read_value or value_clone. Do not call it on Values built from
// string literals or caller-owned slices.
value_free :: proc(v: Value, allocator: runtime.Allocator) {
	switch val in v {
	case string:
		if len(val) > 0 {
			delete(val, allocator)
		}
	case []Value:
		for item in val {
			value_free(item, allocator)
		}
		delete(val, allocator)
	case []Dict_Entry:
		for entry in val {
			value_free(entry.key, allocator)
			value_free(entry.val, allocator)
		}
		delete(val, allocator)
	case Struct_Value:
		for field in val.fields {
			value_free(field, allocator)
		}
		delete(val.fields, allocator)
	case Variant_Value:
		if val.val != nil {
			value_free(val.val^, allocator)
			free(val.val, allocator)
		}
		if len(val.sig) > 0 {
			delete(val.sig, allocator)
		}
	case u8, bool, i16, u16, i32, u32, i64, u64, f64:
	}
}
