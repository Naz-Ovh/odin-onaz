// Direct-to-buffer typed JSON marshaling from Odin values without building an
// intermediate DOM, with custom hooks, struct tags, maps, unions, and pretty
// printing.
package njson
import "base:intrinsics"
import "base:runtime"
import "core:reflect"
import "core:strings"
import "onaz:encoding/codec"
@(private) MARSHAL_RESERVE_HINT :: 1024
@(private) Field_Kind :: enum u8 { Generic, Struct, Bool, String, Cstring, I64, U16, U64, F64 }
@(private) Field_Plan_Entry :: struct {
	meta:      codec.Struct_Field_Meta,
	key_off:   int,
	key_len:   int,
	comma_off: int,
	comma_len: int,
	kind:      Field_Kind,
	key_q0:    u64,
	key_q1:    u64,
	comma_q0:  u64,
	comma_q1:  u64,
}
@(private) Field_Plan :: struct {
	entries:   []Field_Plan_Entry,
	key_buf:   []u8,
	has_omit:  bool,
	all_short: bool,
}
@(private) Marshal_Ctx :: struct {
	w:             Buf_Writer,
	opts:          Marshal_Options,
	alloc:         runtime.Allocator,
	cache:         codec.Field_Cache,
	last_tid:      typeid,
	last_fields:   []codec.Struct_Field_Meta,
	last_valid:    bool,
	cache_ready:   bool,
	plans:         map[typeid]Field_Plan,
	last_plan_tid: typeid,
	last_plan:     Field_Plan,
	last_plan_ok:  bool,
	pretty:        bool,
}
@(private, require_results) mar_find_hook :: proc(m: ^Marshal_Ctx, id: typeid) -> (Custom_Marshaler, bool) {
	if len(m.opts.custom_marshalers) == 0 { return nil, false }
	idx, ok := codec.find_hook_index(m.opts.custom_marshalers, id)
	if !ok { return nil, false }
	return m.opts.custom_marshalers[idx].fn, true
}
@(private, require_results) mar_cached_fields :: proc(m: ^Marshal_Ctx, tid: typeid) -> []codec.Struct_Field_Meta {
	if m.last_valid && m.last_tid == tid { return m.last_fields }
	if !m.cache_ready {
		codec.field_cache_init(&m.cache, m.alloc)
		m.cache_ready = true
	}
	fields := codec.field_cache_get(&m.cache, tid, "json")
	m.last_tid = tid
	m.last_fields = fields
	m.last_valid = true
	return fields
}
@(private, require_results) mar_invoke_hook :: proc(m: ^Marshal_Ctx, fn: Custom_Marshaler, v: any) -> Marshal_Error {
	if !writer_flush(&m.w) { return .Out_Of_Memory }
	sb := strings.Builder{buf = m.w.dst^}
	err := fn(&sb, v, &m.opts)
	m.w.dst^ = sb.buf
	writer_init(&m.w, m.w.dst)
	return err
}
@(private, require_results) mar_needs_swap :: #force_inline proc "contextless" (e: runtime.Platform_Endianness) -> bool {
	switch e {
	case .Platform: return false
	case .Little: return ODIN_ENDIAN != .Little
	case .Big: return ODIN_ENDIAN != .Big
	}
	return false
}
@(private, require_results) mar_load_u16 :: #force_inline proc(data: rawptr, swap: bool) -> u16 {
	x := (^u16)(data)^
	return intrinsics.byte_swap(x) if swap else x
}
@(private, require_results) mar_load_u32 :: #force_inline proc(data: rawptr, swap: bool) -> u32 {
	x := (^u32)(data)^
	return intrinsics.byte_swap(x) if swap else x
}
@(private, require_results) mar_load_u64 :: #force_inline proc(data: rawptr, swap: bool) -> u64 {
	x := (^u64)(data)^
	return intrinsics.byte_swap(x) if swap else x
}
@(private, require_results) mar_load_u128 :: #force_inline proc(data: rawptr, swap: bool) -> u128 {
	x := (^u128)(data)^
	return intrinsics.byte_swap(x) if swap else x
}
// mar_ensure keeps the cold buffer-growth path in one shared helper so hot
// marshal loops do not duplicate writer_grow's reserve logic per call site.
@(private, require_results) mar_ensure :: #force_inline proc(w: ^Buf_Writer, extra: int) -> bool {
	if extra <= w.cap - w.pos { return true }
	return mar_grow(w, extra)
}
@(private, require_results) mar_grow :: #force_no_inline proc(w: ^Buf_Writer, extra: int) -> bool {
	return writer_grow(w, w.pos + extra)
}
@(private, require_results) mar_put_byte :: #force_inline proc(w: ^Buf_Writer, c: u8) -> bool {
	if !mar_ensure(w, 1) { return false }
	w.data[w.pos] = c
	w.pos += 1
	return true
}
@(private, require_results) mar_emit_null :: #force_inline proc(m: ^Marshal_Ctx) -> Marshal_Error {
	if !writer_put_u32le(&m.w, u32le(0x6c6c756e)) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_emit_bool :: #force_inline proc(m: ^Marshal_Ctx, value: bool) -> Marshal_Error {
	w := &m.w
	if !mar_ensure(w, 5) { return .Out_Of_Memory }
	if value {
		intrinsics.unaligned_store((^u32le)(&w.data[w.pos]), u32le(0x65757274))
		w.pos += 4
	} else {
		intrinsics.unaligned_store((^u32le)(&w.data[w.pos]), u32le(0x736c6166))
		w.data[w.pos + 4] = 'e'
		w.pos += 5
	}
	return .None
}
// Bounds: mar_ensure(n+2) reserves the quote span before fast_copy_small writes exactly n bytes; fallback writer_append_json_string ensures its own writes. Alignment: byte/unaligned stores. Lifetime: w and s live for the call.
@(private, require_results) mar_emit_string_slice :: #force_inline proc(m: ^Marshal_Ctx, s: []u8) -> Marshal_Error #no_bounds_check {
	if !m.opts.escape_html && mar_is_plain_short(s) {
		n := len(s)
		w := &m.w
		if !mar_ensure(w, n + 2) { return .Out_Of_Memory }
		p := w.pos
		w.data[p] = '"'
		if n > 0 { fast_copy_small(&w.data[p + 1], raw_data(s), n) }
		w.data[p + 1 + n] = '"'
		w.pos = p + n + 2
		return .None
	}
	if !writer_append_json_string(&m.w, s, m.opts.escape_html) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_emit_string :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_String) -> Marshal_Error {
	if info.encoding != .UTF_8 { return .Unsupported_Type }
	if info.is_cstring {
		cs := (^cstring)(data)^
		if cs == nil { return mar_emit_null(m) }
		s := string(cs)
		return mar_emit_string_slice(m, transmute([]u8)s)
	}
	s := (^string)(data)^
	return mar_emit_string_slice(m, transmute([]u8)s)
}
@(private, require_results) mar_emit_int :: proc(
	m: ^Marshal_Ctx,
	data: rawptr,
	info: ^runtime.Type_Info_Integer,
	size: int,
) -> Marshal_Error {
	swap := mar_needs_swap(info.endianness)
	if info.signed {
		iv: i64
		switch size {
		case 1: iv = i64((^i8)(data)^)
		case 2: iv = i64(i16(mar_load_u16(data, swap)))
		case 4: iv = i64(i32(mar_load_u32(data, swap)))
		case 8: iv = i64(mar_load_u64(data, swap))
		case 16:
			v128 := i128(mar_load_u128(data, swap))
			if v128 < i128(min(i64)) || v128 > i128(max(i64)) { return .Unsupported_Type }
			iv = i64(v128)
		case: return .Unsupported_Type
		}
		if !emit_i64(&m.w, iv) { return .Out_Of_Memory }
		return .None
	}
	uv: u64
	switch size {
	case 1: uv = u64((^u8)(data)^)
	case 2: uv = u64(mar_load_u16(data, swap))
	case 4: uv = u64(mar_load_u32(data, swap))
	case 8: uv = mar_load_u64(data, swap)
	case 16:
		x := mar_load_u128(data, swap)
		if x > u128(max(u64)) { return .Unsupported_Type }
		uv = u64(x)
	case: return .Unsupported_Type
	}
	if !emit_u64(&m.w, uv) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_emit_float :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_Float, size: int) -> Marshal_Error {
	swap := mar_needs_swap(info.endianness)
	raw: u64
	switch size {
	case 2:
		fv := f64(transmute(f16)mar_load_u16(data, swap))
		raw = transmute(u64)fv
	case 4:
		fv := f64(transmute(f32)mar_load_u32(data, swap))
		raw = transmute(u64)fv
	case 8: raw = mar_load_u64(data, swap)
	case: return .Unsupported_Type
	}
	return emit_float(&m.w, raw)
}
@(private, require_results) mar_item_sep :: #force_inline proc(m: ^Marshal_Ctx, first: ^bool, depth: int) -> bool {
	if !first^ {
		if !mar_put_byte(&m.w, ',') { return false }
	}
	if m.pretty {
		if !writer_indent(&m.w, depth, m.opts.indent) { return false }
	}
	first^ = false
	return true
}
@(private, require_results) mar_emit_key_sep :: #force_inline proc(m: ^Marshal_Ctx, key: string) -> Marshal_Error {
	if !writer_append_json_string(&m.w, transmute([]u8)key, m.opts.escape_html) { return .Out_Of_Memory }
	if !mar_put_byte(&m.w, ':') { return .Out_Of_Memory }
	if m.pretty && !mar_put_byte(&m.w, ' ') { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_close_container :: #force_inline proc(m: ^Marshal_Ctx, first: bool, close_ch: u8, depth: int) -> Marshal_Error {
	if !first && m.pretty {
		if !writer_indent(&m.w, depth, m.opts.indent) { return .Out_Of_Memory }
	}
	if !mar_put_byte(&m.w, close_ch) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_kind_for :: proc(ti: ^runtime.Type_Info, has_hooks: bool) -> Field_Kind {
	if has_hooks { return .Generic }
	base := runtime.type_info_base(ti)
	#partial switch var in base.variant {
	case ^runtime.Type_Info_String:
		if var.encoding != .UTF_8 { return .Generic }
		if var.is_cstring { return .Cstring }
		return .String
	case ^runtime.Type_Info_Boolean: return .Bool
	case ^runtime.Type_Info_Integer:
		if mar_needs_swap(var.endianness) { return .Generic }
		if var.signed {
			if base.size == 8 { return .I64 }
			return .Generic
		}
		if base.size == 2 { return .U16 }
		if base.size == 8 { return .U64 }
		return .Generic
	case ^runtime.Type_Info_Float:
		if mar_needs_swap(var.endianness) { return .Generic }
		if base.size == 8 { return .F64 }
		return .Generic
	case ^runtime.Type_Info_Struct:
		if .raw_union in var.flags { return .Generic }
		return .Struct
	}
	return .Generic
}
@(private, require_results) mar_encode_key :: proc(dst: []u8, p: int, name: string, html: bool, comma: bool) -> int {
	pos := p
	if comma {
		dst[pos] = ','
		pos += 1
	}
	dst[pos] = '"'
	pos += 1
	for i in 0 ..< len(name) {
		c := name[i]
		if html && (c == '<' || c == '>' || c == '&') {
			seq := "\\u003c" if c == '<' else ("\\u003e" if c == '>' else "\\u0026")
			intrinsics.mem_copy(&dst[pos], raw_data(seq), 6)
			pos += 6
			continue
		}
		e := escape_table[c]
		if int(e.len) > 0 {
			intrinsics.mem_copy(&dst[pos], &e.seq[0], int(e.len))
			pos += int(e.len)
		} else {
			dst[pos] = c
			pos += 1
		}
	}
	dst[pos] = '"'
	dst[pos + 1] = ':'
	return pos + 2
}
@(private, require_results) mar_pack_prefixed :: proc(buf: []u8, off, ln: int) -> (lo, hi: u64) {
	for i in 0 ..< min(ln, 16) {
		b := u64(buf[off + i])
		if i < 8 {
			lo |= b << u64(i * 8)
		} else { hi |= b << u64((i - 8) * 8) }
	}
	return lo, hi
}
@(private, require_results) mar_plan_build :: #force_no_inline proc(m: ^Marshal_Ctx, tid: typeid) -> (plan: Field_Plan, ok: bool) {
	fields := mar_cached_fields(m, tid)
	max_total := 0
	has_omit := false
	for f in fields {
		max_total += (len(f.name) * 6 + 3) * 2 + 1
		if f.omit_empty { has_omit = true }
	}
	entries, eerr := make([]Field_Plan_Entry, len(fields), m.alloc)
	if eerr != nil { return {}, false }
	all_short := true
	key_buf: []u8
	if max_total > 0 {
		kb, kerr := make([]u8, max_total, m.alloc)
		if kerr != nil {
			delete(entries, m.alloc)
			return {}, false
		}
		key_buf = kb
	}
	has_hooks := len(m.opts.custom_marshalers) > 0
	pos := 0
	for f, i in fields {
		start := pos
		pos = mar_encode_key(key_buf, pos, f.name, m.opts.escape_html, false)
		comma_start := pos
		pos = mar_encode_key(key_buf, pos, f.name, m.opts.escape_html, true)
		key_ln := comma_start - start
		comma_ln := pos - comma_start
		if key_ln > 16 || comma_ln > 16 { all_short = false }
		kq0, kq1 := mar_pack_prefixed(key_buf, start, key_ln)
		cq0, cq1 := mar_pack_prefixed(key_buf, comma_start, comma_ln)
		entries[i] = Field_Plan_Entry{
			meta      = f,
			key_off   = start,
			key_len   = key_ln,
			comma_off = comma_start,
			comma_len = comma_ln,
			kind      = mar_kind_for(f.ti, has_hooks),
			key_q0    = kq0,
			key_q1    = kq1,
			comma_q0  = cq0,
			comma_q1  = cq1,
		}
	}
	return Field_Plan{entries = entries, key_buf = key_buf, has_omit = has_omit, all_short = all_short}, true
}
@(private, require_results) mar_plan_get :: #force_no_inline proc(m: ^Marshal_Ctx, tid: typeid) -> (Field_Plan, bool) {
	if m.last_plan_ok && m.last_plan_tid == tid { return m.last_plan, true }
	if m.opts.cache != nil {
		flags, hooks_hash := schema_marshal_flags(m.opts)
		key := Schema_Plan_Key{tid = tid, flags = flags, hooks_hash = hooks_hash}
		if cached, hit := schema_marshal_get(m.opts.cache, key); hit {
			m.last_plan = cached
			m.last_plan_tid = tid
			m.last_plan_ok = true
			return cached, true
		}
	}
	if m.plans == nil { m.plans = make(map[typeid]Field_Plan, 8, m.alloc) }
	if existing, found := m.plans[tid]; found {
		m.last_plan = existing
		m.last_plan_tid = tid
		m.last_plan_ok = true
		return existing, true
	}
	plan, ok := mar_plan_build(m, tid)
	if !ok { return {}, false }
	if m.opts.cache != nil {
		flags, hooks_hash := schema_marshal_flags(m.opts)
		schema_marshal_put(m.opts.cache, Schema_Plan_Key{tid = tid, flags = flags, hooks_hash = hooks_hash}, plan)
	}
	m.plans[tid] = plan
	m.last_plan = plan
	m.last_plan_tid = tid
	m.last_plan_ok = true
	return plan, true
}
@(private, require_results) mar_emit_value :: proc(m: ^Marshal_Ctx, v: any, depth: int) -> Marshal_Error {
	if v.data == nil || v.id == nil { return mar_emit_null(m) }
	if len(m.opts.custom_marshalers) > 0 {
		if fn, ok := mar_find_hook(m, v.id); ok { return mar_invoke_hook(m, fn, v) }
	}
	ti := runtime.type_info_base(type_info_of(v.id))
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_String: return mar_emit_string(m, v.data, var)
	case ^runtime.Type_Info_Boolean: return mar_emit_bool(m, (^bool)(v.data)^)
	case ^runtime.Type_Info_Integer: return mar_emit_int(m, v.data, var, ti.size)
	case ^runtime.Type_Info_Float: return mar_emit_float(m, v.data, var, ti.size)
	case ^runtime.Type_Info_Enum: return mar_emit_enum(m, v.data, var, ti.size)
	case ^runtime.Type_Info_Pointer:
		p := (^rawptr)(v.data)^
		if p == nil { return mar_emit_null(m) }
		if var.elem == nil { return .Unsupported_Type }
		return mar_emit_value(m, any{p, var.elem.id}, depth)
	case ^runtime.Type_Info_Union:
		vid := reflect.union_variant_typeid(v)
		if vid == nil { return mar_emit_null(m) }
		return mar_emit_value(m, any{v.data, vid}, depth)
	case ^runtime.Type_Info_Bit_Set: return mar_emit_bit_set(m, v.data, var, ti.size, depth)
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array: return mar_emit_seq(m, v, ti, depth)
	case ^runtime.Type_Info_Struct:
		if .raw_union in var.flags { return .Unsupported_Type }
		return mar_emit_struct(m, v, depth)
	case ^runtime.Type_Info_Map: return mar_emit_map(m, v, var, depth)
	case:
		return .Unsupported_Type
	}
}
// marshal_to_buffer appends the JSON serialization of v directly into dst.
@(require_results) marshal_to_buffer :: proc(dst: ^[dynamic]u8, v: any, opts := MARSHAL_DEFAULT) -> Marshal_Error {
	if dst == nil { return .Unsupported_Type }
	target := len(dst^) + MARSHAL_RESERVE_HINT
	if target > cap(dst^) {
		if err := non_zero_reserve(dst, target); err != .None { return .Out_Of_Memory }
	}
	alloc := dst.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	m := Marshal_Ctx{
		opts   = opts,
		alloc  = alloc,
		pretty = opts.indent > 0,
	}
	writer_init(&m.w, dst)
	defer if m.cache_ready {
		codec.field_cache_destroy(&m.cache)
	}
	defer if m.plans != nil {
		for _, plan in m.plans {
			if plan.entries != nil { delete(plan.entries, m.alloc) }
			if plan.key_buf != nil { delete(plan.key_buf, m.alloc) }
		}
		delete(m.plans)
	}
	if err := mar_emit_value(&m, v, 0); err != .None { return err }
	if !writer_flush(&m.w) { return .Out_Of_Memory }
	return .None
}
// marshal serializes v into owned JSON bytes allocated with allocator.
@(require_results) marshal :: proc(v: any, opts := MARSHAL_DEFAULT, allocator := context.allocator) -> ([]u8, Marshal_Error) {
	buf: [dynamic]u8
	buf.allocator = allocator
	if err := marshal_to_buffer(&buf, v, opts); err != .None {
		delete(buf)
		return nil, err
	}
	return buf[:], .None
}
// marshal_string serializes v into a JSON string allocated with allocator.
@(require_results) marshal_string :: proc(v: any, opts := MARSHAL_DEFAULT, allocator := context.allocator) -> (string, Marshal_Error) {
	bytes, err := marshal(v, opts, allocator)
	if err != .None { return "", err }
	return string(bytes), .None
}
