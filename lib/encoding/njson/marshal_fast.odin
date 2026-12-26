// Fast local struct and field marshal emitters for typed JSON marshaling.
package njson
import "base:intrinsics"
import "base:runtime"
import "onaz:encoding/codec"
@(private, require_results) mar_emit_fast :: #force_inline proc(
	m: ^Marshal_Ctx,
	ptr: rawptr,
	kind: Field_Kind,
	tid: typeid,
	depth: int,
) -> Marshal_Error {
	lw := Mar_LW{w = &m.w, data = m.w.data, pos = m.w.pos, cap = m.w.cap}
	if err := mar_emit_fast_local(m, &lw, ptr, kind, tid, depth, m.opts.escape_html); err != .None { return err }
	m.w.data = lw.data
	m.w.pos = lw.pos
	m.w.cap = lw.cap
	return .None
}
@(private, require_results) mar_emit_bit_set :: proc(
	m: ^Marshal_Ctx,
	data: rawptr,
	info: ^runtime.Type_Info_Bit_Set,
	size: int,
	depth: int,
) -> Marshal_Error {
	bits, ok := codec.read_bit_set_bits(data, size)
	if !ok { return .Unsupported_Type }
	if !mar_put_byte(&m.w, '[') { return .Out_Of_Memory }
	if bits == 0 {
		if !mar_put_byte(&m.w, ']') { return .Out_Of_Memory }
		return .None
	}
	elem_ti := runtime.type_info_base(info.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	first := true
	if is_enum {
		for ev, idx in eti.values {
			bit := i64(ev) - info.lower
			if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 { continue }
			if !mar_item_sep(m, &first, depth + 1) { return .Out_Of_Memory }
			if m.opts.use_enum_names {
				if err := mar_emit_string_slice(m, transmute([]u8)eti.names[idx]); err != .None { return err }
			} else if !emit_i64(&m.w, i64(ev)) {
				return .Out_Of_Memory
			}
		}
	} else {
		for bval := info.lower; bval <= info.upper; bval += 1 {
			bit := bval - info.lower
			if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 { continue }
			if !mar_item_sep(m, &first, depth + 1) { return .Out_Of_Memory }
			if !emit_i64(&m.w, bval) { return .Out_Of_Memory }
		}
	}
	return mar_close_container(m, first, ']', depth)
}
@(private, require_results) mar_emit_seq :: proc(m: ^Marshal_Ctx, v: any, ti: ^runtime.Type_Info, depth: int) -> Marshal_Error {
	base, count, elem := codec.sequence_raw_view(v, ti)
	w := &m.w
	if !mar_put_byte(w, '[') { return .Out_Of_Memory }
	if count == 0 {
		if !mar_put_byte(w, ']') { return .Out_Of_Memory }
		return .None
	}
	elem_kind := mar_kind_for(elem, len(m.opts.custom_marshalers) > 0)
	per_byte_hint := 16
	if elem_kind == .Struct { per_byte_hint = 128 } else if elem_kind != .Generic { per_byte_hint = 12 }
	if count > 0 && count <= (max(int) - w.pos) / per_byte_hint {
		if !mar_ensure(w, count * per_byte_hint) { return .Out_Of_Memory }
	}
	first := true
	child_depth := depth + 1
	for i in 0 ..< count {
		if !mar_item_sep(m, &first, child_depth) { return .Out_Of_Memory }
		ptr := rawptr(uintptr(base) + uintptr(i * elem.size))
		if err := mar_emit_fast(m, ptr, elem_kind, elem.id, child_depth); err != .None { return err }
	}
	return mar_close_container(m, first, ']', depth)
}
@(private) Mar_LW :: struct {
	w:    ^Buf_Writer,
	data: [^]u8,
	pos:  int,
	cap:  int,
}
@(private, require_results) mar_lw_ensure :: #force_inline proc(lw: ^Mar_LW, extra: int) -> bool {
	if extra <= lw.cap - lw.pos { return true }
	lw.w.data = lw.data
	lw.w.pos = lw.pos
	lw.w.cap = lw.cap
	if !mar_grow(lw.w, extra) { return false }
	lw.data = lw.w.data
	lw.pos = lw.w.pos
	lw.cap = lw.w.cap
	return true
}
@(private) mar_lw_sync :: #force_inline proc(lw: ^Mar_LW) {
	lw.w.data = lw.data
	lw.w.pos = lw.pos
	lw.w.cap = lw.cap
}
@(private) mar_lw_reload :: #force_inline proc(lw: ^Mar_LW) {
	lw.data = lw.w.data
	lw.pos = lw.w.pos
	lw.cap = lw.w.cap
}
// Bounds: caller reserves at least 4 writable bytes at data[p:]; every branch writes only offsets 0..3 inside that span. Alignment: byte stores. Lifetime: data buffer is live for the call.
@(private, require_results) mar_write_small_u64 :: #force_inline proc(data: [^]u8, p: int, v: u64) -> int #no_bounds_check {
	if v < 100 {
		if v < 10 {
			data[p] = u8('0' + v)
			return p + 1
		}
		r := int(v) * 2
		data[p] = DIGIT_TABLE[r]
		data[p + 1] = DIGIT_TABLE[r + 1]
		return p + 2
	}
	q := v / 100
	r := int(v - q * 100) * 2
	if q < 10 {
		data[p] = u8('0' + q)
		data[p + 1] = DIGIT_TABLE[r]
		data[p + 2] = DIGIT_TABLE[r + 1]
		return p + 3
	}
	qr := int(q) * 2
	data[p] = DIGIT_TABLE[qr]
	data[p + 1] = DIGIT_TABLE[qr + 1]
	data[p + 2] = DIGIT_TABLE[r]
	data[p + 3] = DIGIT_TABLE[r + 1]
	return p + 4
}
// Bounds: plain short path mar_lw_ensure(n+2) reserves the quote span then fast_copy_small writes n bytes; fallback syncs the writer which ensures its own writes. Alignment: byte/unaligned copy. Lifetime: lw and s live for the call.
@(private, require_results) mar_lw_emit_string :: #force_inline proc(lw: ^Mar_LW, s: []u8, html: bool) -> Marshal_Error #no_bounds_check {
	if !html && mar_is_plain_short(s) {
		n := len(s)
		if !mar_lw_ensure(lw, n + 2) { return .Out_Of_Memory }
		p := lw.pos
		lw.data[p] = '"'
		if n > 0 { fast_copy_small(&lw.data[p + 1], raw_data(s), n) }
		lw.data[p + 1 + n] = '"'
		lw.pos = p + n + 2
		return .None
	}
	mar_lw_sync(lw)
	if !writer_append_json_string(lw.w, s, html) { return .Out_Of_Memory }
	mar_lw_reload(lw)
	return .None
}
@(private, require_results) mar_emit_fast_local :: #force_inline proc(
	m: ^Marshal_Ctx,
	lw: ^Mar_LW,
	ptr: rawptr,
	kind: Field_Kind,
	tid: typeid,
	depth: int,
	html: bool,
) -> Marshal_Error {
	switch kind {
	case .Generic:
		mar_lw_sync(lw)
		err := mar_emit_value(m, any{ptr, tid}, depth)
		mar_lw_reload(lw)
		return err
	case .Struct:
		mar_lw_sync(lw)
		err := mar_emit_struct(m, any{ptr, tid}, depth)
		mar_lw_reload(lw)
		return err
	case .Cstring:
		cs := (^cstring)(ptr)^
		if cs == nil {
			if !mar_lw_ensure(lw, 4) { return .Out_Of_Memory }
			intrinsics.unaligned_store((^u32le)(&lw.data[lw.pos]), u32le(0x6c6c756e))
			lw.pos += 4
			return .None
		}
		return mar_lw_emit_string(lw, transmute([]u8)string(cs), html)
	case .Bool:
		v := (^bool)(ptr)^
		if !mar_lw_ensure(lw, 5) { return .Out_Of_Memory }
		if v {
			intrinsics.unaligned_store((^u32le)(&lw.data[lw.pos]), u32le(0x65757274))
			lw.pos += 4
		} else {
			intrinsics.unaligned_store((^u32le)(&lw.data[lw.pos]), u32le(0x736c6166))
			lw.data[lw.pos + 4] = 'e'
			lw.pos += 5
		}
		return .None
	case .String: return mar_lw_emit_string(lw, transmute([]u8)(^string)(ptr)^, html)
	case .I64:
		v := (^i64)(ptr)^
		if v >= 0 && v < 10000 {
			if !mar_lw_ensure(lw, 4) { return .Out_Of_Memory }
			lw.pos = mar_write_small_u64(lw.data, lw.pos, u64(v))
			return .None
		}
		mar_lw_sync(lw)
		if !emit_i64(lw.w, v) { return .Out_Of_Memory }
		mar_lw_reload(lw)
		return .None
	case .U16:
		v := u64((^u16)(ptr)^)
		if v < 10000 {
			if !mar_lw_ensure(lw, 4) { return .Out_Of_Memory }
			lw.pos = mar_write_small_u64(lw.data, lw.pos, v)
			return .None
		}
		mar_lw_sync(lw)
		if !emit_u64(lw.w, v) { return .Out_Of_Memory }
		mar_lw_reload(lw)
		return .None
	case .U64:
		v := (^u64)(ptr)^
		if v < 10000 {
			if !mar_lw_ensure(lw, 4) { return .Out_Of_Memory }
			lw.pos = mar_write_small_u64(lw.data, lw.pos, v)
			return .None
		}
		mar_lw_sync(lw)
		if !emit_u64(lw.w, v) { return .Out_Of_Memory }
		mar_lw_reload(lw)
		return .None
	case .F64:
		fv := (^f64)(ptr)^
		mar_lw_sync(lw)
		err := emit_float(lw.w, transmute(u64)fv)
		mar_lw_reload(lw)
		return err
	}
	return .None
}
// Bounds: mar_lw_ensure reserves 16 bytes for key qwords and scalar/string helpers reserve exact spans; entries are range-indexed and key offsets come from plan key_buf. Alignment: unaligned u64le key stores. Lifetime: m, v and plan live; local state syncs on fallbacks.
@(private, require_results) mar_emit_struct_compact :: proc(m: ^Marshal_Ctx, v: any, plan: Field_Plan, depth: int) -> Marshal_Error #no_bounds_check {
	w := &m.w
	if plan.all_short {
		lw := Mar_LW{w = w, data = w.data, pos = w.pos, cap = w.cap}
		if !mar_lw_ensure(&lw, 1) { return .Out_Of_Memory }
		lw.data[lw.pos] = '{'
		lw.pos += 1
		html := m.opts.escape_html
		child_depth := depth + 1
		for idx in 0 ..< len(plan.entries) {
			e := &plan.entries[idx]
			if !mar_lw_ensure(&lw, 16) { return .Out_Of_Memory }
			lo, hi := e.comma_q0, e.comma_q1
			ln := e.comma_len
			if idx == 0 {
				lo, hi = e.key_q0, e.key_q1
				ln = e.key_len
			}
			intrinsics.unaligned_store((^u64le)(&lw.data[lw.pos]), u64le(lo))
			intrinsics.unaligned_store((^u64le)(&lw.data[lw.pos + 8]), u64le(hi))
			lw.pos += ln
			ptr := rawptr(uintptr(v.data) + uintptr(e.meta.offset))
			if err := mar_emit_fast_local(m, &lw, ptr, e.kind, e.meta.ti.id, child_depth, html); err != .None { return err }
		}
		if !mar_lw_ensure(&lw, 1) { return .Out_Of_Memory }
		lw.data[lw.pos] = '}'
		lw.pos += 1
		lw.w.data = lw.data
		lw.w.pos = lw.pos
		lw.w.cap = lw.cap
		return .None
	}
	if !mar_put_byte(w, '{') { return .Out_Of_Memory }
	first := true
	child_depth := depth + 1
	for e in plan.entries {
		ln := e.comma_len
		off := e.comma_off
		if first {
			ln = e.key_len
			off = e.key_off
			first = false
		}
		if !mar_ensure(w, ln) { return .Out_Of_Memory }
		intrinsics.mem_copy(&w.data[w.pos], &plan.key_buf[off], ln)
		w.pos += ln
		ptr := rawptr(uintptr(v.data) + uintptr(e.meta.offset))
		if err := mar_emit_fast(m, ptr, e.kind, e.meta.ti.id, child_depth); err != .None { return err }
	}
	if !mar_put_byte(w, '}') { return .Out_Of_Memory }
	return .None
}
// Bounds: pretty/compact key writes reserve key_len/comma_len via mar_ensure/mar_lw_ensure; plan offsets lie inside plan.key_buf by construction. Alignment: byte/unaligned copies. Lifetime: m, v, opts and resolved plan live for call.
@(private, require_results) mar_emit_struct :: proc(m: ^Marshal_Ctx, v: any, depth: int) -> Marshal_Error #no_bounds_check {
	plan: Field_Plan
	if m.last_plan_ok && m.last_plan_tid == v.id {
		plan = m.last_plan
	} else {
		ok: bool
		plan, ok = mar_plan_get(m, v.id)
		if !ok { return .Out_Of_Memory }
	}
	if !m.pretty && !plan.has_omit && !m.opts.omit_empty_all { return mar_emit_struct_compact(m, v, plan, depth) }
	w := &m.w
	if !mar_put_byte(w, '{') { return .Out_Of_Memory }
	first := true
	child_depth := depth + 1
	has_hooks := len(m.opts.custom_marshalers) > 0
	for e in plan.entries {
		f := e.meta
		if f.omit_empty || m.opts.omit_empty_all {
			fv := any{rawptr(uintptr(v.data) + f.offset), f.ti.id}
			has_hook := false
			if has_hooks { _, has_hook = mar_find_hook(m, fv.id) }
			if !has_hook && codec.is_empty_any(fv) { continue }
		}
		if m.pretty {
			if !mar_item_sep(m, &first, child_depth) { return .Out_Of_Memory }
			if !mar_ensure(w, e.key_len + 1) { return .Out_Of_Memory }
			intrinsics.mem_copy(&w.data[w.pos], &plan.key_buf[e.key_off], e.key_len)
			w.pos += e.key_len
			w.data[w.pos] = ' '
			w.pos += 1
		} else {
			off := e.comma_off if !first else e.key_off
			ln := e.comma_len if !first else e.key_len
			first = false
			if !mar_ensure(w, ln) { return .Out_Of_Memory }
			intrinsics.mem_copy(&w.data[w.pos], &plan.key_buf[off], ln)
			w.pos += ln
		}
		ptr := rawptr(uintptr(v.data) + f.offset)
		if err := mar_emit_fast(m, ptr, e.kind, f.ti.id, child_depth); err != .None { return err }
	}
	return mar_close_container(m, first, '}', depth)
}
