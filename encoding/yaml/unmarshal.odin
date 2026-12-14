// High-speed Go-style YAML 1.2 Core Schema unmarshaling directly into typed
// Odin values with exact field-path and line/col errors, custom hooks,
// multi-variant unions, string/integer maps, and automatic alias expansion.
package yaml

import "base:runtime"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"

@(private)
Unmarshal_Ctx :: struct {
	doc:   ^Document,
	opts:  Unmarshal_Options,
	alloc: runtime.Allocator,
	cache: Field_Cache,
	path:  Path_Stack,
}

@(private, require_results)
make_err :: proc(u: ^Unmarshal_Ctx, node: ^Node, kind: Unmarshal_Error_Kind, msg: string, extra_key := "") -> Unmarshal_Error {
	err := Unmarshal_Error{kind = kind, message = msg}
	if node != nil {
		err.line = int(node.span.start_line)
		err.column = int(node.span.start_col)
	}
	if u != nil {
		format_error_path(&u.path, &err, extra_key)
	}
	return err
}

@(private, require_results)
find_custom_unmarshaler :: proc(u: ^Unmarshal_Ctx, id: typeid) -> (Custom_Unmarshaler, bool) {
	for entry in u.opts.custom_unmarshalers {
		if entry.id == id && entry.fn != nil {
			return entry.fn, true
		}
	}
	return nil, false
}

@(private, require_results)
has_line_break :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == '\n' || s[i] == '\r' {
			return true
		}
	}
	return false
}

@(private, require_results)
read_scalar_view :: proc(doc: ^Document, n: ^Node, tmp_alloc: runtime.Allocator) -> (s: string, allocated, ok: bool) {
	if n == nil || n.kind != .Scalar {
		return "", false, false
	}
	raw := span_slice(doc, n.span)
	if n.style == .Plain && !has_line_break(raw) {
		return raw, false, true
	}
	dec, dok := scalar_string(doc, n, tmp_alloc)
	if !dok {
		return "", false, false
	}
	return dec, true, true
}

@(private, require_results)
node_is_yaml_null :: proc(doc: ^Document, node: ^Node) -> bool {
	if node == nil || node.kind == .None {
		return true
	}
	if node.tag.len > 0 {
		ct := resolve_tag(doc, node.tag)
		if ct != .None {
			return ct == .Null
		}
	}
	if node.kind == .Null {
		return true
	}
	if node.kind != .Scalar || node.style != .Plain {
		return false
	}
	if node.span.len == 0 {
		return .Explicit_Empty not_in node.scalar_flags
	}
	return is_core_null(span_slice(doc, node.span))
}

@(private, require_results)
resolve_enum_node :: proc(u: ^Unmarshal_Ctx, node: ^Node, eti: ^runtime.Type_Info_Enum) -> (i64, Unmarshal_Error_Kind) {
	if node.kind != .Scalar {
		return 0, .Type_Mismatch
	}
	s, salloc, sok := read_scalar_view(u.doc, node, u.cache.alloc)
	defer if salloc {
		delete(s, u.cache.alloc)
	}
	if !sok {
		return 0, .Type_Mismatch
	}
	for name, i in eti.names {
		if name == s {
			return i64(eti.values[i]), .None
		}
	}
	if iv, iok := as_int(u.doc, node); iok {
		return iv, .None
	}
	return 0, .Type_Mismatch
}

@(private, require_results)
unmarshal_bit_set :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, bti: ^runtime.Type_Info_Bit_Set, size: int) -> Unmarshal_Error {
	if node.kind != .Seq {
		return make_err(u, node, .Type_Mismatch, "expected YAML sequence for bit_set")
	}
	elem_ti := runtime.type_info_base(bti.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	bits := u128(0)
	for item, idx in node.seq {
		v: i64
		if is_enum {
			ev, ek := resolve_enum_node(u, item, eti)
			if ek != .None {
				path_push_index(&u.path, idx)
				defer path_pop(&u.path)
				return make_err(u, item, ek, "invalid enum member in bit_set")
			}
			v = ev
		} else if iv, iok := as_int(u.doc, item); iok {
			v = iv
		} else {
			path_push_index(&u.path, idx)
			defer path_pop(&u.path)
			return make_err(u, item, .Type_Mismatch, "expected integer or enum string in bit_set")
		}
		if v < bti.lower || v > bti.upper {
			path_push_index(&u.path, idx)
			defer path_pop(&u.path)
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
unmarshal_struct :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any) -> Unmarshal_Error {
	if node.kind != .Map {
		return make_err(u, node, .Type_Mismatch, "expected YAML mapping for struct")
	}
	fields := field_cache_get(&u.cache, dst.id, "yaml")
	for pair in node.map_pairs {
		kstr, kalloc, kok := read_scalar_view(u.doc, pair.key, u.cache.alloc)
		defer if kalloc {
			delete(kstr, u.cache.alloc)
		}
		if !kok {
			if u.opts.disallow_unknown_fields {
				return make_err(u, pair.key, .Unknown_Field, "non-scalar YAML mapping key")
			}
			continue
		}
		found: ^Struct_Field_Meta = nil
		for &f in fields {
			if f.name == kstr {
				found = &f
				break
			}
		}
		if found == nil {
			if u.opts.disallow_unknown_fields {
				return make_err(u, pair.key, .Unknown_Field, "unknown YAML mapping key", kstr)
			}
			continue
		}
		path_push_key(&u.path, found.name)
		fp := rawptr(uintptr(dst.data) + found.offset)
		err := unmarshal_node(u, pair.val, any{fp, found.ti.id})
		path_pop(&u.path)
		if err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
unmarshal_sequence :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	if node.kind != .Seq {
		return make_err(u, node, .Type_Mismatch, "expected YAML sequence")
	}
	count := len(node.seq)
	elem: ^runtime.Type_Info
	base_ptr: rawptr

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
			return make_err(u, node, .Type_Mismatch, "YAML sequence exceeds fixed array capacity")
		}
		base_ptr = dst.data
	case:
		return make_err(u, node, .Unsupported_Type, "unsupported sequence type")
	}

	for item, i in node.seq {
		path_push_index(&u.path, i)
		ep := rawptr(uintptr(base_ptr) + uintptr(i * elem.size))
		err := unmarshal_node(u, item, any{ep, elem.id})
		path_pop(&u.path)
		if err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
parse_int_map_key :: proc(
	u: ^Unmarshal_Ctx,
	key_node: ^Node,
	kstr: string,
	iti: ^runtime.Type_Info_Integer,
	size: int,
	dst_buf: rawptr,
) -> Unmarshal_Error {
	if iti.signed {
		iv, ok := strconv.parse_i64_of_base(kstr, 10)
		if !ok {
			if scan_int(kstr) {
				return make_err(u, key_node, .Integer_Overflow, "signed integer map key out of range", kstr)
			}
			return make_err(u, key_node, .Type_Mismatch, "invalid signed integer map key", kstr)
		}
		if ik := write_int_checked(dst_buf, iti, size, iv, 0, false); ik != .None {
			return make_err(u, key_node, ik, "integer map key out of range", kstr)
		}
		return {}
	}
	uv, ok := strconv.parse_u64_of_base(kstr, 10)
	if !ok {
		if scan_int(kstr) {
			return make_err(u, key_node, .Integer_Overflow, "unsigned integer map key out of range", kstr)
		}
		return make_err(u, key_node, .Type_Mismatch, "invalid unsigned integer map key", kstr)
	}
	if ik := write_int_checked(dst_buf, iti, size, 0, uv, true); ik != .None {
		return make_err(u, key_node, ik, "unsigned integer map key out of range", kstr)
	}
	return {}
}

@(private, require_results)
unmarshal_map_entry :: proc(
	u: ^Unmarshal_Ctx,
	raw_map: ^mem.Raw_Map,
	tmi: ^runtime.Type_Info_Map,
	pair: Pair,
	is_int_key, is_cstr: bool,
	var_int: ^runtime.Type_Info_Integer,
	ksize: int,
	elem_ptr, zero_ptr: rawptr,
) -> Unmarshal_Error {
	kview, kalloc, kok := read_scalar_view(u.doc, pair.key, u.cache.alloc)
	defer if kalloc {
		delete(kview, u.cache.alloc)
	}
	if !kok {
		return make_err(u, pair.key, .Type_Mismatch, "expected scalar map key")
	}
	key_storage: u128
	key_clone: string
	key_cstr: cstring
	kptr: rawptr
	if is_int_key {
		if kerr := parse_int_map_key(u, pair.key, kview, var_int, ksize, &key_storage); kerr.kind != .None {
			return kerr
		}
		kptr = &key_storage
	} else {
		kc, cerr := strings.clone(kview, u.alloc)
		if cerr != nil {
			return make_err(u, pair.key, .Out_Of_Memory, "out of memory cloning map key")
		}
		key_clone = kc
		kptr = &key_clone
		if is_cstr {
			key_cstr = cstring(raw_data(key_clone))
			kptr = &key_cstr
		}
	}

	mem.zero(elem_ptr, tmi.value.size)
	path_push_key(&u.path, kview)
	err := unmarshal_node(u, pair.val, any{elem_ptr, tmi.value.id})
	path_pop(&u.path)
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
		return make_err(u, pair.key, .Out_Of_Memory, "out of memory inserting map entry")
	}
	if tmi.value.size > 0 {
		mem.copy(vptr, elem_ptr, tmi.value.size)
	}
	return {}
}

@(private, require_results)
unmarshal_map :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, tmi: ^runtime.Type_Info_Map) -> Unmarshal_Error {
	if node.kind != .Map {
		return make_err(u, node, .Type_Mismatch, "expected YAML mapping for map")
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
	if len(node.map_pairs) == 0 {
		return {}
	}
	cap_need := uintptr((len(node.map_pairs) * 100 + runtime.MAP_LOAD_FACTOR - 1) / runtime.MAP_LOAD_FACTOR)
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

	for pair in node.map_pairs {
		if err := unmarshal_map_entry(u, raw_map, tmi, pair, is_int_key, is_cstr, var_int, kbase.size, elem_ptr, zero_ptr); err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
score_union_variant :: proc(u: ^Unmarshal_Ctx, node: ^Node, var_ti: ^runtime.Type_Info) -> int {
	base := runtime.type_info_base(var_ti)
	#partial switch node.kind {
	case .Scalar:
		sk := resolve_scalar_kind(u.doc, node)
		switch sk {
		case .Bool:
			_, ok := base.variant.(^runtime.Type_Info_Boolean)
			return 100 if ok else -1
		case .Int:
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
				s, salloc, sok := read_scalar_view(u.doc, node, u.cache.alloc)
				defer if salloc {
					delete(s, u.cache.alloc)
				}
				if sok {
					for name in eti.names {
						if name == s {
							return 95
						}
					}
				}
			}
			return -1
		case .Null:
			return -1
		}
	case .Seq:
		#partial switch _ in base.variant {
		case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array, ^runtime.Type_Info_Bit_Set:
			return 100
		}
		return -1
	case .Map:
		if _, ok := base.variant.(^runtime.Type_Info_Struct); ok {
			fields := field_cache_get(&u.cache, var_ti.id, "yaml")
			hits := 0
			for pair in node.map_pairs {
				kstr, kalloc, kok := read_scalar_view(u.doc, pair.key, u.cache.alloc)
				if kok {
					for f in fields {
						if f.name == kstr {
							hits += 1
							break
						}
					}
				}
				if kalloc {
					delete(kstr, u.cache.alloc)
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
		return make_err(u, node, .Type_Mismatch, "no matching union variant for YAML value")
	}
	if err := unmarshal_node(u, node, any{dst.data, best_ti.id}); err.kind != .None {
		return err
	}
	reflect.set_union_variant_type_info(dst, best_ti)
	return {}
}

@(private, require_results)
unmarshal_integer :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, v: ^runtime.Type_Info_Integer, size: int) -> Unmarshal_Error {
	if v.signed {
		iv, iok := as_int(u.doc, node)
		if !iok {
			if resolve_scalar_kind(u.doc, node) == .Int {
				return make_err(u, node, .Integer_Overflow, "integer value overflows signed target")
			}
			return make_err(u, node, .Type_Mismatch, "expected YAML integer")
		}
		if ik := write_int_checked(dst.data, v, size, iv, 0, false); ik != .None {
			return make_err(u, node, ik, "integer value out of target range")
		}
		return {}
	}
	uv, uok := as_uint(u.doc, node)
	if !uok {
		if resolve_scalar_kind(u.doc, node) == .Int {
			return make_err(u, node, .Integer_Overflow, "integer value invalid or overflows unsigned target")
		}
		return make_err(u, node, .Type_Mismatch, "expected unsigned YAML integer")
	}
	if ik := write_int_checked(dst.data, v, size, 0, uv, true); ik != .None {
		return make_err(u, node, ik, "unsigned integer out of target range")
	}
	return {}
}

@(private, require_results)
unmarshal_scalar :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_String:
		if node.kind != .Scalar {
			return make_err(u, node, .Type_Mismatch, "expected YAML string scalar")
		}
		ct := resolve_tag(u.doc, node.tag)
		if ct == .Null || ct == .Bool || ct == .Int || ct == .Float {
			return make_err(u, node, .Type_Mismatch, "explicitly typed scalar cannot unmarshal into string")
		}
		raw := span_slice(u.doc, node.span)
		dec: string
		if node.style == .Plain && !has_line_break(raw) {
			cloned, cerr := strings.clone(raw, u.alloc)
			if cerr != nil {
				return make_err(u, node, .Out_Of_Memory, "out of memory cloning string")
			}
			dec = cloned
		} else {
			d, dok := scalar_string(u.doc, node, u.alloc)
			if !dok {
				return make_err(u, node, .Out_Of_Memory, "failed decoding YAML string scalar")
			}
			dec = d
		}
		if v.is_cstring {
			cs, cerr := strings.clone_to_cstring(dec, u.alloc)
			delete(dec, u.alloc)
			if cerr != nil {
				return make_err(u, node, .Out_Of_Memory, "out of memory cloning cstring")
			}
			(^cstring)(dst.data)^ = cs
		} else {
			(^string)(dst.data)^ = dec
		}
		return {}
	case ^runtime.Type_Info_Boolean:
		bv, bok := as_bool(u.doc, node)
		if !bok {
			return make_err(u, node, .Type_Mismatch, "expected YAML boolean")
		}
		(^bool)(dst.data)^ = bv
		return {}
	case ^runtime.Type_Info_Integer:
		return unmarshal_integer(u, node, dst, v, ti.size)
	case ^runtime.Type_Info_Float:
		fv, fok := as_float(u.doc, node)
		if !fok {
			return make_err(u, node, .Type_Mismatch, "expected YAML float")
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
		ev, ek := resolve_enum_node(u, node, v)
		if ek != .None {
			return make_err(u, node, ek, "invalid enum value")
		}
		bti := runtime.type_info_base(v.base)
		biti, bok := bti.variant.(^runtime.Type_Info_Integer)
		if !bok {
			return make_err(u, node, .Unsupported_Type, "unsupported enum backing type")
		}
		if ik := write_int_checked(dst.data, biti, bti.size, ev, 0, false); ik != .None {
			return make_err(u, node, ik, "enum value out of range")
		}
		return {}
	}
	return make_err(u, node, .Unsupported_Type, "unsupported target type")
}

@(private, require_results)
unmarshal_node :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any) -> Unmarshal_Error {
	if dst.data == nil {
		return make_err(u, node, .Invalid_Target, "nil target")
	}
	if node_is_yaml_null(u.doc, node) {
		return {}
	}
	if custom_fn, ok := find_custom_unmarshaler(u, dst.id); ok {
		err := custom_fn(u.doc, node, dst, u.alloc)
		if err.kind != .None && err.path_len == 0 {
			if err.line == 0 {
				err.line = int(node.span.start_line)
				err.column = int(node.span.start_col)
			}
			format_error_path(&u.path, &err)
		}
		return err
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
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
	popts := OPTS_DEFAULT
	if opts.max_depth > 0 {
		popts.max_depth = opts.max_depth
	}
	doc, perr := parse(data, popts, allocator)
	defer document_destroy(&doc)
	if perr.code != .None {
		return Unmarshal_Error{kind = .Parse_Error, line = int(perr.span.start_line), column = int(perr.span.start_col), message = perr.msg}
	}
	if doc.root == nil {
		return {}
	}
	if !opts.keep_aliases {
		if !resolve_aliases(&doc, allocator) {
			return Unmarshal_Error{kind = .Parse_Error, message = "cyclic or unresolved YAML alias"}
		}
	}
	ctx := Unmarshal_Ctx{doc = &doc, opts = opts, alloc = allocator}
	field_cache_init(&ctx.cache, allocator)
	defer field_cache_destroy(&ctx.cache)
	return unmarshal_node(&ctx, doc.root, dst)
}

@(private, require_results)
unmarshal_file_any :: proc(path: string, dst: any, opts := UNMARSHAL_DEFAULT, allocator := context.allocator) -> Unmarshal_Error {
	raw, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return Unmarshal_Error{kind = .Io_Error, message = "failed to read YAML file"}
	}
	defer delete(raw, allocator)
	return unmarshal_any(string(raw), dst, opts, allocator)
}

// unmarshal decodes UTF-8 YAML bytes directly into ptr using allocator.
@(require_results)
unmarshal :: proc(
	data: []byte,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(string(data), any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_string decodes a UTF-8 YAML string directly into ptr using allocator.
@(require_results)
unmarshal_string :: proc(
	data: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(data, any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_file reads a YAML file at path and decodes it directly into ptr.
@(require_results)
unmarshal_file :: proc(
	path: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_file_any(path, any{ptr, typeid_of(T)}, opts, allocator)
}
