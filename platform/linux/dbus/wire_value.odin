// Generic signature-driven Value reader/writer over wire.odin.
// read_value produces owned Values (strings are copies); write_value
// returns false on a signature/type mismatch, leaving the writer
// partially filled for the caller to discard.
package dbus

import "base:runtime"
import "core:strings"

// read_value reads one complete type (sig) from r. The result is
// owned by the caller under allocator; release with value_free.
read_value :: proc(r: ^Reader, sig: string, allocator := context.temp_allocator) -> (Value, bool) {
	if !valid_complete_type(sig) {
		r.ok = false
		return u8(0), false
	}
	return read_value_depth(r, sig, allocator, 0)
}

read_value_depth :: proc(r: ^Reader, sig: string, allocator: runtime.Allocator, depth: int) -> (Value, bool) {
	if depth > MAX_DEPTH || !r.ok {
		r.ok = false
		return u8(0), false
	}
	switch sig[0] {
	case 'y':
		return r_u8(r), r.ok
	case 'b':
		return r_bool(r), r.ok
	case 'n':
		return r_i16(r), r.ok
	case 'q':
		return r_u16(r), r.ok
	case 'i':
		return r_i32(r), r.ok
	case 'u', 'h':
		return r_u32(r), r.ok
	case 'x':
		return r_i64(r), r.ok
	case 't':
		return r_u64(r), r.ok
	case 'd':
		return r_f64(r), r.ok
	case 's', 'o':
		return read_owned_string(r_string(r), r, allocator)
	case 'g':
		return read_owned_string(r_signature(r), r, allocator)
	case 'v':
		return read_variant(r, allocator, depth)
	case 'a':
		if len(sig) > 1 && sig[1] == '{' {
			return read_dict(r, sig, allocator, depth)
		}
		return read_array(r, sig, allocator, depth)
	case '(':
		return read_struct(r, sig, allocator, depth)
	case:
		r.ok = false
		return u8(0), false
	}
}

read_owned_string :: proc(s: string, r: ^Reader, allocator: runtime.Allocator) -> (Value, bool) {
	if !r.ok {
		return u8(0), false
	}
	cloned, err := strings.clone(s, allocator)
	if err != nil {
		r.ok = false
		return u8(0), false
	}
	return cloned, true
}

read_variant :: proc(r: ^Reader, allocator: runtime.Allocator, depth: int) -> (Value, bool) {
	sig := r_signature(r)
	if !r.ok || !valid_complete_type(sig) {
		r.ok = false
		return u8(0), false
	}
	inner, ok := read_value_depth(r, sig, allocator, depth + 1)
	if !ok {
		return u8(0), false
	}
	sig_owned, err := strings.clone(sig, allocator)
	if err != nil {
		value_free(inner, allocator)
		r.ok = false
		return u8(0), false
	}
	boxed := new(Value, allocator)
	boxed^ = inner
	return Variant_Value{sig = sig_owned, val = boxed}, true
}

read_array :: proc(r: ^Reader, sig: string, allocator: runtime.Allocator, depth: int) -> (Value, bool) {
	elem_len := complete_type_len(transmute([]u8)sig[1:])
	if elem_len <= 0 {
		r.ok = false
		return u8(0), false
	}
	elem_sig := sig[1:1 + elem_len]
	end, ok := r_array_end(r, type_align(transmute([]u8)elem_sig))
	if !ok {
		return u8(0), false
	}
	out := make([dynamic]Value, allocator)
	for r.pos < end {
		item, iok := read_value_depth(r, elem_sig, allocator, depth + 1)
		if !iok || r.pos > end {
			r.ok = false
			value_free(out[:], allocator)
			return u8(0), false
		}
		append(&out, item)
	}
	if r.pos != end {
		r.ok = false
		value_free(out[:], allocator)
		return u8(0), false
	}
	return out[:], true
}

read_dict :: proc(r: ^Reader, sig: string, allocator: runtime.Allocator, depth: int) -> (Value, bool) {
	end, ok := r_array_end(r, 8)
	if !ok {
		return u8(0), false
	}
	key_sig := sig[2:3]
	val_sig := sig[3:len(sig) - 1]
	out := make([dynamic]Dict_Entry, allocator)
	for r.pos < end {
		if !r_align(r, 8) || r.pos > end {
			r.ok = false
			value_free(out[:], allocator)
			return u8(0), false
		}
		key, kok := read_value_depth(r, key_sig, allocator, depth + 1)
		if !kok {
			value_free(out[:], allocator)
			return u8(0), false
		}
		val, vok := read_value_depth(r, val_sig, allocator, depth + 1)
		if !vok || r.pos > end {
			r.ok = false
			value_free(key, allocator)
			value_free(out[:], allocator)
			return u8(0), false
		}
		append(&out, Dict_Entry{key = key, val = val})
	}
	if r.pos != end {
		r.ok = false
		value_free(out[:], allocator)
		return u8(0), false
	}
	return out[:], true
}

read_struct :: proc(r: ^Reader, sig: string, allocator: runtime.Allocator, depth: int) -> (Value, bool) {
	if !r_align(r, 8) {
		return u8(0), false
	}
	inner := sig[1:len(sig) - 1]
	out := make([dynamic]Value, allocator)
	idx := 0
	for idx < len(inner) {
		flen := complete_type_len(transmute([]u8)inner[idx:])
		if flen <= 0 || idx + flen > len(inner) {
			r.ok = false
			value_free(out[:], allocator)
			return u8(0), false
		}
		field, fok := read_value_depth(r, inner[idx:idx + flen], allocator, depth + 1)
		if !fok {
			value_free(out[:], allocator)
			return u8(0), false
		}
		append(&out, field)
		idx += flen
	}
	return Struct_Value{fields = out[:]}, true
}

// write_value writes v in the wire form of the complete type sig.
// Returns false on mismatch or invalid signature/depth.
write_value :: proc(w: ^Writer, sig: string, v: Value) -> bool {
	return write_value_depth(w, sig, v, 0)
}

write_value_depth :: proc(w: ^Writer, sig: string, v: Value, depth: int) -> bool {
	if depth > MAX_DEPTH || !valid_complete_type(sig) {
		return false
	}
	switch sig[0] {
	case 'y':
		val, ok := v.(u8)
		if !ok {
			return false
		}
		w_u8(w, val)
		return true
	case 'b':
		val, ok := v.(bool)
		if !ok {
			return false
		}
		w_bool(w, val)
		return true
	case 'n':
		val, ok := v.(i16)
		if !ok {
			return false
		}
		w_i16(w, val)
		return true
	case 'q':
		val, ok := v.(u16)
		if !ok {
			return false
		}
		w_u16(w, val)
		return true
	case 'i':
		val, ok := v.(i32)
		if !ok {
			return false
		}
		w_i32(w, val)
		return true
	case 'u', 'h':
		val, ok := v.(u32)
		if !ok {
			return false
		}
		w_u32(w, val)
		return true
	case 'x':
		val, ok := v.(i64)
		if !ok {
			return false
		}
		w_i64(w, val)
		return true
	case 't':
		val, ok := v.(u64)
		if !ok {
			return false
		}
		w_u64(w, val)
		return true
	case 'd':
		val, ok := v.(f64)
		if !ok {
			return false
		}
		w_f64(w, val)
		return true
	case 's':
		val, ok := v.(string)
		if !ok {
			return false
		}
		w_string(w, val)
		return true
	case 'o':
		val, ok := v.(string)
		if !ok {
			return false
		}
		w_object_path(w, val)
		return true
	case 'g':
		val, ok := v.(string)
		if !ok {
			return false
		}
		w_signature(w, val)
		return true
	case 'v':
		return write_variant(w, v, depth)
	case 'a':
		if len(sig) > 1 && sig[1] == '{' {
			return write_dict(w, sig, v, depth)
		}
		return write_array(w, sig, v, depth)
	case '(':
		return write_struct(w, sig, v, depth)
	case:
		return false
	}
}

write_variant :: proc(w: ^Writer, v: Value, depth: int) -> bool {
	vv, ok := v.(Variant_Value)
	if !ok || vv.val == nil || !valid_complete_type(vv.sig) {
		return false
	}
	w_variant(w, vv.sig)
	return write_value_depth(w, vv.sig, vv.val^, depth + 1)
}

write_array :: proc(w: ^Writer, sig: string, v: Value, depth: int) -> bool {
	elem_len := complete_type_len(transmute([]u8)sig[1:])
	if elem_len <= 0 {
		return false
	}
	elem_sig := sig[1:1 + elem_len]
	items, ok := v.([]Value)
	if !ok {
		return false
	}
	len_pos, start := w_array_begin(w, type_align(transmute([]u8)elem_sig))
	for item in items {
		if !write_value_depth(w, elem_sig, item, depth + 1) {
			return false
		}
	}
	w_array_end(w, len_pos, start)
	return true
}

write_dict :: proc(w: ^Writer, sig: string, v: Value, depth: int) -> bool {
	entries, ok := v.([]Dict_Entry)
	if !ok {
		return false
	}
	key_sig := sig[2:3]
	val_sig := sig[3:len(sig) - 1]
	len_pos, start := w_array_begin(w, 8)
	for entry in entries {
		w_align(w, 8)
		if !write_value_depth(w, key_sig, entry.key, depth + 1) {
			return false
		}
		if !write_value_depth(w, val_sig, entry.val, depth + 1) {
			return false
		}
	}
	w_array_end(w, len_pos, start)
	return true
}

write_struct :: proc(w: ^Writer, sig: string, v: Value, depth: int) -> bool {
	st, ok := v.(Struct_Value)
	if !ok {
		return false
	}
	inner := sig[1:len(sig) - 1]
	w_align(w, 8)
	idx := 0
	field_i := 0
	for idx < len(inner) {
		flen := complete_type_len(transmute([]u8)inner[idx:])
		if flen <= 0 || field_i >= len(st.fields) {
			return false
		}
		if !write_value_depth(w, inner[idx:idx + flen], st.fields[field_i], depth + 1) {
			return false
		}
		idx += flen
		field_i += 1
	}
	return field_i == len(st.fields)
}
