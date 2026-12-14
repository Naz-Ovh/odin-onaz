// High-speed Go-style TOML unmarshaling directly into typed Odin values with
// exact field-path error reporting, custom hooks, multi-variant unions, string
// and integer-keyed maps, and explicit caller-controlled allocator ownership.
package toml

import "base:runtime"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "onaz:encoding/codec"

// Custom_Unmarshaler decodes node into dst using alloc for any allocations.
Custom_Unmarshaler :: #type proc(node: ^Node, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error

// Custom_Unmarshal_Entry pairs a typeid with a custom TOML unmarshaler callback.
Custom_Unmarshal_Entry :: struct {
	id: typeid,
	fn: Custom_Unmarshaler,
}

// Unmarshal_Options configures TOML struct unmarshaling.
Unmarshal_Options :: struct {
	disallow_unknown_fields: bool,
	max_depth:               u32,
	custom_unmarshalers:     []Custom_Unmarshal_Entry,
}

UNMARSHAL_DEFAULT :: Unmarshal_Options{}

// Unmarshal_Error_Kind classifies unmarshaling failures.
Unmarshal_Error_Kind :: codec.Unmarshal_Error_Kind

// Unmarshal_Error describes a TOML unmarshaling failure with inline failing path.
Unmarshal_Error :: codec.Unmarshal_Error

// unmarshal_error_path returns the formatted field path (e.g. "mirrors[3].port").
@(require_results)
unmarshal_error_path :: proc(err: ^Unmarshal_Error) -> string {
	return codec.unmarshal_error_path(err)
}

@(private)
Unmarshal_Ctx :: struct {
	opts:    Unmarshal_Options,
	alloc:   runtime.Allocator,
	doc_src: string,
	cache:   codec.Field_Cache,
	path:    codec.Path_Stack,
}

@(private, require_results)
make_err :: proc(u: ^Unmarshal_Ctx, node: ^Node, kind: Unmarshal_Error_Kind, msg: string, extra_key := "") -> Unmarshal_Error {
	err := Unmarshal_Error{kind = kind, message = msg}
	if u != nil {
		if node != nil && len(u.doc_src) > 0 {
			err.line, err.column = compute_line_col(u.doc_src, int(node.src_off))
		}
		codec.format_error_path(&u.path, &err, extra_key)
	}
	return err
}

@(private, require_results)
find_custom_unmarshaler :: proc(u: ^Unmarshal_Ctx, id: typeid) -> (Custom_Unmarshaler, bool) {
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
resolve_enum_node :: proc(node: ^Node, eti: ^runtime.Type_Info_Enum) -> (i64, Unmarshal_Error_Kind) {
	if node.kind == .String {
		for name, i in eti.names {
			if name == node.str {
				return i64(eti.values[i]), .None
			}
		}
		return 0, .Type_Mismatch
	}
	if node.kind == .Integer {
		return node.i, .None
	}
	return 0, .Type_Mismatch
}

@(private, require_results)
unmarshal_bit_set :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, bti: ^runtime.Type_Info_Bit_Set, size: int) -> Unmarshal_Error {
	if node.kind != .Array {
		return make_err(u, node, .Type_Mismatch, "expected TOML array for bit_set")
	}
	elem_ti := runtime.type_info_base(bti.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	bits := u128(0)
	for i in 0 ..< node.array_len {
		item := node.items[i]
		v: i64
		if is_enum {
			ev, ek := resolve_enum_node(item, eti)
			if ek != .None {
				codec.path_push_index(&u.path, i)
				defer codec.path_pop(&u.path)
				return make_err(u, item, ek, "invalid enum member in bit_set")
			}
			v = ev
		} else if item.kind == .Integer {
			v = item.i
		} else {
			codec.path_push_index(&u.path, i)
			defer codec.path_pop(&u.path)
			return make_err(u, item, .Type_Mismatch, "expected integer or enum string in bit_set")
		}
		if v < bti.lower || v > bti.upper {
			codec.path_push_index(&u.path, i)
			defer codec.path_pop(&u.path)
			return make_err(u, item, .Integer_Overflow, "bit_set element out of range")
		}
		bits |= u128(1) << u128(v - bti.lower)
	}
	switch size {
	case 0:
	case 1:
		(^u8)(dst.data)^ = u8(bits)
	case 2:
		(^u16)(dst.data)^ = u16(bits)
	case 4:
		(^u32)(dst.data)^ = u32(bits)
	case 8:
		(^u64)(dst.data)^ = u64(bits)
	case 16:
		(^u128)(dst.data)^ = bits
	case:
		return make_err(u, node, .Unsupported_Type, "unsupported bit_set backing size")
	}
	return {}
}

@(private, require_results)
find_unknown_table_key :: proc(node: ^Node, fields: []codec.Struct_Field_Meta) -> string {
	for i in 0 ..< node.table_len {
		k := node.entries[i].key
		known := false
		for f in fields {
			if f.name == k {
				known = true
				break
			}
		}
		if !known {
			return k
		}
	}
	return ""
}

@(private, require_results)
unmarshal_struct :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any) -> Unmarshal_Error {
	if node.kind != .Table {
		return make_err(u, node, .Type_Mismatch, "expected TOML table for struct")
	}
	fields := codec.field_cache_get(&u.cache, dst.id, "toml")
	matched := 0
	for f in fields {
		e, _ := dom_table_probe_slot(node, f.hash, f.name)
		if e == nil {
			continue
		}
		matched += 1
		codec.path_push_key(&u.path, f.name)
		ft_ptr := rawptr(uintptr(dst.data) + f.offset)
		err := unmarshal_node(u, e.value, any{ft_ptr, f.ti.id})
		codec.path_pop(&u.path)
		if err.kind != .None {
			return err
		}
	}
	if u.opts.disallow_unknown_fields && matched < node.table_len {
		uk := find_unknown_table_key(node, fields)
		un := table_get(node, uk)
		return make_err(u, un != nil ? un : node, .Unknown_Field, "unknown TOML table key", uk)
	}
	return {}
}

@(private, require_results)
unmarshal_sequence :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	if node.kind != .Array {
		return make_err(u, node, .Type_Mismatch, "expected TOML array")
	}
	elem: ^runtime.Type_Info
	base_ptr: rawptr
	count := node.array_len

	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Slice:
		elem = v.elem
		if count > 0 {
			buf, aerr := mem.alloc_bytes(count * elem.size, max(elem.align, 1), u.alloc)
			if aerr != nil {
				return make_err(u, node, .Out_Of_Memory, "out of memory allocating slice")
			}
			base_ptr = raw_data(buf)
		}
		raw := (^mem.Raw_Slice)(dst.data)
		raw.data = base_ptr
		raw.len = count
	case ^runtime.Type_Info_Dynamic_Array:
		elem = v.elem
		if count > 0 {
			buf, aerr := mem.alloc_bytes(count * elem.size, max(elem.align, 1), u.alloc)
			if aerr != nil {
				return make_err(u, node, .Out_Of_Memory, "out of memory allocating dynamic array")
			}
			base_ptr = raw_data(buf)
		}
		raw := (^mem.Raw_Dynamic_Array)(dst.data)
		raw.data = base_ptr
		raw.len = count
		raw.cap = count
		raw.allocator = u.alloc
	case ^runtime.Type_Info_Array:
		elem = v.elem
		if count > v.count {
			return make_err(u, node, .Type_Mismatch, "TOML array exceeds fixed array capacity")
		}
		base_ptr = dst.data
	case:
		return make_err(u, node, .Unsupported_Type, "unsupported sequence type")
	}

	for i in 0 ..< count {
		codec.path_push_index(&u.path, i)
		ep := rawptr(uintptr(base_ptr) + uintptr(i * elem.size))
		err := unmarshal_node(u, node.items[i], any{ep, elem.id})
		codec.path_pop(&u.path)
		if err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
parse_int_map_key :: proc(
	u: ^Unmarshal_Ctx,
	val_node: ^Node,
	kstr: string,
	iti: ^runtime.Type_Info_Integer,
	size: int,
	dst_buf: rawptr,
) -> Unmarshal_Error {
	if iti.signed {
		iv, ok := strconv.parse_i64_of_base(kstr, 10)
		if !ok {
			return make_err(u, val_node, .Type_Mismatch, "invalid signed integer map key", kstr)
		}
		if ik := codec.write_int_checked(dst_buf, iti, size, iv, 0, false); ik != .None {
			return make_err(u, val_node, ik, "integer map key out of range", kstr)
		}
		return {}
	}
	uv, ok := strconv.parse_u64_of_base(kstr, 10)
	if !ok {
		return make_err(u, val_node, .Type_Mismatch, "invalid unsigned integer map key", kstr)
	}
	if ik := codec.write_int_checked(dst_buf, iti, size, 0, uv, true); ik != .None {
		return make_err(u, val_node, ik, "unsigned integer map key out of range", kstr)
	}
	return {}
}

@(private, require_results)
unmarshal_map_entry :: proc(
	u: ^Unmarshal_Ctx,
	raw_map: ^mem.Raw_Map,
	tmi: ^runtime.Type_Info_Map,
	key_str: string,
	val_node: ^Node,
	is_int_key, is_cstr: bool,
	var_int: ^runtime.Type_Info_Integer,
	ksize: int,
	elem_ptr, zero_ptr: rawptr,
) -> Unmarshal_Error {
	key_storage: u128
	key_clone: string
	key_cstr: cstring
	kptr: rawptr
	if is_int_key {
		if kerr := parse_int_map_key(u, val_node, key_str, var_int, ksize, &key_storage); kerr.kind != .None {
			return kerr
		}
		kptr = &key_storage
	} else {
		kc, cerr := strings.clone(key_str, u.alloc)
		if cerr != nil {
			return make_err(u, val_node, .Out_Of_Memory, "out of memory cloning map key")
		}
		key_clone = kc
		kptr = &key_clone
		if is_cstr {
			key_cstr = cstring(raw_data(key_clone))
			kptr = &key_cstr
		}
	}

	mem.zero(elem_ptr, tmi.value.size)
	codec.path_push_key(&u.path, key_str)
	err := unmarshal_node(u, val_node, any{elem_ptr, tmi.value.id})
	codec.path_pop(&u.path)
	if err.kind != .None {
		if !is_int_key {
			delete(key_clone, u.alloc)
		}
		return err
	}

	_, vptr, _, merr := runtime.__dynamic_map_entry(raw_map, tmi.map_info, kptr, zero_ptr)
	if merr != nil {
		if !is_int_key {
			delete(key_clone, u.alloc)
		}
		return make_err(u, val_node, .Out_Of_Memory, "out of memory inserting map entry")
	}
	if tmi.value.size > 0 {
		mem.copy(vptr, elem_ptr, tmi.value.size)
	}
	return {}
}

@(private, require_results)
unmarshal_map :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, tmi: ^runtime.Type_Info_Map) -> Unmarshal_Error {
	if node.kind != .Table {
		return make_err(u, node, .Type_Mismatch, "expected TOML table for map")
	}
	kbase := runtime.type_info_base(tmi.key)
	is_int_key := false
	is_cstr := false
	var_int: ^runtime.Type_Info_Integer
	#partial switch kv in kbase.variant {
	case ^runtime.Type_Info_String:
		if kv.encoding != .UTF_8 {
			return make_err(u, node, .Unsupported_Type, "only UTF-8 string or integer map keys are supported")
		}
		is_cstr = kv.is_cstring
	case ^runtime.Type_Info_Integer:
		is_int_key = true
		var_int = kv
	case:
		return make_err(u, node, .Unsupported_Type, "only UTF-8 string or integer map keys are supported")
	}

	raw_map := (^mem.Raw_Map)(dst.data)
	if raw_map.allocator.procedure == nil {
		raw_map.allocator = u.alloc
	}
	if node.table_len == 0 {
		return {}
	}
	cap_need := uintptr((node.table_len * 100 + runtime.MAP_LOAD_FACTOR - 1) / runtime.MAP_LOAD_FACTOR)
	if rerr := runtime.map_reserve_dynamic(raw_map, tmi.map_info, cap_need); rerr != nil {
		return make_err(u, node, .Out_Of_Memory, "out of memory reserving map")
	}

	val_size := tmi.value.size
	val_align := max(tmi.value.align, 1)
	stack_elem, stack_zero: [64]u64
	heap_elem, heap_zero: []u8
	defer {
		if len(heap_elem) > 0 {
			delete(heap_elem, u.cache.alloc)
		}
		if len(heap_zero) > 0 {
			delete(heap_zero, u.cache.alloc)
		}
	}
	elem_ptr := rawptr(&stack_elem)
	zero_ptr := rawptr(&stack_zero)
	if val_size > size_of(stack_elem) || val_align > align_of(u64) {
		eb, aerr1 := mem.alloc_bytes(val_size, val_align, u.cache.alloc)
		zb, aerr2 := mem.alloc_bytes(val_size, val_align, u.cache.alloc)
		if aerr1 != nil || aerr2 != nil {
			delete(eb, u.cache.alloc)
			delete(zb, u.cache.alloc)
			return make_err(u, node, .Out_Of_Memory, "out of memory allocating map scratch")
		}
		heap_elem, heap_zero = eb, zb
		elem_ptr, zero_ptr = raw_data(heap_elem), raw_data(heap_zero)
	}

	for i in 0 ..< node.table_len {
		entry := node.entries[i]
		if err := unmarshal_map_entry(u, raw_map, tmi, entry.key, entry.value, is_int_key, is_cstr, var_int, kbase.size, elem_ptr, zero_ptr); err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
score_union_variant :: proc(u: ^Unmarshal_Ctx, node: ^Node, var_ti: ^runtime.Type_Info) -> int {
	base := runtime.type_info_base(var_ti)
	if var_ti.id == typeid_of(Datetime) || base.id == typeid_of(Datetime) {
		#partial switch node.kind {
		case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
			return 100
		}
		return -1
	}
	switch node.kind {
	case .Boolean:
		_, ok := base.variant.(^runtime.Type_Info_Boolean)
		return 100 if ok else -1
	case .Integer:
		if _, ok := base.variant.(^runtime.Type_Info_Integer); ok {
			return 100
		}
		if _, ok := base.variant.(^runtime.Type_Info_Enum); ok {
			return 90
		}
		if _, ok := base.variant.(^runtime.Type_Info_Float); ok {
			return 50
		}
		return -1
	case .Float:
		_, ok := base.variant.(^runtime.Type_Info_Float)
		return 100 if ok else -1
	case .String:
		if _, ok := base.variant.(^runtime.Type_Info_String); ok {
			return 100
		}
		if eti, ok := base.variant.(^runtime.Type_Info_Enum); ok {
			for name in eti.names {
				if name == node.str {
					return 95
				}
			}
		}
		return -1
	case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
		return -1
	case .Array:
		#partial switch _ in base.variant {
		case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array, ^runtime.Type_Info_Bit_Set:
			return 100
		}
		return -1
	case .Table:
		if _, ok := base.variant.(^runtime.Type_Info_Struct); ok {
			fields := codec.field_cache_get(&u.cache, var_ti.id, "toml")
			hits := 0
			for f in fields {
				if e, _ := dom_table_probe_slot(node, f.hash, f.name); e != nil {
					hits += 1
				}
			}
			return 100 + hits
		}
		if _, ok := base.variant.(^runtime.Type_Info_Map); ok {
			return 50
		}
		return -1
	}
	return -1
}

@(private, require_results)
unmarshal_union :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, uv: ^runtime.Type_Info_Union) -> Unmarshal_Error {
	if len(uv.variants) == 0 {
		return make_err(u, node, .Unsupported_Type, "empty union has no variants")
	}
	if len(uv.variants) == 1 && !uv.no_nil {
		inner := uv.variants[0]
		if err := unmarshal_node(u, node, any{dst.data, inner.id}); err.kind != .None {
			return err
		}
		reflect.set_union_variant_type_info(dst, inner)
		return {}
	}
	best_score := -1
	best_ti: ^runtime.Type_Info = nil
	for vti in uv.variants {
		sc := score_union_variant(u, node, vti)
		if sc > best_score {
			best_score = sc
			best_ti = vti
		}
	}
	if best_ti == nil {
		return make_err(u, node, .Type_Mismatch, "no matching union variant for TOML value")
	}
	if err := unmarshal_node(u, node, any{dst.data, best_ti.id}); err.kind != .None {
		return err
	}
	reflect.set_union_variant_type_info(dst, best_ti)
	return {}
}

@(private, require_results)
unmarshal_scalar :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_String:
		if node.kind != .String {
			return make_err(u, node, .Type_Mismatch, "expected TOML string")
		}
		if v.is_cstring {
			cs, cerr := strings.clone_to_cstring(node.str, u.alloc)
			if cerr != nil {
				return make_err(u, node, .Out_Of_Memory, "out of memory cloning cstring")
			}
			(^cstring)(dst.data)^ = cs
		} else {
			s, serr := strings.clone(node.str, u.alloc)
			if serr != nil {
				return make_err(u, node, .Out_Of_Memory, "out of memory cloning string")
			}
			(^string)(dst.data)^ = s
		}
		return {}
	case ^runtime.Type_Info_Boolean:
		if node.kind != .Boolean {
			return make_err(u, node, .Type_Mismatch, "expected TOML boolean")
		}
		(^bool)(dst.data)^ = node.b
		return {}
	case ^runtime.Type_Info_Integer:
		if node.kind != .Integer {
			return make_err(u, node, .Type_Mismatch, "expected TOML integer")
		}
		if ik := codec.write_int_checked(dst.data, v, ti.size, node.i, 0, false); ik != .None {
			return make_err(u, node, ik, "integer value out of target range")
		}
		return {}
	case ^runtime.Type_Info_Float:
		fv: f64
		if node.kind == .Float {
			fv = node.f
		} else if node.kind == .Integer {
			fv = f64(node.i)
		} else {
			return make_err(u, node, .Type_Mismatch, "expected TOML float")
		}
		switch ti.size {
		case 2:
			(^f16)(dst.data)^ = f16(fv)
		case 4:
			(^f32)(dst.data)^ = f32(fv)
		case 8:
			(^f64)(dst.data)^ = fv
		case:
			return make_err(u, node, .Unsupported_Type, "unsupported float size")
		}
		return {}
	case ^runtime.Type_Info_Enum:
		ev, ek := resolve_enum_node(node, v)
		if ek != .None {
			return make_err(u, node, ek, "invalid enum value")
		}
		bti := runtime.type_info_base(v.base)
		biti, bok := bti.variant.(^runtime.Type_Info_Integer)
		if !bok {
			return make_err(u, node, .Unsupported_Type, "unsupported enum backing type")
		}
		if ik := codec.write_int_checked(dst.data, biti, bti.size, ev, 0, false); ik != .None {
			return make_err(u, node, ik, "enum value out of range")
		}
		return {}
	}
	return make_err(u, node, .Unsupported_Type, "unsupported target type")
}

@(private, require_results)
unmarshal_node :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any) -> Unmarshal_Error {
	if node == nil || dst.data == nil {
		return make_err(u, node, .Invalid_Target, "nil target")
	}
	if custom_fn, ok := find_custom_unmarshaler(u, dst.id); ok {
		err := custom_fn(node, dst, u.alloc)
		if err.kind != .None {
			if err.line == 0 && len(u.doc_src) > 0 {
				err.line, err.column = compute_line_col(u.doc_src, int(node.src_off))
			}
			if err.path_len == 0 {
				codec.format_error_path(&u.path, &err)
			}
		}
		return err
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
	if dst.id == typeid_of(Datetime) || ti.id == typeid_of(Datetime) {
		#partial switch node.kind {
		case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
			(^Datetime)(dst.data)^ = node.dt
			return {}
		}
		return make_err(u, node, .Type_Mismatch, "expected TOML datetime")
	}
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Pointer:
		buf, aerr := mem.alloc_bytes(max(v.elem.size, 1), max(v.elem.align, 1), u.alloc)
		if aerr != nil {
			return make_err(u, node, .Out_Of_Memory, "out of memory allocating pointer")
		}
		p := raw_data(buf)
		(^rawptr)(dst.data)^ = p
		return unmarshal_node(u, node, any{p, v.elem.id})
	case ^runtime.Type_Info_Union:
		return unmarshal_union(u, node, dst, v)
	case ^runtime.Type_Info_Struct:
		return unmarshal_struct(u, node, dst)
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		return unmarshal_sequence(u, node, dst, ti)
	case ^runtime.Type_Info_Map:
		return unmarshal_map(u, node, dst, v)
	case ^runtime.Type_Info_Bit_Set:
		return unmarshal_bit_set(u, node, dst, v, ti.size)
	}
	return unmarshal_scalar(u, node, dst, ti)
}

@(private, require_results)
unmarshal_any :: proc(data: string, dst: any, opts := UNMARSHAL_DEFAULT, allocator := context.allocator) -> Unmarshal_Error {
	if dst.data == nil {
		return Unmarshal_Error{kind = .Invalid_Target, message = "nil destination pointer"}
	}
	doc, st := parse(data, Options{max_depth = opts.max_depth}, allocator)
	defer document_destroy(&doc)
	if st != .Ok {
		de := document_error(&doc)
		return Unmarshal_Error{kind = .Parse_Error, line = de.line, column = de.column, message = de.message}
	}
	root := document_root(&doc)
	if root == nil {
		return Unmarshal_Error{kind = .Parse_Error, message = "missing TOML document root"}
	}
	ctx := Unmarshal_Ctx{opts = opts, alloc = allocator, doc_src = doc.src}
	codec.field_cache_init(&ctx.cache, allocator)
	defer codec.field_cache_destroy(&ctx.cache)
	return unmarshal_node(&ctx, root, dst)
}

@(private, require_results)
unmarshal_file_any :: proc(path: string, dst: any, opts := UNMARSHAL_DEFAULT, allocator := context.allocator) -> Unmarshal_Error {
	raw, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return Unmarshal_Error{kind = .Io_Error, message = "failed to read TOML file"}
	}
	defer delete(raw, allocator)
	return unmarshal_any(string(raw), dst, opts, allocator)
}

// unmarshal decodes UTF-8 TOML bytes directly into ptr using allocator.
@(require_results)
unmarshal :: proc(
	data: []byte,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(string(data), any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_string decodes a UTF-8 TOML string directly into ptr using allocator.
@(require_results)
unmarshal_string :: proc(
	data: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(data, any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_file reads a TOML file at path and decodes it directly into ptr.
@(require_results)
unmarshal_file :: proc(
	path: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_file_any(path, any{ptr, typeid_of(T)}, opts, allocator)
}
