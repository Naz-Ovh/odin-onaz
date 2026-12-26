// Direct-from-Cursor JSON struct unmarshaling with zero DOM allocation.
// This file stays in one piece: release builds compile every file on its own,
// and splitting it made struct decoding 6% slower. Measure before you split it.
package njson
import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "onaz:encoding/codec"
@(private) Unmarshal_Field_Kind :: enum u8 {
	Generic,
	String,
	I64,
	Int,
	U16,
	U32,
	U64,
	F64,
	Bool,
	Struct,
	Slice,
}
@(private) Unmarshal_Field_Plan_Entry :: struct {
	meta:    codec.Struct_Field_Meta,
	kind:    Unmarshal_Field_Kind,
	key_len: int,
	quoted:  string,
	q0:      u64,
	q1:      u64,
	m0:      u64,
	m1:      u64,
	cq0:     u64,
	cq1:     u64,
	cm0:     u64,
	cm1:     u64,
}
@(private) Unmarshal_Field_Plan :: struct {
	entries: []Unmarshal_Field_Plan_Entry,
	key_buf: []u8,
}
@(private) Unmarshal_Ctx :: struct {
	opts:          Unmarshal_Options,
	alloc:         runtime.Allocator,
	c:             Cursor,
	cache:         codec.Field_Cache,
	path:          codec.Path_Stack,
	key_scratch:   [dynamic]u8,
	value_scratch: [dynamic]u8,
	last_tid:      typeid,
	last_fields:   []codec.Struct_Field_Meta,
	last_valid:    bool,
	plans:         map[typeid]Unmarshal_Field_Plan,
	last_plan_tid: typeid,
	last_plan:     Unmarshal_Field_Plan,
	last_plan_ok:  bool,
	wide_seen:     [dynamic][]u64,
	last_idx:      i32,
}
@(private, require_results) cached_unmarshal_fields :: proc(u: ^Unmarshal_Ctx, tid: typeid) -> []codec.Struct_Field_Meta {
	if u.last_valid && u.last_tid == tid { return u.last_fields }
	fields := codec.field_cache_get(&u.cache, tid, "json")
	u.last_tid = tid
	u.last_fields = fields
	u.last_valid = true
	return fields
}
@(private, require_results) json_key_hash :: proc(key: string) -> u64 {
	h := u64(1469598103934665603)
	for i in 0 ..< len(key) {
		h ~= u64(key[i])
		h *= 1099511628211
	}
	return h
}
@(private, require_results) unmarshal_kind_for :: proc(ti: ^runtime.Type_Info, has_hooks: bool) -> Unmarshal_Field_Kind {
	if has_hooks { return .Generic }
	base := runtime.type_info_base(ti)
	#partial switch v in base.variant {
	case ^runtime.Type_Info_String:
		if v.encoding != .UTF_8 || v.is_cstring { return .Generic }
		return .String
	case ^runtime.Type_Info_Boolean: return .Bool
	case ^runtime.Type_Info_Integer:
		if endian_needs_swap(v.endianness) { return .Generic }
		if v.signed {
			if base.id == typeid_of(int) { return .Int }
			if base.size == 8 { return .I64 }
			return .Generic
		}
		if base.size == 2 { return .U16 }
		if base.size == 4 { return .U32 }
		if base.size == 8 { return .U64 }
		return .Generic
	case ^runtime.Type_Info_Float:
		if base.size == 8 && !endian_needs_swap(v.endianness) { return .F64 }
		return .Generic
	case ^runtime.Type_Info_Struct:
		if .raw_union in v.flags { return .Generic }
		return .Struct
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array: return .Slice
	}
	return .Generic
}
@(private, require_results) unmarshal_plan_build :: #force_no_inline proc(u: ^Unmarshal_Ctx, tid: typeid) -> (plan: Unmarshal_Field_Plan, ok: bool) {
	fields := cached_unmarshal_fields(u, tid)
	entries, eerr := make([]Unmarshal_Field_Plan_Entry, len(fields), u.alloc)
	if eerr != nil {
		return {}, false
	}
	max_total := 0
	for f in fields {
		max_total += len(f.name) + 3
	}
	key_buf: []u8
	if max_total > 0 {
		kb, kerr := make([]u8, max_total, u.alloc)
		if kerr != nil {
			delete(entries, u.alloc)
			return {}, false
		}
		key_buf = kb
	}
	has_hooks := len(u.opts.custom_unmarshalers) > 0
	pos := 0
	for f, i in fields {
		klen := len(f.name) + 3
		key_buf[pos] = '"'
		for j in 0 ..< len(f.name) {
			key_buf[pos + 1 + j] = f.name[j]
		}
		key_buf[pos + 1 + len(f.name)] = '"'
		key_buf[pos + 2 + len(f.name)] = ':'
		q0, q1, m0, m1: u64
		for j in 0 ..< min(klen, 16) {
			b := u64(key_buf[pos + j])
			if j < 8 {
				q0 |= b << u64(j * 8)
				m0 |= u64(0xff) << u64(j * 8)
			} else {
				q1 |= b << u64((j - 8) * 8)
				m1 |= u64(0xff) << u64((j - 8) * 8)
			}
		}
		cq0, cq1, cm0, cm1: u64
		for j in 0 ..< min(klen + 1, 16) {
			b := u64(',')
			if j > 0 { b = u64(key_buf[pos + j - 1]) }
			if j < 8 {
				cq0 |= b << u64(j * 8)
				cm0 |= u64(0xff) << u64(j * 8)
			} else {
				cq1 |= b << u64((j - 8) * 8)
				cm1 |= u64(0xff) << u64((j - 8) * 8)
			}
		}
		entries[i] = Unmarshal_Field_Plan_Entry{
			meta    = f,
			kind    = unmarshal_kind_for(f.ti, has_hooks),
			key_len = klen,
			quoted  = string(key_buf[pos:pos + klen]),
			q0      = q0,
			q1      = q1,
			m0      = m0,
			m1      = m1,
			cq0     = cq0,
			cq1     = cq1,
			cm0     = cm0,
			cm1     = cm1,
		}
		pos += klen
	}
	return Unmarshal_Field_Plan{entries = entries, key_buf = key_buf}, true
}
@(private, require_results) unmarshal_plan_get :: #force_no_inline proc(u: ^Unmarshal_Ctx, tid: typeid) -> (plan: Unmarshal_Field_Plan, ok: bool) {
	if u.last_plan_ok && u.last_plan_tid == tid { return u.last_plan, true }
	if u.opts.cache != nil {
		flags, hooks_hash := schema_unmarshal_flags(u.opts)
		key := Schema_Plan_Key{tid = tid, flags = flags, hooks_hash = hooks_hash}
		if cached, hit := schema_unmarshal_get(u.opts.cache, key); hit {
			u.last_plan = cached
			u.last_plan_tid = tid
			u.last_plan_ok = true
			return cached, true
		}
	}
	if u.plans == nil { u.plans = make(map[typeid]Unmarshal_Field_Plan, 8, u.alloc) }
	if existing, found := u.plans[tid]; found {
		u.last_plan = existing
		u.last_plan_tid = tid
		u.last_plan_ok = true
		return existing, true
	}
	plan, ok = unmarshal_plan_build(u, tid)
	if !ok {
		return {}, false
	}
	if u.opts.cache != nil {
		flags, hooks_hash := schema_unmarshal_flags(u.opts)
		schema_unmarshal_put(u.opts.cache, Schema_Plan_Key{tid = tid, flags = flags, hooks_hash = hooks_hash}, plan)
	}
	u.plans[tid] = plan
	u.last_plan = plan
	u.last_plan_tid = tid
	u.last_plan_ok = true
	return plan, true
}
// Bounds: pos>=0 and klen<=len(src)-pos; 16-byte loads need pos+16<=len(src); fallback loop stays in [pos,pos+klen). Alignment: unaligned u64le loads. Lifetime: src and e.quoted are immutable for the call.
@(private, require_results) match_quoted_colon :: #force_inline proc(src: []u8, pos: int, e: ^Unmarshal_Field_Plan_Entry) -> bool #no_bounds_check {
	klen := e.key_len
	n := len(src)
	if pos < 0 || klen > n - pos { return false }
	if klen <= 16 && pos + 16 <= n {
		base := uintptr(raw_data(src)) + uintptr(pos)
		lo := u64(intrinsics.unaligned_load((^u64le)(base)))
		if (lo & e.m0) != e.q0 { return false }
		hi := u64(intrinsics.unaligned_load((^u64le)(base + 8)))
		return (hi & e.m1) == e.q1
	}
	for i in 0 ..< klen {
		if src[pos + i] != e.quoted[i] { return false }
	}
	return true
}
// Bounds: pos>=0 and pos+16<=len(src) before 16-byte loads; comma/byte fallback delegates to match_quoted_colon bounds. Alignment: unaligned u64le loads. Lifetime: src and entry are immutable for the call.
@(private, require_results) match_comma_colon :: #force_inline proc(src: []u8, pos: int, e: ^Unmarshal_Field_Plan_Entry) -> bool #no_bounds_check {
	n := len(src)
	if pos + 16 <= n {
		base := uintptr(raw_data(src)) + uintptr(pos)
		lo := u64(intrinsics.unaligned_load((^u64le)(base)))
		if (lo & e.cm0) != e.cq0 { return false }
		hi := u64(intrinsics.unaligned_load((^u64le)(base + 8)))
		if (hi & e.cm1) != e.cq1 { return false }
		if e.key_len <= 15 { return true }
	}
	if pos >= n || src[pos] != ',' { return false }
	return match_quoted_colon(src, pos + 1, e)
}
@(private, require_results) unmarshal_amend_scalar_error :: #force_inline proc(u: ^Unmarshal_Ctx, name: string, err: Unmarshal_Error) -> Unmarshal_Error {
	e := err
	if e.kind == .None { return e }
	codec.path_push_key(&u.path, name)
	codec.format_error_path(&u.path, &e)
	codec.path_pop(&u.path)
	return e
}
@(private, require_results) fail_at :: proc(
	u: ^Unmarshal_Ctx,
	pos: int,
	kind: Unmarshal_Error_Kind,
	msg: string,
	extra_key := "",
) -> Unmarshal_Error {
	line, col := compute_line_col(u.c.src, pos)
	err := Unmarshal_Error{kind = kind, line = int(line), column = int(col), message = msg}
	codec.format_error_path(&u.path, &err, extra_key)
	return err
}
@(private, require_results) fail :: proc(u: ^Unmarshal_Ctx, kind: Unmarshal_Error_Kind, msg: string, extra_key := "") -> Unmarshal_Error {
	return fail_at(u, u.c.pos, kind, msg, extra_key)
}
@(private, require_results) cursor_fail :: proc(u: ^Unmarshal_Ctx, e: Error) -> Unmarshal_Error {
	msg := e.msg if len(e.msg) > 0 else "JSON parse error"
	err := Unmarshal_Error{kind = .Parse_Error, line = int(e.line), column = int(e.col), message = msg}
	if err.line == 0 && err.column == 0 {
		line, col := compute_line_col(u.c.src, int(e.offset))
		err.line = int(line)
		err.column = int(col)
	}
	codec.format_error_path(&u.path, &err)
	return err
}
@(private, require_results) find_unmarshal_hook :: proc(u: ^Unmarshal_Ctx, id: typeid) -> (Custom_Unmarshaler, bool) {
	if len(u.opts.custom_unmarshalers) == 0 { return nil, false }
	idx, ok := codec.find_hook_index(u.opts.custom_unmarshalers, id)
	if !ok { return nil, false }
	return u.opts.custom_unmarshalers[idx].fn, true
}
@(private, require_results) run_custom_hook :: proc(u: ^Unmarshal_Ctx, fn: Custom_Unmarshaler, dst: any) -> Unmarshal_Error {
	start := u.c.pos
	err := fn(&u.c, dst, u.alloc)
	if err.kind != .None {
		if err.line == 0 && err.column == 0 {
			line, col := compute_line_col(u.c.src, start)
			err.line = int(line)
			err.column = int(col)
		}
		if err.path_len == 0 { codec.format_error_path(&u.path, &err) }
	}
	return err
}
// handle_null clears nullable pointers, containers, and unions while leaving
// primitive, struct, enum, and array targets unchanged (Go encoding/json convention).
@(private, require_results) handle_null :: proc(u: ^Unmarshal_Ctx, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	nerr := cursor_read_null(&u.c)
	if nerr.code != .None { return cursor_fail(u, nerr) }
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Pointer:
		(^rawptr)(dst.data)^ = nil
		return {}
	case ^runtime.Type_Info_Slice:
		(^mem.Raw_Slice)(dst.data)^ = {}
		return {}
	case ^runtime.Type_Info_Dynamic_Array:
		(^mem.Raw_Dynamic_Array)(dst.data)^ = {}
		return {}
	case ^runtime.Type_Info_Map:
		(^mem.Raw_Map)(dst.data)^ = {}
		return {}
	case ^runtime.Type_Info_Union:
		if v.no_nil { return fail(u, .Type_Mismatch, "null cannot unmarshal into non-nullable union") }
		mem.zero(dst.data, v.size)
		return {}
	}
	return {}
}
@(private, require_results) unmarshal_pointer :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	v: ^runtime.Type_Info_Pointer,
) -> Unmarshal_Error {
	if v.elem == nil { return fail(u, .Unsupported_Type, "raw pointers are not supported") }
	buf, aerr := mem.alloc_bytes(max(v.elem.size, 1), max(v.elem.align, 1), u.alloc)
	if aerr != nil { return fail(u, .Out_Of_Memory, "out of memory allocating pointer") }
	p := raw_data(buf)
	if v.elem.size > 0 { mem.zero(p, v.elem.size) }
	(^rawptr)(dst.data)^ = p
	return unmarshal_value(u, any{p, v.elem.id})
}
@(private, require_results) fast_check_kind :: proc(u: ^Unmarshal_Ctx, want: Kind) -> (is_null: bool, err: Unmarshal_Error) {
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None { return false, cursor_fail(u, kerr) }
	if kind == .Null {
		if nerr := cursor_read_null(&u.c); nerr.code != .None { return false, cursor_fail(u, nerr) }
		return true, {}
	}
	if kind != want { return false, fail(u, .Type_Mismatch, "unexpected JSON value type") }
	return false, {}
}
@(private, require_results) unmarshal_struct_field :: proc(
	u: ^Unmarshal_Ctx,
	fp: rawptr,
	f: ^codec.Struct_Field_Meta,
) -> Unmarshal_Error {
	if len(u.opts.custom_unmarshalers) == 0 {
		switch f.ti.id {
		case typeid_of(string):
			if unmarshal_fast_string(u, fp) { return {} }
			return unmarshal_fast_string_slow(u, fp)
		case typeid_of(i64):
			if unmarshal_fast_i64(u, fp) { return {} }
			return unmarshal_fast_i64_slow(u, fp)
		case typeid_of(int):
			if unmarshal_fast_int(u, fp) { return {} }
			return unmarshal_fast_int_slow(u, fp)
		case typeid_of(u16):
			if unmarshal_fast_u16(u, fp) { return {} }
			return unmarshal_fast_u16_slow(u, fp)
		case typeid_of(f64):
			if unmarshal_fast_f64(u, fp) { return {} }
			return unmarshal_fast_f64_slow(u, fp)
		case typeid_of(bool):
			if unmarshal_fast_bool(u, fp) { return {} }
			return unmarshal_fast_bool_slow(u, fp)
		}
	}
	return unmarshal_value(u, any{fp, f.ti.id})
}
@(private, require_results) unmarshal_plan_scalar_slow :: #force_no_inline proc(
	u: ^Unmarshal_Ctx,
	fp: rawptr,
	e: ^Unmarshal_Field_Plan_Entry,
	out: ^Unmarshal_Error,
) -> bool {
	err: Unmarshal_Error
	switch e.kind {
	case .String: err = unmarshal_fast_string_slow(u, fp)
	case .I64: err = unmarshal_fast_i64_slow(u, fp)
	case .Int: err = unmarshal_fast_int_slow(u, fp)
	case .U16: err = unmarshal_fast_u16_slow(u, fp)
	case .U32: err = unmarshal_fast_u32_slow(u, fp)
	case .U64: err = unmarshal_fast_u64_slow(u, fp)
	case .F64: err = unmarshal_fast_f64_slow(u, fp)
	case .Bool: err = unmarshal_fast_bool_slow(u, fp)
	case .Generic, .Struct, .Slice: return false
	}
	err = unmarshal_amend_scalar_error(u, e.meta.name, err)
	if err.kind == .None { return true }
	out^ = err
	return false
}
@(private, require_results) unmarshal_plan_scalar :: #force_inline proc(
	u: ^Unmarshal_Ctx,
	fp: rawptr,
	e: ^Unmarshal_Field_Plan_Entry,
	out: ^Unmarshal_Error,
) -> bool {
	switch e.kind {
	case .String:
		if unmarshal_fast_string(u, fp) { return true }
	case .I64:
		if unmarshal_fast_i64(u, fp) { return true }
	case .Int:
		if unmarshal_fast_int(u, fp) { return true }
	case .U16:
		if unmarshal_fast_u16(u, fp) { return true }
	case .U32:
		if unmarshal_fast_u32(u, fp) { return true }
	case .U64:
		if unmarshal_fast_u64(u, fp) { return true }
	case .F64:
		if unmarshal_fast_f64(u, fp) { return true }
	case .Bool:
		if unmarshal_fast_bool(u, fp) { return true }
	case .Generic, .Struct, .Slice: return false
	}
	return unmarshal_plan_scalar_slow(u, fp, e, out)
}
@(private, require_results) unmarshal_plan_composite :: #force_no_inline proc(
	u: ^Unmarshal_Ctx,
	fp: rawptr,
	e: ^Unmarshal_Field_Plan_Entry,
	out: ^Unmarshal_Error,
) -> bool {
	switch e.kind {
	case .Struct:
		codec.path_push_key(&u.path, e.meta.name)
		ok: bool
		pos := u.c.pos
		if pos < len(u.c.src) && u.c.src[pos] == '{' {
			ok = unmarshal_struct_out(u, any{fp, e.meta.ti.id}, out)
		} else {
			err := unmarshal_value(u, any{fp, e.meta.ti.id})
			if err.kind != .None {
				out^ = err
			} else { ok = true }
		}
		codec.path_pop(&u.path)
		return ok
	case .Slice:
		codec.path_push_key(&u.path, e.meta.name)
		ok: bool
		pos := u.c.pos
		if pos < len(u.c.src) && u.c.src[pos] == '[' {
			ti := runtime.type_info_base(type_info_of(e.meta.ti.id))
			err := unmarshal_sequence(u, any{fp, e.meta.ti.id}, ti)
			if err.kind != .None {
				out^ = err
			} else { ok = true }
		} else {
			err := unmarshal_value(u, any{fp, e.meta.ti.id})
			if err.kind != .None {
				out^ = err
			} else { ok = true }
		}
		codec.path_pop(&u.path)
		return ok
	case .Generic:
		codec.path_push_key(&u.path, e.meta.name)
		err := unmarshal_value(u, any{fp, e.meta.ti.id})
		codec.path_pop(&u.path)
		if err.kind != .None {
			out^ = err
			return false
		}
		return true
	case .String, .I64, .Int, .U16, .U32, .U64, .F64, .Bool: return false
	}
	return false
}
@(private, require_results) unmarshal_fast_scalar_try :: #force_inline proc(u: ^Unmarshal_Ctx, fp: rawptr, kind: Unmarshal_Field_Kind) -> bool {
	switch kind {
	case .String: return unmarshal_fast_string(u, fp)
	case .I64: return unmarshal_fast_i64(u, fp)
	case .Int: return unmarshal_fast_int(u, fp)
	case .U16: return unmarshal_fast_u16(u, fp)
	case .U32: return unmarshal_fast_u32(u, fp)
	case .U64: return unmarshal_fast_u64(u, fp)
	case .F64: return unmarshal_fast_f64(u, fp)
	case .Bool: return unmarshal_fast_bool(u, fp)
	case .Generic, .Struct, .Slice: return false
	}
	return false
}
@(private, require_results) unmarshal_plan_field :: #force_inline proc(
	u: ^Unmarshal_Ctx,
	fp: rawptr,
	e: ^Unmarshal_Field_Plan_Entry,
	out: ^Unmarshal_Error,
) -> bool {
	switch e.kind {
	case .Struct, .Slice, .Generic: return unmarshal_plan_composite(u, fp, e, out)
	case .String, .I64, .Int, .U16, .U32, .U64, .F64, .Bool: return unmarshal_plan_scalar(u, fp, e, out)
	}
	return false
}
@(private, require_results) unmarshal_struct :: proc(u: ^Unmarshal_Ctx, dst: any) -> Unmarshal_Error {
	err: Unmarshal_Error
	if !unmarshal_struct_out(u, dst, &err) { return err }
	return {}
}
@(private, require_results) unmarshal_struct_fallback :: #force_no_inline proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	hint: ^int,
	first: ^bool,
	seen: ^Field_Seen,
	out: ^Unmarshal_Error,
) -> (status: enum { Continue, Done, Failed }) {
	field_start := u.c.pos
	key, has_more, ferr := cursor_next_field(&u.c, first, &u.key_scratch)
	if ferr.code != .None {
		out^ = cursor_fail(u, ferr)
		return .Failed
	}
	if !has_more { return .Done }
	fields := cached_unmarshal_fields(u, dst.id)
	found: ^codec.Struct_Field_Meta = nil
	found_idx := -1
	if hint^ < len(fields) && fields[hint^].name == key {
		found = &fields[hint^]
		found_idx = hint^
	} else if hint^ >= len(fields) {
		last := int(u.last_idx)
		if last > 0 && last - 1 < len(fields) && fields[last - 1].name == key {
			found = &fields[last - 1]
			found_idx = last - 1
		}
	}
	if found == nil {
		h := json_key_hash(key)
		for &f, i in fields {
			if f.hash == h && f.name == key {
				found = &f
				found_idx = i
				break
			}
		}
	}
	if found == nil {
		if u.opts.disallow_unknown_fields {
			out^ = fail(u, .Unknown_Field, "unknown JSON field", key)
			return .Failed
		}
		serr := cursor_skip(&u.c)
		if serr.code != .None {
			out^ = cursor_fail(u, serr)
			return .Failed
		}
		return .Continue
	}
	u.last_idx = i32(found_idx)
	if found_idx < hint^ {
		if !struct_gap_has(seen, found_idx) {
			key_pos := field_key_pos(u.c.src, field_start)
			out^ = fail_at(u, key_pos, .Duplicate_Key, "duplicate JSON field", key)
			return .Failed
		}
		bit := u64(1) << uint(found_idx & 63)
		if found_idx < 64 {
			seen.gaps &~= bit
		} else {
			seen.extra[(found_idx >> 6) - 1] &~= bit
		}
	} else {
		if found_idx > hint^ {
			if found_idx < 64 {
				lo := (u64(1) << uint(found_idx)) - 1
				hi := (u64(1) << uint(hint^)) - 1
				seen.gaps |= lo & ~hi
			} else {
				if found_idx > 64 && !struct_gap_ensure_extra(u, seen, fields) {
					out^ = fail(u, .Out_Of_Memory, "out of memory tracking struct fields")
					return .Failed
				}
				for i in hint^ ..< found_idx {
					struct_gap_add(seen, i)
				}
			}
		}
		hint^ = found_idx + 1
	}
	fp := rawptr(uintptr(dst.data) + found.offset)
	codec.path_push_key(&u.path, found.name)
	err := unmarshal_struct_field(u, fp, found)
	codec.path_pop(&u.path)
	if err.kind != .None {
		out^ = err
		return .Failed
	}
	return .Continue
}
// Bounds: Cursor.pos is non-negative and every src index is guarded by < len(src); entries[hint] needs hint<len(entries) with hint starting at 0; field offsets come from reflected metadata. Alignment: unaligned match_* helpers. Lifetime: u, dst and source stay live for the call.
@(private, require_results) unmarshal_struct_out :: proc(u: ^Unmarshal_Ctx, dst: any, out: ^Unmarshal_Error) -> bool #no_bounds_check {
	entries: []Unmarshal_Field_Plan_Entry
	if u.last_plan_ok && u.last_plan_tid == dst.id {
		entries = u.last_plan.entries
	} else {
		ok: bool
		plan: Unmarshal_Field_Plan
		plan, ok = unmarshal_plan_get(u, dst.id)
		if !ok {
			out^ = fail(u, .Out_Of_Memory, "out of memory building field plan")
			return false
		}
		entries = plan.entries
	}
	if !(u.c.pos < len(u.c.src) && u.c.src[u.c.pos] == '{' && u.c.depth < cursor_max_depth(&u.c)) {
		enter_err := cursor_enter_object(&u.c)
		if enter_err.code != .None {
			out^ = cursor_fail(u, enter_err)
			return false
		}
	} else {
		u.c.depth += 1
		u.c.pos += 1
	}
	seen := Field_Seen{}
	hint := 0
	src0 := u.c.src
	n0 := len(src0)
	p0 := u.c.pos
	if p0 < n0 && src0[p0] == '}' {
		u.c.pos = p0 + 1
		if u.c.depth > 0 { u.c.depth -= 1 }
		return true
	}
	first_matched := false
	if len(entries) > 0 {
		p := p0
		if p < n0 && src0[p] <= ' ' { p = skip_ws_rare(src0, p) }
		e := &entries[0]
		if match_quoted_colon(src0, p, e) {
			u.c.pos = p + e.key_len
			hint = 1
			fp := rawptr(uintptr(dst.data) + uintptr(e.meta.offset))
			if !unmarshal_plan_field(u, fp, e, out) { return false }
			first_matched = true
		}
	}
	if !first_matched {
		first := true
		cold_hint := 0
		for {
			switch unmarshal_struct_fallback(u, dst, &cold_hint, &first, &seen, out) {
			case .Continue: continue
			case .Done: return true
			case .Failed: return false
			}
		}
	}
	for {
		src := u.c.src
		n := len(src)
		p := u.c.pos
		if p < n && src[p] == '}' {
			u.c.pos = p + 1
			if u.c.depth > 0 { u.c.depth -= 1 }
			return true
		}
		if hint < len(entries) {
			e := &entries[hint]
			if match_comma_colon(src, p, e) {
				u.c.pos = p + e.key_len + 1
				fp := rawptr(uintptr(dst.data) + uintptr(e.meta.offset))
				hint += 1
				if !unmarshal_plan_field(u, fp, e, out) { return false }
				continue
			}
		}
		first_cold := false
		switch unmarshal_struct_fallback(u, dst, &hint, &first_cold, &seen, out) {
		case .Continue: continue
		case .Done: return true
		case .Failed: return false
		}
	}
}
@(private, require_results) unmarshal_value :: proc(u: ^Unmarshal_Ctx, dst: any) -> Unmarshal_Error {
	if dst.data == nil || dst.id == nil { return fail(u, .Invalid_Target, "nil destination pointer") }
	if custom_fn, ok := find_unmarshal_hook(u, dst.id); ok { return run_custom_hook(u, custom_fn, dst) }
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None { return cursor_fail(u, kerr) }
	ti := runtime.type_info_base(type_info_of(dst.id))
	if kind == .Null { return handle_null(u, dst, ti) }
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Pointer: return unmarshal_pointer(u, dst, v)
	case ^runtime.Type_Info_Union: return unmarshal_union(u, dst, v)
	case ^runtime.Type_Info_Struct:
		if .raw_union in v.flags { return fail(u, .Unsupported_Type, "raw_union structs are not supported") }
		return unmarshal_struct(u, dst)
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array: return unmarshal_sequence(u, dst, ti)
	case ^runtime.Type_Info_Map: return unmarshal_map(u, dst, v)
	case ^runtime.Type_Info_Bit_Set: return unmarshal_bit_set(u, dst, v, ti.size)
	}
	return unmarshal_scalar(u, dst, ti, kind)
}
// unmarshal_any decodes JSON bytes directly into dst using allocator.
@(require_results) unmarshal_any :: proc(
	data: []u8,
	dst: any,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	if dst.data == nil || dst.id == nil {
		return Unmarshal_Error{kind = .Invalid_Target, message = "nil destination pointer"}
	}
	max_depth: u32 = DEFAULT_MAX_DEPTH
	if opts.max_depth > 0 { max_depth = opts.max_depth }
	ctx := Unmarshal_Ctx{
		opts  = opts,
		alloc = allocator,
		c     = cursor_init(data, max_depth),
	}
	ctx.key_scratch.allocator = allocator
	ctx.value_scratch.allocator = allocator
	codec.field_cache_init(&ctx.cache, allocator)
	defer codec.field_cache_destroy(&ctx.cache)
	defer if ctx.plans != nil {
		for _, plan in ctx.plans {
			if plan.entries != nil { delete(plan.entries, allocator) }
			if plan.key_buf != nil { delete(plan.key_buf, allocator) }
		}
		delete(ctx.plans)
	}
	defer if len(ctx.wide_seen) > 0 {
		for heap in ctx.wide_seen { delete(heap, allocator) }
		delete(ctx.wide_seen)
	}
	defer delete(ctx.key_scratch)
	defer delete(ctx.value_scratch)
	err := unmarshal_value(&ctx, dst)
	if err.kind != .None { return err }
	terr := cursor_finish_trailing(&ctx.c)
	if terr.code != .None { return cursor_fail(&ctx, terr) }
	return {}
}
// unmarshal decodes UTF-8 JSON bytes directly into ptr using allocator.
@(require_results) unmarshal :: proc(
	data: []u8,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(data, any{ptr, typeid_of(T)}, opts, allocator)
}
// unmarshal_string decodes a UTF-8 JSON string directly into ptr using allocator.
@(require_results) unmarshal_string :: proc(
	src: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(transmute([]u8)src, any{ptr, typeid_of(T)}, opts, allocator)
}
