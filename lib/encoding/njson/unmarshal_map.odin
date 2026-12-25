// Cursor-driven sequence and map unmarshaling for JSON without DOM nodes.
package njson
import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:strings"
import "onaz:encoding/codec"
@(private, require_results) seq_byte_count :: proc(count, stride: int) -> (total: int, ok: bool) {
	if count < 0 || stride <= 0 { return 0, false }
	if count == 0 { return 0, true }
	if count > max(int) / stride { return 0, false }
	return count * stride, true
}
@(private) attach_temp_sequence :: proc(
	dst: any,
	ti: ^runtime.Type_Info,
	temp: []u8,
	count, capacity: int,
	alloc: runtime.Allocator,
) {
	if len(temp) == 0 { return }
	if count <= 0 {
		delete(temp, alloc)
		return
	}
	#partial switch _ in ti.variant {
	case ^runtime.Type_Info_Slice:
		(^mem.Raw_Slice)(dst.data)^ = {data = raw_data(temp), len = count}
	case ^runtime.Type_Info_Dynamic_Array:
		(^mem.Raw_Dynamic_Array)(dst.data)^ = {
			data      = raw_data(temp),
			len       = count,
			cap       = capacity,
			allocator = alloc,
		}
	}
}
@(private, require_results) push_sequence_slot :: proc(
	u: ^Unmarshal_Ctx,
	temp: ^[]u8,
	count: ^int,
	capacity: ^int,
	stride, align: int,
) -> (ptr: rawptr, err: Unmarshal_Error) {
	if count^ == capacity^ {
		new_cap := 8 if capacity^ == 0 else capacity^ * 2
		total, ok := seq_byte_count(new_cap, stride)
		if !ok { return nil, fail(u, .Out_Of_Memory, "JSON array is too large") }
		next_buf, aerr := mem.alloc_bytes_non_zeroed(total, align, u.alloc)
		if aerr != nil { return nil, fail(u, .Out_Of_Memory, "out of memory growing array buffer") }
		if count^ > 0 && len(temp^) > 0 {
			mem.copy(raw_data(next_buf), raw_data(temp^), count^ * stride)
			delete(temp^, u.alloc)
		}
		zero_start := count^ * stride
		if zero_start < total { mem.zero(rawptr(uintptr(raw_data(next_buf)) + uintptr(zero_start)), total - zero_start) }
		temp^ = next_buf
		capacity^ = new_cap
	}
	return rawptr(uintptr(raw_data(temp^)) + uintptr(count^ * stride)), {}
}
@(private, require_results) unmarshal_sequence_fixed :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	ti: ^runtime.Type_Info,
	arr: ^runtime.Type_Info_Array,
) -> Unmarshal_Error {
	enter_err := cursor_enter_array(&u.c)
	if enter_err.code != .None { return cursor_fail(u, enter_err) }
	first := true
	count := 0
	for {
		more, nerr := cursor_next_elem(&u.c, &first)
		if nerr.code != .None { return cursor_fail(u, nerr) }
		if !more {
			return {}
		}
		if count >= arr.count {
			codec.path_push_index(&u.path, count)
			err := fail(u, .Type_Mismatch, "JSON array exceeds fixed array capacity")
			codec.path_pop(&u.path)
			return err
		}
		codec.path_push_index(&u.path, count)
		ep := rawptr(uintptr(dst.data) + uintptr(count * arr.elem_size))
		if arr.elem_size > 0 { mem.zero(ep, arr.elem_size) }
		err := unmarshal_value(u, any{ep, arr.elem.id})
		codec.path_pop(&u.path)
		if err.kind != .None { return err }
		count += 1
	}
}
@(private, require_results) unmarshal_seq_elem_other :: #force_no_inline proc(
	u: ^Unmarshal_Ctx,
	slot: rawptr,
	elem: ^runtime.Type_Info,
	elem_kind: Unmarshal_Field_Kind,
	elem_ti: ^runtime.Type_Info,
	out: ^Unmarshal_Error,
) -> bool {
	if elem_kind == .Slice {
		pos := u.c.pos
		if pos < len(u.c.src) && u.c.src[pos] == '[' {
			err := unmarshal_sequence(u, any{slot, elem.id}, elem_ti)
			if err.kind != .None {
				out^ = err
				return false
			}
			return true
		}
	}
	if elem_kind != .Slice && elem_kind != .Generic && elem_kind != .Struct {
		if unmarshal_fast_scalar_try(u, slot, elem_kind) { return true }
	}
	err := unmarshal_value(u, any{slot, elem.id})
	if err.kind != .None {
		out^ = err
		return false
	}
	return true
}
Seq_Next :: enum u8 { Elem, End, Slow }
@(private, require_results) seq_next_delimiter :: #force_inline proc(u: ^Unmarshal_Ctx, first: bool) -> Seq_Next {
	p := u.c.pos
	src := u.c.src
	n := len(src)
	if p < n && src[p] <= ' ' { p = skip_ws_rare(src, p) }
	if p >= n { return .Slow }
	ch := src[p]
	if ch == ']' {
		u.c.pos = p + 1
		if u.c.depth > 0 { u.c.depth -= 1 }
		return .End
	}
	if first {
		if ch == ',' || ch == '}' || ch == ':' { return .Slow }
		u.c.pos = p
		return .Elem
	}
	if ch != ',' { return .Slow }
	p += 1
	if p < n && src[p] <= ' ' { p = skip_ws_rare(src, p) }
	if p >= n { return .Slow }
	nxt := src[p]
	if nxt == ']' || nxt == ',' || nxt == '}' || nxt == ':' { return .Slow }
	u.c.pos = p
	return .Elem
}
@(private, require_results) unmarshal_sequence_dynamic :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	ti: ^runtime.Type_Info,
	elem: ^runtime.Type_Info,
) -> Unmarshal_Error {
	enter_err := cursor_enter_array(&u.c)
	if enter_err.code != .None { return cursor_fail(u, enter_err) }
	stride := elem.size if elem.size > 0 else 1
	align := max(elem.align, 1)
	elem_kind := unmarshal_kind_for(elem, len(u.opts.custom_unmarshalers) > 0)
	elem_ti: ^runtime.Type_Info
	if elem_kind == .Slice { elem_ti = runtime.type_info_base(type_info_of(elem.id)) }
	temp: []u8
	capacity := 0
	count := 0
	first := true
	err: Unmarshal_Error
	for {
		st := seq_next_delimiter(u, first)
		if st == .End { break }
		if st == .Slow {
			more, nerr := cursor_next_elem(&u.c, &first)
			if nerr.code != .None {
				attach_temp_sequence(dst, ti, temp, count, capacity, u.alloc)
				return cursor_fail(u, nerr)
			}
			if !more { break }
		}
		first = false
		slot, serr := push_sequence_slot(u, &temp, &count, &capacity, stride, align)
		if serr.kind != .None {
			attach_temp_sequence(dst, ti, temp, count, capacity, u.alloc)
			return serr
		}
		codec.path_push_index(&u.path, count)
		ok := false
		if elem_kind == .Struct && u.c.pos < len(u.c.src) && u.c.src[u.c.pos] == '{' {
			ok = unmarshal_struct_out(u, any{slot, elem.id}, &err)
		} else { ok = unmarshal_seq_elem_other(u, slot, elem, elem_kind, elem_ti, &err) }
		codec.path_pop(&u.path)
		if !ok {
			attach_temp_sequence(dst, ti, temp, count + 1, capacity, u.alloc)
			return err
		}
		count += 1
	}
	if count == 0 {
		if len(temp) > 0 { delete(temp, u.alloc) }
		#partial switch _ in ti.variant {
		case ^runtime.Type_Info_Slice:
			(^mem.Raw_Slice)(dst.data)^ = {}
		case ^runtime.Type_Info_Dynamic_Array:
			(^mem.Raw_Dynamic_Array)(dst.data)^ = {}
		}
		return {}
	}
	total, ok := seq_byte_count(count, stride)
	if !ok {
		attach_temp_sequence(dst, ti, temp, count, capacity, u.alloc)
		return fail(u, .Out_Of_Memory, "JSON array is too large")
	}
	if total < len(temp) {
		resized, rerr := runtime.non_zero_mem_resize(raw_data(temp), len(temp), total, align, u.alloc)
		if rerr != nil {
			attach_temp_sequence(dst, ti, temp, count, capacity, u.alloc)
			return fail(u, .Out_Of_Memory, "out of memory resizing array")
		}
		temp = resized
	}
	#partial switch _ in ti.variant {
	case ^runtime.Type_Info_Slice:
		(^mem.Raw_Slice)(dst.data)^ = {data = raw_data(temp), len = count}
	case ^runtime.Type_Info_Dynamic_Array:
		(^mem.Raw_Dynamic_Array)(dst.data)^ = {
			data      = raw_data(temp),
			len       = count,
			cap       = count,
			allocator = u.alloc,
		}
	}
	return {}
}
@(private, require_results) unmarshal_sequence :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	ti: ^runtime.Type_Info,
) -> Unmarshal_Error {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Slice: return unmarshal_sequence_dynamic(u, dst, ti, v.elem)
	case ^runtime.Type_Info_Dynamic_Array: return unmarshal_sequence_dynamic(u, dst, ti, v.elem)
	case ^runtime.Type_Info_Array: return unmarshal_sequence_fixed(u, dst, ti, v)
	}
	return fail(u, .Unsupported_Type, "unsupported sequence type")
}
@(private, require_results) scan_int_decimal :: proc(s: string) -> bool {
	if len(s) == 0 { return false }
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) { return false }
	}
	if s[i] < '0' || s[i] > '9' { return false }
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		i += 1
	}
	return i == len(s)
}
@(private, require_results) parse_int_map_key :: proc(
	u: ^Unmarshal_Ctx,
	kstr: string,
	iti: ^runtime.Type_Info_Integer,
	size: int,
	dst_buf: rawptr,
) -> Unmarshal_Error {
	if iti.signed {
		iv, ok := strconv.parse_i64_of_base(kstr, 10)
		if !ok {
			if scan_int_decimal(kstr) { return fail(u, .Integer_Overflow, "signed integer map key out of range", kstr) }
			return fail(u, .Type_Mismatch, "invalid signed integer map key", kstr)
		}
		if ik := write_integer_checked(dst_buf, iti, size, iv, 0, false); ik != .None { return fail(u, ik, "integer map key out of range", kstr) }
		return {}
	}
	uv, ok := strconv.parse_u64_of_base(kstr, 10)
	if !ok {
		if scan_int_decimal(kstr) { return fail(u, .Integer_Overflow, "unsigned integer map key out of range", kstr) }
		return fail(u, .Type_Mismatch, "invalid unsigned integer map key", kstr)
	}
	if ik := write_integer_checked(dst_buf, iti, size, 0, uv, true); ik != .None { return fail(u, ik, "integer map key out of range", kstr) }
	return {}
}
@(private) free_cloned_key :: proc(key_clone: ^string, key_cstr: ^cstring, is_cstr: bool, alloc: runtime.Allocator) {
	if is_cstr {
		if key_cstr^ != nil {
			delete(key_cstr^, alloc)
			key_cstr^ = nil
		}
	} else if len(key_clone^) > 0 {
		delete(key_clone^, alloc)
		key_clone^ = ""
	}
}
@(private, require_results) path_key_from :: proc(buf: []u8, key: string) -> string {
	n := min(len(key), len(buf))
	copy(buf[:n], key[:n])
	return string(buf[:n])
}
@(private, require_results) mar_emit_map :: proc(m: ^Marshal_Ctx, v: any, tmi: ^runtime.Type_Info_Map, depth: int) -> Marshal_Error {
	raw := (^mem.Raw_Map)(v.data)
	w := &m.w
	if raw.len == 0 {
		if !mar_put_byte(w, '{') { return .Out_Of_Memory }
		if !mar_put_byte(w, '}') { return .Out_Of_Memory }
		return .None
	}
	entries := make([dynamic]codec.Map_KV, 0, raw.len, m.alloc)
	defer delete(entries)
	if codec.collect_map_entries(raw, tmi, m.opts.sort_maps_by_key, &entries) != .None { return .Invalid_Key }
	if !mar_put_byte(w, '{') { return .Out_Of_Memory }
	val_kind := mar_kind_for(tmi.value, len(m.opts.custom_marshalers) > 0)
	first := true
	child_depth := depth + 1
	for &e in entries {
		if !mar_item_sep(m, &first, child_depth) { return .Out_Of_Memory }
		if err := mar_emit_key_sep(m, codec.map_kv_key_str(&e)); err != .None { return err }
		if err := mar_emit_fast(m, e.val, val_kind, tmi.value.id, child_depth); err != .None { return err }
	}
	return mar_close_container(m, first, '}', depth)
}
@(private, require_results) unmarshal_map_entry :: proc(
	u: ^Unmarshal_Ctx,
	raw_map: ^mem.Raw_Map,
	tmi: ^runtime.Type_Info_Map,
	key_str: string,
	is_int_key, is_cstr: bool,
	var_int: ^runtime.Type_Info_Integer,
	ksize: int,
	zero_ptr: rawptr,
	map_was_empty: bool,
	field_start: int,
) -> Unmarshal_Error {
	key_storage: u128 = 0
	key_clone: string
	key_cstr: cstring
	kptr: rawptr
	cloned_key := false
	if is_int_key {
		if kerr := parse_int_map_key(u, key_str, var_int, ksize, &key_storage); kerr.kind != .None { return kerr }
		kptr = &key_storage
	} else if is_cstr {
		cs, cerr := strings.clone_to_cstring(key_str, u.alloc)
		if cerr != nil { return fail(u, .Out_Of_Memory, "out of memory cloning map key") }
		key_cstr = cs
		kptr = &key_cstr
		cloned_key = true
	} else {
		kc, cerr := strings.clone(key_str, u.alloc)
		if cerr != nil { return fail(u, .Out_Of_Memory, "out of memory cloning map key") }
		key_clone = kc
		kptr = &key_clone
		cloned_key = true
	}
	_, vptr, just_inserted, merr := runtime.__dynamic_map_entry(raw_map, tmi.map_info, kptr, zero_ptr)
	if merr != nil {
		if cloned_key { free_cloned_key(&key_clone, &key_cstr, is_cstr, u.alloc) }
		return fail(u, .Out_Of_Memory, "out of memory inserting map entry")
	}
	if !just_inserted {
		if cloned_key { free_cloned_key(&key_clone, &key_cstr, is_cstr, u.alloc) }
		if map_was_empty {
			key_pos := field_key_pos(u.c.src, field_start)
			return fail_at(u, key_pos, .Duplicate_Key, "duplicate JSON map key", key_str)
		}
	}
	path_buf: [128]u8
	path_key := path_key_from(path_buf[:], key_str)
	codec.path_push_key(&u.path, path_key)
	err := unmarshal_value(u, any{vptr, tmi.value.id})
	codec.path_pop(&u.path)
	return err
}

@(private, require_results) unmarshal_map :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	tmi: ^runtime.Type_Info_Map,
) -> Unmarshal_Error {
	enter_err := cursor_enter_object(&u.c)
	if enter_err.code != .None { return cursor_fail(u, enter_err) }
	kbase := runtime.type_info_base(tmi.key)
	is_int_key := false
	is_cstr := false
	var_int: ^runtime.Type_Info_Integer = nil
	#partial switch kv in kbase.variant {
	case ^runtime.Type_Info_String:
		if kv.encoding != .UTF_8 { return fail(u, .Unsupported_Type, "only UTF-8 string or integer map keys are supported") }
		is_cstr = kv.is_cstring
	case ^runtime.Type_Info_Integer:
		is_int_key = true
		var_int = kv
	case:
		return fail(u, .Unsupported_Type, "only UTF-8 string or integer map keys are supported")
	}
	raw_map := (^mem.Raw_Map)(dst.data)
	if raw_map.allocator.procedure == nil { raw_map.allocator = u.alloc }
	map_was_empty := raw_map.len == 0
	val_size := tmi.value.size
	val_align := max(tmi.value.align, 1)
	stack_zero: [64]u64 = {}
	heap_zero: []u8
	defer if len(heap_zero) > 0 {
		delete(heap_zero, u.alloc)
	}
	zero_ptr := rawptr(&stack_zero)
	if val_size > size_of(stack_zero) || val_align > align_of(u64) {
		zb, aerr := mem.alloc_bytes(max(val_size, 1), val_align, u.alloc)
		if aerr != nil { return fail(u, .Out_Of_Memory, "out of memory allocating map scratch") }
		heap_zero = zb
		zero_ptr = raw_data(heap_zero)
		if val_size > 0 { mem.zero(zero_ptr, val_size) }
	}
	first := true
	for {
		field_start := u.c.pos
		key, has_more, ferr := cursor_next_field(&u.c, &first, &u.key_scratch)
		if ferr.code != .None { return cursor_fail(u, ferr) }
		if !has_more {
			return {}
		}
		err := unmarshal_map_entry(
			u,
			raw_map,
			tmi,
			key,
			is_int_key,
			is_cstr,
			var_int,
			kbase.size,
			zero_ptr,
			map_was_empty,
			field_start,
		)
		if err.kind != .None { return err }
	}
}
