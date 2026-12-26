// Direct-from-Cursor JSON struct unmarshaling with zero DOM allocation.
package njson
import "base:intrinsics"
import "base:runtime"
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
