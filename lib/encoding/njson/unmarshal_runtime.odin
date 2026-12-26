// Runtime field, struct, and value decoding for JSON unmarshaling.
package njson
import "base:runtime"
import "core:mem"
import "onaz:encoding/codec"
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
