// Enum, bit_set, and union decoding and enum marshaling for JSON.
package njson
import "base:runtime"
import "core:mem"
import "core:reflect"
import "onaz:encoding/codec"
@(private, require_results) mar_enum_signed :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_Enum, size: int, swap: bool) -> Marshal_Error {
	iv: i64
	switch size {
	case 1: iv = i64((^i8)(data)^)
	case 2: iv = i64(i16(mar_load_u16(data, swap)))
	case 4: iv = i64(i32(mar_load_u32(data, swap)))
	case 8: iv = i64(mar_load_u64(data, swap))
	case: return .Unsupported_Type
	}
	if m.opts.use_enum_names {
		for ev, idx in info.values {
			if i64(ev) == iv { return mar_emit_string_slice(m, transmute([]u8)info.names[idx]) }
		}
	}
	if !emit_i64(&m.w, iv) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_enum_unsigned :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_Enum, size: int, swap: bool) -> Marshal_Error {
	uv: u64
	switch size {
	case 1: uv = u64((^u8)(data)^)
	case 2: uv = u64(mar_load_u16(data, swap))
	case 4: uv = u64(mar_load_u32(data, swap))
	case 8: uv = mar_load_u64(data, swap)
	case: return .Unsupported_Type
	}
	if m.opts.use_enum_names {
		for ev, idx in info.values {
			if u64(i64(ev)) == uv { return mar_emit_string_slice(m, transmute([]u8)info.names[idx]) }
		}
	}
	if !emit_u64(&m.w, uv) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_emit_enum :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_Enum, size: int) -> Marshal_Error {
	base_ti := runtime.type_info_base(info.base)
	biti, is_int := base_ti.variant.(^runtime.Type_Info_Integer)
	if !is_int { return .Unsupported_Type }
	swap := mar_needs_swap(biti.endianness)
	if biti.signed { return mar_enum_signed(m, data, info, size, swap) }
	return mar_enum_unsigned(m, data, info, size, swap)
}
@(private, require_results) unmarshal_enum :: proc(
	u: ^Unmarshal_Ctx,
	dst: rawptr,
	eti: ^runtime.Type_Info_Enum,
	kind: Kind,
) -> Unmarshal_Error {
	bti := runtime.type_info_base(eti.base)
	biti, bok := bti.variant.(^runtime.Type_Info_Integer)
	if !bok { return fail(u, .Unsupported_Type, "unsupported enum backing type") }
	if kind == .String {
		start := u.c.pos
		s, _, serr := cursor_read_string(&u.c, &u.value_scratch)
		if serr.code != .None { return cursor_fail(u, serr) }
		for name, i in eti.names {
			if name == s {
				ev := i64(eti.values[i])
				ik := write_integer_checked(dst, biti, bti.size, ev, 0, false)
				if ik != .None { return fail_at(u, start, ik, "enum value out of range") }
				return {}
			}
		}
		return fail_at(u, start, .Type_Mismatch, "invalid enum value")
	}
	if kind == .Float { return decode_integer_token(u, biti, bti.size, dst) }
	return fail(u, .Type_Mismatch, "expected enum name or integer")
}
@(private, require_results) unmarshal_scalar :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	ti: ^runtime.Type_Info,
	kind: Kind,
) -> Unmarshal_Error {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_String:
		if v.encoding != .UTF_8 { return fail(u, .Unsupported_Type, "only UTF-8 strings are supported") }
		if kind != .String { return fail(u, .Type_Mismatch, "expected JSON string") }
		return decode_string_token(u, dst.data, v.is_cstring)
	case ^runtime.Type_Info_Boolean:
		if kind != .Bool { return fail(u, .Type_Mismatch, "expected JSON boolean") }
		b, berr := cursor_read_bool(&u.c)
		if berr.code != .None { return cursor_fail(u, berr) }
		(^bool)(dst.data)^ = b
		return {}
	case ^runtime.Type_Info_Integer:
		if kind != .Float { return fail(u, .Type_Mismatch, "expected JSON integer") }
		return decode_integer_token(u, v, ti.size, dst.data)
	case ^runtime.Type_Info_Float:
		if kind != .Float { return fail(u, .Type_Mismatch, "expected JSON number") }
		fv, ferr := cursor_read_f64(&u.c)
		if ferr.code != .None { return cursor_fail(u, ferr) }
		switch ti.size {
		case 2: (^f16)(dst.data)^ = f16(fv)
		case 4: (^f32)(dst.data)^ = f32(fv)
		case 8: (^f64)(dst.data)^ = fv
		case:
			return fail(u, .Unsupported_Type, "unsupported float size")
		}
		if endian_needs_swap(v.endianness) { reverse_bytes_in_place(dst.data, ti.size) }
		return {}
	case ^runtime.Type_Info_Enum: return unmarshal_enum(u, dst.data, v, kind)
	}
	return fail(u, .Unsupported_Type, "unsupported target type")
}
@(private, require_results) decode_bit_set_element :: proc(
	u: ^Unmarshal_Ctx,
	bti: ^runtime.Type_Info_Bit_Set,
	eti: ^runtime.Type_Info_Enum,
	is_enum: bool,
) -> (v: i64, err: Unmarshal_Error) {
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None { return 0, cursor_fail(u, kerr) }
	if kind == .String {
		if !is_enum || eti == nil { return 0, fail(u, .Type_Mismatch, "expected integer for bit_set") }
		s, _, serr := cursor_read_string(&u.c, &u.value_scratch)
		if serr.code != .None { return 0, cursor_fail(u, serr) }
		for name, i in eti.names {
			if name == s {
				return i64(eti.values[i]), {}
			}
		}
		return 0, fail(u, .Type_Mismatch, "invalid enum member in bit_set")
	}
	if kind != .Float { return 0, fail(u, .Type_Mismatch, "expected integer or enum string in bit_set") }
	pn, start, ierr := read_integer_number(u)
	if ierr.kind != .None { return 0, ierr }
	if pn.kind == .Uint {
		if pn.u_val > u64(max(i64)) { return 0, fail_at(u, start, .Integer_Overflow, "bit_set element out of range") }
		return i64(pn.u_val), {}
	}
	return pn.i_val, {}
}
@(private, require_results) unmarshal_bit_set :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	bti: ^runtime.Type_Info_Bit_Set,
	size: int,
) -> Unmarshal_Error {
	enter_err := cursor_enter_array(&u.c)
	if enter_err.code != .None { return cursor_fail(u, enter_err) }
	eti: ^runtime.Type_Info_Enum = nil
	is_enum := false
	if bti.elem != nil {
		elem_ti := runtime.type_info_base(bti.elem)
		if e, ok := elem_ti.variant.(^runtime.Type_Info_Enum); ok {
			eti = e
			is_enum = true
		}
	}
	bits := u128(0)
	first := true
	idx := 0
	for {
		more, nerr := cursor_next_elem(&u.c, &first)
		if nerr.code != .None { return cursor_fail(u, nerr) }
		if !more { break }
		codec.path_push_index(&u.path, idx)
		v, derr := decode_bit_set_element(u, bti, eti, is_enum)
		if derr.kind == .None {
			if v < bti.lower || v > bti.upper {
				derr = fail(u, .Integer_Overflow, "bit_set element out of range")
			} else if u128(v - bti.lower) >= 128 {
				derr = fail(u, .Integer_Overflow, "bit_set element out of range")
			}
		}
		codec.path_pop(&u.path)
		if derr.kind != .None { return derr }
		bits |= u128(1) << u128(v - bti.lower)
		idx += 1
	}
	switch size {
	case 0:
	case 1: (^u8)(dst.data)^ = u8(bits)
	case 2: (^u16)(dst.data)^ = u16(bits)
	case 4: (^u32)(dst.data)^ = u32(bits)
	case 8: (^u64)(dst.data)^ = u64(bits)
	case 16: (^u128)(dst.data)^ = bits
	case:
		return fail(u, .Unsupported_Type, "unsupported bit_set backing size")
	}
	return {}
}
@(private, require_results) score_union_variant :: proc(
	u: ^Unmarshal_Ctx,
	kind: Kind,
	num_is_float: bool,
	var_ti: ^runtime.Type_Info,
) -> int {
	base := runtime.type_info_base(var_ti)
	switch kind {
	case .Bool:
		_, ok := base.variant.(^runtime.Type_Info_Boolean)
		return 100 if ok else -1
	case .String:
		if s, ok := base.variant.(^runtime.Type_Info_String); ok { return 100 if s.encoding == .UTF_8 else -1 }
		if _, ok := base.variant.(^runtime.Type_Info_Enum); ok { return 90 }
		return -1
	case .Int, .Uint, .Float:
		if kind == .Float && num_is_float {
			_, ok := base.variant.(^runtime.Type_Info_Float)
			return 100 if ok else -1
		}
		if _, ok := base.variant.(^runtime.Type_Info_Integer); ok { return 100 }
		if _, ok := base.variant.(^runtime.Type_Info_Enum); ok { return 90 }
		if _, ok := base.variant.(^runtime.Type_Info_Float); ok { return 50 }
		return -1
	case .Array:
		#partial switch _ in base.variant {
		case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array,
			^runtime.Type_Info_Array, ^runtime.Type_Info_Bit_Set:
			return 100
		}
		return -1
	case .Object:
		if _, ok := base.variant.(^runtime.Type_Info_Struct); ok {
			fields := cached_unmarshal_fields(u, var_ti.id)
			look := u.c
			hits := 0
			if cursor_enter_object(&look).code == .None {
				first := true
				for {
					key, more, ferr := cursor_next_field(&look, &first, &u.key_scratch)
					if ferr.code != .None || !more { break }
					for f in fields {
						if f.name == key {
							hits += 1
							break
						}
					}
					if cursor_skip(&look).code != .None { break }
				}
			}
			return 100 + hits
		}
		if _, ok := base.variant.(^runtime.Type_Info_Map); ok { return 50 }
		return -1
	case .Null: return -1
	}
	return -1
}
@(private, require_results) cursor_number_is_float_literal :: proc(c: ^Cursor) -> bool {
	i := c.pos
	n := len(c.src)
	if i < n && (c.src[i] == '-' || c.src[i] == '+') { i += 1 }
	for i < n {
		ch := c.src[i]
		if ch == '.' || ch == 'e' || ch == 'E' { return true }
		if is_value_delim(ch) { break }
		i += 1
	}
	return false
}
@(private, require_results) unmarshal_union :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	uv: ^runtime.Type_Info_Union,
) -> Unmarshal_Error {
	if len(uv.variants) == 0 { return fail(u, .Unsupported_Type, "empty union has no variants") }
	if len(uv.variants) == 1 && !uv.no_nil {
		inner := uv.variants[0]
		mem.zero(dst.data, uv.size)
		if err := unmarshal_value(u, any{dst.data, inner.id}); err.kind != .None { return err }
		reflect.set_union_variant_type_info(dst, inner)
		return {}
	}
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None { return cursor_fail(u, kerr) }
	num_is_float := kind == .Float && cursor_number_is_float_literal(&u.c)
	best_score := -1
	best_ti: ^runtime.Type_Info = nil
	for vti in uv.variants {
		sc := score_union_variant(u, kind, num_is_float, vti)
		if sc > best_score {
			best_score = sc
			best_ti = vti
		}
	}
	if best_ti == nil || best_score < 0 { return fail(u, .Type_Mismatch, "no matching union variant for JSON value") }
	mem.zero(dst.data, uv.size)
	if err := unmarshal_value(u, any{dst.data, best_ti.id}); err.kind != .None { return err }
	reflect.set_union_variant_type_info(dst, best_ti)
	return {}
}
