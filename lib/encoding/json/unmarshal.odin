// Direct-from-Cursor JSON struct unmarshaling with zero DOM allocation.
package onaz_json

import "base:runtime"
import "core:mem"
import "onaz:encoding/codec"

@(private)
Unmarshal_Ctx :: struct {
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
}

@(private, require_results)
cached_unmarshal_fields :: proc(u: ^Unmarshal_Ctx, tid: typeid) -> []codec.Struct_Field_Meta {
	if u.last_valid && u.last_tid == tid {
		return u.last_fields
	}
	fields := codec.field_cache_get(&u.cache, tid, "json")
	u.last_tid = tid
	u.last_fields = fields
	u.last_valid = true
	return fields
}

@(private, require_results)
json_key_hash :: proc(key: string) -> u64 {
	h := u64(1469598103934665603)
	for i in 0 ..< len(key) {
		h ~= u64(key[i])
		h *= 1099511628211
	}
	return h
}

@(private, require_results)
fail_at :: proc(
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

@(private, require_results)
fail :: proc(u: ^Unmarshal_Ctx, kind: Unmarshal_Error_Kind, msg: string, extra_key := "") -> Unmarshal_Error {
	return fail_at(u, u.c.pos, kind, msg, extra_key)
}

@(private, require_results)
cursor_fail :: proc(u: ^Unmarshal_Ctx, e: Error) -> Unmarshal_Error {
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

@(private, require_results)
find_unmarshal_hook :: proc(u: ^Unmarshal_Ctx, id: typeid) -> (Custom_Unmarshaler, bool) {
	if len(u.opts.custom_unmarshalers) == 0 {
		return nil, false
	}
	idx, ok := codec.find_hook_index(u.opts.custom_unmarshalers, id)
	if !ok {
		return nil, false
	}
	return u.opts.custom_unmarshalers[idx].fn, true
}

@(private, require_results)
run_custom_hook :: proc(u: ^Unmarshal_Ctx, fn: Custom_Unmarshaler, dst: any) -> Unmarshal_Error {
	start := u.c.pos
	err := fn(&u.c, dst, u.alloc)
	if err.kind != .None {
		if err.line == 0 && err.column == 0 {
			line, col := compute_line_col(u.c.src, start)
			err.line = int(line)
			err.column = int(col)
		}
		if err.path_len == 0 {
			codec.format_error_path(&u.path, &err)
		}
	}
	return err
}

// handle_null clears nullable pointers, containers, and unions while leaving
// primitive, struct, enum, and array targets unchanged (Go encoding/json convention).
@(private, require_results)
handle_null :: proc(u: ^Unmarshal_Ctx, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	nerr := cursor_read_null(&u.c)
	if nerr.code != .None {
		return cursor_fail(u, nerr)
	}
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
		if v.no_nil {
			return fail(u, .Type_Mismatch, "null cannot unmarshal into non-nullable union")
		}
		mem.zero(dst.data, v.size)
		return {}
	}
	return {}
}

@(private, require_results)
unmarshal_pointer :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	v: ^runtime.Type_Info_Pointer,
) -> Unmarshal_Error {
	if v.elem == nil {
		return fail(u, .Unsupported_Type, "raw pointers are not supported")
	}
	buf, aerr := mem.alloc_bytes(max(v.elem.size, 1), max(v.elem.align, 1), u.alloc)
	if aerr != nil {
		return fail(u, .Out_Of_Memory, "out of memory allocating pointer")
	}
	p := raw_data(buf)
	if v.elem.size > 0 {
		mem.zero(p, v.elem.size)
	}
	(^rawptr)(dst.data)^ = p
	return unmarshal_value(u, any{p, v.elem.id})
}

@(private, require_results)
fast_check_kind :: proc(u: ^Unmarshal_Ctx, want: Kind) -> (is_null: bool, err: Unmarshal_Error) {
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None {
		return false, cursor_fail(u, kerr)
	}
	if kind == .Null {
		if nerr := cursor_read_null(&u.c); nerr.code != .None {
			return false, cursor_fail(u, nerr)
		}
		return true, {}
	}
	if kind != want {
		return false, fail(u, .Type_Mismatch, "unexpected JSON value type")
	}
	return false, {}
}

@(private, require_results)
unmarshal_fast_string :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .String)
	if err.kind != .None || is_null {
		return err
	}
	return decode_string_token(u, dst, false)
}

@(private, require_results)
unmarshal_fast_bool :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Bool)
	if err.kind != .None || is_null {
		return err
	}
	b, berr := cursor_read_bool(&u.c)
	if berr.code != .None {
		return cursor_fail(u, berr)
	}
	(^bool)(dst)^ = b
	return {}
}

@(private, require_results)
unmarshal_fast_f64 :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null {
		return err
	}
	fv, ferr := cursor_read_f64(&u.c)
	if ferr.code != .None {
		return cursor_fail(u, ferr)
	}
	(^f64)(dst)^ = fv
	return {}
}

@(private, require_results)
unmarshal_fast_i64 :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null {
		return err
	}
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None {
		return rerr
	}
	if pn.kind == .Uint {
		return fail_at(u, start, .Integer_Overflow, "integer value out of signed target range")
	}
	(^i64)(dst)^ = pn.i_val
	return {}
}

@(private, require_results)
unmarshal_fast_int :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null {
		return err
	}
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None {
		return rerr
	}
	if pn.kind == .Uint {
		return fail_at(u, start, .Integer_Overflow, "integer value out of target range")
	}
	if pn.i_val < i64(min(int)) || pn.i_val > i64(max(int)) {
		return fail_at(u, start, .Integer_Overflow, "integer value out of target range")
	}
	(^int)(dst)^ = int(pn.i_val)
	return {}
}

@(private, require_results)
unmarshal_fast_u16 :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null {
		return err
	}
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None {
		return rerr
	}
	if pn.kind == .Uint {
		if pn.u_val > u64(max(u16)) {
			return fail_at(u, start, .Integer_Overflow, "integer value out of target range")
		}
		(^u16)(dst)^ = u16(pn.u_val)
		return {}
	}
	if pn.i_val < 0 || pn.i_val > i64(max(u16)) {
		return fail_at(u, start, .Integer_Overflow, "integer value out of target range")
	}
	(^u16)(dst)^ = u16(pn.i_val)
	return {}
}

@(private, require_results)
unmarshal_struct_field :: proc(
	u: ^Unmarshal_Ctx,
	fp: rawptr,
	f: ^codec.Struct_Field_Meta,
) -> Unmarshal_Error {
	if len(u.opts.custom_unmarshalers) == 0 {
		switch f.ti.id {
		case typeid_of(string):
			return unmarshal_fast_string(u, fp)
		case typeid_of(i64):
			return unmarshal_fast_i64(u, fp)
		case typeid_of(int):
			return unmarshal_fast_int(u, fp)
		case typeid_of(u16):
			return unmarshal_fast_u16(u, fp)
		case typeid_of(f64):
			return unmarshal_fast_f64(u, fp)
		case typeid_of(bool):
			return unmarshal_fast_bool(u, fp)
		}
	}
	return unmarshal_value(u, any{fp, f.ti.id})
}

@(private, require_results)
unmarshal_struct :: proc(u: ^Unmarshal_Ctx, dst: any) -> Unmarshal_Error {
	fields := cached_unmarshal_fields(u, dst.id)
	enter_err := cursor_enter_object(&u.c)
	if enter_err.code != .None {
		return cursor_fail(u, enter_err)
	}
	first := true
	hint := 0
	for {
		key, has_more, ferr := cursor_next_field(&u.c, &first, &u.key_scratch)
		if ferr.code != .None {
			return cursor_fail(u, ferr)
		}
		if !has_more {
			return {}
		}
		found: ^codec.Struct_Field_Meta = nil
		found_idx := -1
		if hint < len(fields) && fields[hint].name == key {
			found = &fields[hint]
			found_idx = hint
		} else {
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
				return fail(u, .Unknown_Field, "unknown JSON field", key)
			}
			serr := cursor_skip(&u.c)
			if serr.code != .None {
				return cursor_fail(u, serr)
			}
			continue
		}
		if found_idx >= hint {
			hint = found_idx + 1
		}
		codec.path_push_key(&u.path, found.name)
		fp := rawptr(uintptr(dst.data) + found.offset)
		err := unmarshal_struct_field(u, fp, found)
		codec.path_pop(&u.path)
		if err.kind != .None {
			return err
		}
	}
}

@(private, require_results)
unmarshal_value :: proc(u: ^Unmarshal_Ctx, dst: any) -> Unmarshal_Error {
	if dst.data == nil || dst.id == nil {
		return fail(u, .Invalid_Target, "nil destination pointer")
	}
	if custom_fn, ok := find_unmarshal_hook(u, dst.id); ok {
		return run_custom_hook(u, custom_fn, dst)
	}
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None {
		return cursor_fail(u, kerr)
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
	if kind == .Null {
		return handle_null(u, dst, ti)
	}
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Pointer:
		return unmarshal_pointer(u, dst, v)
	case ^runtime.Type_Info_Union:
		return unmarshal_union(u, dst, v)
	case ^runtime.Type_Info_Struct:
		if .raw_union in v.flags {
			return fail(u, .Unsupported_Type, "raw_union structs are not supported")
		}
		return unmarshal_struct(u, dst)
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		return unmarshal_sequence(u, dst, ti)
	case ^runtime.Type_Info_Map:
		return unmarshal_map(u, dst, v)
	case ^runtime.Type_Info_Bit_Set:
		return unmarshal_bit_set(u, dst, v, ti.size)
	}
	return unmarshal_scalar(u, dst, ti, kind)
}

// unmarshal_any decodes JSON bytes directly into dst using allocator.
@(require_results)
unmarshal_any :: proc(
	data: []u8,
	dst: any,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	if dst.data == nil || dst.id == nil {
		return Unmarshal_Error{kind = .Invalid_Target, message = "nil destination pointer"}
	}
	max_depth: u32 = DEFAULT_MAX_DEPTH
	if opts.max_depth > 0 {
		max_depth = opts.max_depth
	}
	ctx := Unmarshal_Ctx{
		opts  = opts,
		alloc = allocator,
		c     = cursor_init(data, max_depth),
	}
	ctx.key_scratch.allocator = allocator
	ctx.value_scratch.allocator = allocator
	codec.field_cache_init(&ctx.cache, allocator)
	defer codec.field_cache_destroy(&ctx.cache)
	defer delete(ctx.key_scratch)
	defer delete(ctx.value_scratch)
	err := unmarshal_value(&ctx, dst)
	if err.kind != .None {
		return err
	}
	terr := cursor_finish_trailing(&ctx.c)
	if terr.code != .None {
		return cursor_fail(&ctx, terr)
	}
	return {}
}

// unmarshal decodes UTF-8 JSON bytes directly into ptr using allocator.
@(require_results)
unmarshal :: proc(
	data: []u8,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(data, any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_string decodes a UTF-8 JSON string directly into ptr using allocator.
@(require_results)
unmarshal_string :: proc(
	src: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(transmute([]u8)src, any{ptr, typeid_of(T)}, opts, allocator)
}
