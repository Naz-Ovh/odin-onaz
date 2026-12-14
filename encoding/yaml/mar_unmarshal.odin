// High-speed Go-style YAML 1.2 Core Schema unmarshaling from the flat tree
// directly into typed Odin values with source-positioned errors, custom hooks,
// unions, string/integer maps, and alias expansion within parser limits.
package yaml

import "base:runtime"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strings"
import "onaz:encoding/codec"

@(private)
Mar_Unmarshal_Ctx :: struct {
	tree:        ^Tree,
	opts:        Unmarshal_Options,
	alloc:       runtime.Allocator,
	cache:       codec.Field_Cache,
	path:        codec.Path_Stack,
	last_tid:    typeid,
	last_fields: []codec.Struct_Field_Meta,
	last_valid:  bool,
}

@(private, require_results)
mar_cached_unmarshal_fields :: proc(u: ^Mar_Unmarshal_Ctx, tid: typeid) -> []codec.Struct_Field_Meta {
	if u.last_valid && u.last_tid == tid {
		return u.last_fields
	}
	fields := codec.field_cache_get(&u.cache, tid, "yaml")
	u.last_tid = tid
	u.last_fields = fields
	u.last_valid = true
	return fields
}

@(private, require_results)
mar_resolve_node :: proc(t: ^Tree, id: Node_Id) -> (d: Node_Id, n: ^Node) {
	cur := id
	for _ in 0 ..< 64 {
		if !node_ok(t, cur) {
			return NO_NODE, nil
		}
		p := node_ptr(t, cur)
		if p.kind != .Alias {
			return cur, p
		}
		if p.alias_target == NO_NODE {
			return NO_NODE, nil
		}
		cur = p.alias_target
	}
	if !node_ok(t, cur) {
		return NO_NODE, nil
	}
	return cur, node_ptr(t, cur)
}

@(private, require_results)
mar_child_count :: proc(t: ^Tree, id: Node_Id) -> int {
	n := node_ptr(t, id)
	count := 0
	ch := n.first_child
	for ch != NO_NODE {
		count += 1
		ch = node_ptr(t, ch).next_sibling
	}
	return count
}

@(private, require_results)
mar_make_err :: proc(
	u: ^Mar_Unmarshal_Ctx,
	node: Node_Id,
	kind: Unmarshal_Error_Kind,
	msg: string,
	extra_key := "",
) -> Unmarshal_Error {
	err := Unmarshal_Error{kind = kind, message = msg}
	if u != nil && node != NO_NODE {
		line, col := node_pos(u.tree, node)
		err.line = int(line)
		err.column = int(col)
	}
	if u != nil {
		codec.format_error_path(&u.path, &err, extra_key)
	}
	return err
}

@(private, require_results)
mar_find_unmarshal_hook :: proc(u: ^Mar_Unmarshal_Ctx, id: typeid) -> (Custom_Unmarshaler, bool) {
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
mar_deref :: proc(t: ^Tree, id: Node_Id) -> Node_Id {
	d, _ := mar_resolve_node(t, id)
	return d
}

@(private, require_results)
mar_key_is_complex_node :: proc(n: ^Node) -> bool {
	return ((n.style_bits >> 3) & 0x7) == 0x7
}

@(private, require_results)
mar_resolve_enum_id :: proc(u: ^Mar_Unmarshal_Ctx, node: Node_Id, eti: ^runtime.Type_Info_Enum) -> (i64, Unmarshal_Error_Kind) {
	d, n := mar_resolve_node(u.tree, node)
	if n == nil || n.kind != .Scalar {
		return 0, .Type_Mismatch
	}
	_ = d
	for name, i in eti.names {
		if name == n.val {
			return i64(eti.values[i]), .None
		}
	}
	if iv, iok := as_int(u.tree, node); iok {
		return iv, .None
	}
	return 0, .Type_Mismatch
}

@(private, require_results)
mar_unmarshal_bit_set :: proc(
	u: ^Mar_Unmarshal_Ctx,
	node: Node_Id,
	dst: any,
	bti: ^runtime.Type_Info_Bit_Set,
	size: int,
) -> Unmarshal_Error {
	seq_node := node_ptr(u.tree, node)
	if seq_node.kind != .Seq {
		return mar_make_err(u, node, .Type_Mismatch, "expected YAML sequence for bit_set")
	}
	elem_ti := runtime.type_info_base(bti.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	bits := u128(0)
	ch := seq_node.first_child
	idx := 0
	for ch != NO_NODE {
		v: i64
		if is_enum {
			ev, ek := mar_resolve_enum_id(u, ch, eti)
			if ek != .None {
				codec.path_push_index(&u.path, idx)
				err := mar_make_err(u, ch, ek, "invalid enum member in bit_set")
				codec.path_pop(&u.path)
				return err
			}
			v = ev
		} else if iv, iok := as_int(u.tree, ch); iok {
			v = iv
		} else {
			codec.path_push_index(&u.path, idx)
			err := mar_make_err(u, ch, .Type_Mismatch, "expected integer or enum string in bit_set")
			codec.path_pop(&u.path)
			return err
		}
		if v < bti.lower || v > bti.upper {
			codec.path_push_index(&u.path, idx)
			err := mar_make_err(u, ch, .Integer_Overflow, "bit_set element out of range")
			codec.path_pop(&u.path)
			return err
		}
		bits |= u128(1) << u128(v - bti.lower)
		idx += 1
		ch = node_ptr(u.tree, ch).next_sibling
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
		return mar_make_err(u, node, .Unsupported_Type, "unsupported bit_set backing size")
	}
	return {}
}

@(private, require_results)
mar_unmarshal_struct :: proc(u: ^Mar_Unmarshal_Ctx, node: Node_Id, dst: any) -> Unmarshal_Error {
	map_node := node_ptr(u.tree, node)
	if map_node.kind != .Map {
		return mar_make_err(u, node, .Type_Mismatch, "expected YAML mapping for struct")
	}
	fields := mar_cached_unmarshal_fields(u, dst.id)
	entry := map_node.first_child
	for entry != NO_NODE {
		ep := node_ptr(u.tree, entry)
		next := ep.next_sibling
		if mar_key_is_complex_node(ep) {
			if u.opts.disallow_unknown_fields {
				return mar_make_err(u, entry, .Unknown_Field, "non-scalar YAML mapping key")
			}
			entry = next
			continue
		}
		kstr := ep.key
		found: ^codec.Struct_Field_Meta = nil
		for &f in fields {
			if f.name == kstr {
				found = &f
				break
			}
		}
		if found == nil {
			if u.opts.disallow_unknown_fields {
				return mar_make_err(u, entry, .Unknown_Field, "unknown YAML mapping key", kstr)
			}
			entry = next
			continue
		}
		codec.path_push_key(&u.path, found.name)
		fp := rawptr(uintptr(dst.data) + found.offset)
		err := mar_unmarshal_node(u, entry, any{fp, found.ti.id})
		codec.path_pop(&u.path)
		if err.kind != .None {
			return err
		}
		entry = next
	}
	return {}
}

@(private, require_results)
mar_unmarshal_sequence :: proc(
	u: ^Mar_Unmarshal_Ctx,
	node: Node_Id,
	dst: any,
	ti: ^runtime.Type_Info,
) -> Unmarshal_Error {
	seq_node := node_ptr(u.tree, node)
	if seq_node.kind != .Seq {
		return mar_make_err(u, node, .Type_Mismatch, "expected YAML sequence")
	}
	count := mar_child_count(u.tree, node)
	elem: ^runtime.Type_Info
	base_ptr: rawptr

	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Slice:
		elem = v.elem
		if count > 0 {
			buf, aerr := mem.alloc_bytes(count * elem.size, max(elem.align, 1), u.alloc)
			if aerr != nil {
				return mar_make_err(u, node, .Out_Of_Memory, "out of memory allocating slice")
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
				return mar_make_err(u, node, .Out_Of_Memory, "out of memory allocating dynamic array")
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
			return mar_make_err(u, node, .Type_Mismatch, "YAML sequence exceeds fixed array capacity")
		}
		base_ptr = dst.data
	case:
		return mar_make_err(u, node, .Unsupported_Type, "unsupported sequence type")
	}

	ch := seq_node.first_child
	idx := 0
	for ch != NO_NODE {
		codec.path_push_index(&u.path, idx)
		ep := rawptr(uintptr(base_ptr) + uintptr(idx * elem.size))
		err := mar_unmarshal_node(u, ch, any{ep, elem.id})
		codec.path_pop(&u.path)
		if err.kind != .None {
			return err
		}
		idx += 1
		ch = node_ptr(u.tree, ch).next_sibling
	}
	return {}
}

@(private, require_results)
mar_score_union_variant :: proc(u: ^Mar_Unmarshal_Ctx, node: Node_Id, var_ti: ^runtime.Type_Info) -> int {
	base := runtime.type_info_base(var_ti)
	kind := node_kind(u.tree, node)
	#partial switch kind {
	case .Scalar:
		sk := scalar_kind(u.tree, node)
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
				s := val_text(u.tree, node)
				for name in eti.names {
					if name == s {
						return 95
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
			fields := mar_cached_unmarshal_fields(u, var_ti.id)
			hits := 0
			ch := node_ptr(u.tree, node).first_child
			for ch != NO_NODE {
				cp := node_ptr(u.tree, ch)
				if !mar_key_is_complex_node(cp) {
					kstr := cp.key
					for f in fields {
						if f.name == kstr {
							hits += 1
							break
						}
					}
				}
				ch = cp.next_sibling
			}
			return 100 + hits
		}
		if _, ok := base.variant.(^runtime.Type_Info_Map); ok {
			return 50
		}
		return -1
	case .Null, .Alias:
		return -1
	}
	return -1
}

@(private, require_results)
mar_unmarshal_union :: proc(
	u: ^Mar_Unmarshal_Ctx,
	node: Node_Id,
	dst: any,
	uv: ^runtime.Type_Info_Union,
) -> Unmarshal_Error {
	if len(uv.variants) == 0 {
		return mar_make_err(u, node, .Unsupported_Type, "empty union has no variants")
	}
	if len(uv.variants) == 1 && !uv.no_nil {
		inner := uv.variants[0]
		if err := mar_unmarshal_node(u, node, any{dst.data, inner.id}); err.kind != .None {
			return err
		}
		reflect.set_union_variant_type_info(dst, inner)
		return {}
	}
	best_score := -1
	best_ti: ^runtime.Type_Info = nil
	for vti in uv.variants {
		sc := mar_score_union_variant(u, node, vti)
		if sc > best_score {
			best_score = sc
			best_ti = vti
		}
	}
	if best_ti == nil {
		return mar_make_err(u, node, .Type_Mismatch, "no matching union variant for YAML value")
	}
	if err := mar_unmarshal_node(u, node, any{dst.data, best_ti.id}); err.kind != .None {
		return err
	}
	reflect.set_union_variant_type_info(dst, best_ti)
	return {}
}

@(private, require_results)
mar_unmarshal_integer :: proc(
	u: ^Mar_Unmarshal_Ctx,
	node: Node_Id,
	dst: any,
	v: ^runtime.Type_Info_Integer,
	size: int,
) -> Unmarshal_Error {
	if _, plain := mar_is_plain_scalar(u, node); plain {
		s := node_ptr(u.tree, node).val
		if v.signed {
			if iv, pure, ov := mar_parse_plain_i64(s); pure {
				if ov {
					return mar_make_err(u, node, .Integer_Overflow, "integer value overflows signed target")
				}
				if ik := codec.write_int_checked(dst.data, v, size, iv, 0, false); ik != .None {
					return mar_make_err(u, node, ik, "integer value out of target range")
				}
				return {}
			}
		} else {
			if uv, pure, ov := mar_parse_plain_u64(s); pure {
				if ov {
					return mar_make_err(u, node, .Integer_Overflow, "integer value invalid or overflows unsigned target")
				}
				if ik := codec.write_int_checked(dst.data, v, size, 0, uv, true); ik != .None {
					return mar_make_err(u, node, ik, "unsigned integer out of target range")
				}
				return {}
			}
		}
	}
	if v.signed {
		iv, iok := as_int(u.tree, node)
		if !iok {
			if scalar_kind(u.tree, node) == .Int {
				return mar_make_err(u, node, .Integer_Overflow, "integer value overflows signed target")
			}
			return mar_make_err(u, node, .Type_Mismatch, "expected YAML integer")
		}
		if ik := codec.write_int_checked(dst.data, v, size, iv, 0, false); ik != .None {
			return mar_make_err(u, node, ik, "integer value out of target range")
		}
		return {}
	}
	uv, uok := as_uint(u.tree, node)
	if !uok {
		if scalar_kind(u.tree, node) == .Int {
			return mar_make_err(u, node, .Integer_Overflow, "integer value invalid or overflows unsigned target")
		}
		return mar_make_err(u, node, .Type_Mismatch, "expected unsigned YAML integer")
	}
	if ik := codec.write_int_checked(dst.data, v, size, 0, uv, true); ik != .None {
		return mar_make_err(u, node, ik, "unsigned integer out of target range")
	}
	return {}
}

@(private, require_results)
mar_unmarshal_string :: proc(
	u: ^Mar_Unmarshal_Ctx,
	node: Node_Id,
	dst: any,
	v: ^runtime.Type_Info_String,
) -> Unmarshal_Error {
	sn := node_ptr(u.tree, node)
	if sn.kind != .Scalar {
		return mar_make_err(u, node, .Type_Mismatch, "expected YAML string scalar")
	}
	if len(sn.tag) > 0 && scalar_kind(u.tree, node) != .String {
		return mar_make_err(u, node, .Type_Mismatch, "explicitly typed scalar cannot unmarshal into string")
	}
	raw := sn.val
	dec, cerr := strings.clone(raw, u.alloc)
	if cerr != nil {
		return mar_make_err(u, node, .Out_Of_Memory, "out of memory cloning string")
	}
	if v.is_cstring {
		cs, cstr_err := strings.clone_to_cstring(dec, u.alloc)
		delete(dec, u.alloc)
		if cstr_err != nil {
			return mar_make_err(u, node, .Out_Of_Memory, "out of memory cloning cstring")
		}
		(^cstring)(dst.data)^ = cs
	} else {
		(^string)(dst.data)^ = dec
	}
	return {}
}

@(private, require_results)
mar_unmarshal_scalar :: proc(u: ^Mar_Unmarshal_Ctx, node: Node_Id, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_String:
		return mar_unmarshal_string(u, node, dst, v)
	case ^runtime.Type_Info_Boolean:
		if n, plain := mar_is_plain_scalar(u, node); plain {
			if n.val == "true" || n.val == "True" || n.val == "TRUE" {
				(^bool)(dst.data)^ = true
				return {}
			}
			if n.val == "false" || n.val == "False" || n.val == "FALSE" {
				(^bool)(dst.data)^ = false
				return {}
			}
			return mar_make_err(u, node, .Type_Mismatch, "expected YAML boolean")
		}
		bv, bok := as_bool(u.tree, node)
		if !bok {
			return mar_make_err(u, node, .Type_Mismatch, "expected YAML boolean")
		}
		(^bool)(dst.data)^ = bv
		return {}
	case ^runtime.Type_Info_Integer:
		return mar_unmarshal_integer(u, node, dst, v, ti.size)
	case ^runtime.Type_Info_Float:
		if n, plain := mar_is_plain_scalar(u, node); plain {
			if fv, pure := mar_parse_plain_f64(n.val); pure {
				switch ti.size {
				case 2:
					(^f16)(dst.data)^ = f16(fv)
				case 4:
					(^f32)(dst.data)^ = f32(fv)
				case 8:
					(^f64)(dst.data)^ = fv
				case:
					return mar_make_err(u, node, .Unsupported_Type, "unsupported float size")
				}
				return {}
			}
		}
		fv, fok := as_float(u.tree, node)
		if !fok {
			return mar_make_err(u, node, .Type_Mismatch, "expected YAML float")
		}
		switch ti.size {
		case 2:
			(^f16)(dst.data)^ = f16(fv)
		case 4:
			(^f32)(dst.data)^ = f32(fv)
		case 8:
			(^f64)(dst.data)^ = fv
		case:
			return mar_make_err(u, node, .Unsupported_Type, "unsupported float size")
		}
		return {}
	case ^runtime.Type_Info_Enum:
		ev, ek := mar_resolve_enum_id(u, node, v)
		if ek != .None {
			return mar_make_err(u, node, ek, "invalid enum value")
		}
		bti := runtime.type_info_base(v.base)
		biti, bok := bti.variant.(^runtime.Type_Info_Integer)
		if !bok {
			return mar_make_err(u, node, .Unsupported_Type, "unsupported enum backing type")
		}
		if ik := codec.write_int_checked(dst.data, biti, bti.size, ev, 0, false); ik != .None {
			return mar_make_err(u, node, ik, "enum value out of range")
		}
		return {}
	}
	return mar_make_err(u, node, .Unsupported_Type, "unsupported target type")
}

@(private, require_results)
mar_unmarshal_node :: proc(u: ^Mar_Unmarshal_Ctx, node: Node_Id, dst: any) -> Unmarshal_Error {
	if dst.data == nil {
		return mar_make_err(u, node, .Invalid_Target, "nil target")
	}
	if node == NO_NODE {
		return {}
	}
	d, dn := mar_resolve_node(u.tree, node)
	if dn == nil || dn.kind == .Null {
		return {}
	}
	if dn.kind == .Scalar && len(dn.tag) > 0 && scalar_kind(u.tree, d) == .Null {
		return {}
	}
	if len(u.opts.custom_unmarshalers) > 0 {
		if custom_fn, ok := mar_find_unmarshal_hook(u, dst.id); ok {
			err := custom_fn(u.tree, d, dst, u.alloc)
			if err.kind != .None {
				if err.line == 0 {
					line, col := node_pos(u.tree, d)
					err.line = int(line)
					err.column = int(col)
				}
				if err.path_len == 0 {
					codec.format_error_path(&u.path, &err)
				}
			}
			return err
		}
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Pointer:
		buf, aerr := mem.alloc_bytes(max(v.elem.size, 1), max(v.elem.align, 1), u.alloc)
		if aerr != nil {
			return mar_make_err(u, d, .Out_Of_Memory, "out of memory allocating pointer")
		}
		p := raw_data(buf)
		(^rawptr)(dst.data)^ = p
		return mar_unmarshal_node(u, d, any{p, v.elem.id})
	case ^runtime.Type_Info_Union:
		return mar_unmarshal_union(u, d, dst, v)
	case ^runtime.Type_Info_Struct:
		return mar_unmarshal_struct(u, d, dst)
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		return mar_unmarshal_sequence(u, d, dst, ti)
	case ^runtime.Type_Info_Map:
		return mar_unmarshal_map(u, d, dst, v)
	case ^runtime.Type_Info_Bit_Set:
		return mar_unmarshal_bit_set(u, d, dst, v, ti.size)
	}
	return mar_unmarshal_scalar(u, d, dst, ti)
}

@(private, require_results)
mar_unmarshal_any :: proc(
	data: string,
	dst: any,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	if dst.data == nil {
		return Unmarshal_Error{kind = .Invalid_Target, message = "nil destination pointer"}
	}
	popts := OPTS_DEFAULT
	if opts.max_depth > 0 {
		popts.max_depth = opts.max_depth
	}
	if opts.max_alias_nodes > 0 {
		popts.max_alias_nodes = opts.max_alias_nodes
	}
	tree, perr := parse(data, popts, allocator)
	if perr.code != .None {
		msg := perr.msg if len(perr.msg) > 0 else error_string(perr.code)
		return Unmarshal_Error{
			kind    = .Parse_Error,
			line    = int(perr.line),
			column  = int(perr.col),
			message = msg,
		}
	}
	defer tree_destroy(&tree)
	if doc_count(&tree) == 0 {
		return {}
	}
	root := doc_root(&tree, 0)
	if root == NO_NODE {
		return {}
	}
	ctx := Mar_Unmarshal_Ctx{tree = &tree, opts = opts, alloc = allocator}
	codec.field_cache_init(&ctx.cache, allocator)
	defer codec.field_cache_destroy(&ctx.cache)
	return mar_unmarshal_node(&ctx, root, dst)
}

@(private, require_results)
mar_unmarshal_file_any :: proc(
	path: string,
	dst: any,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	raw, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return Unmarshal_Error{kind = .Io_Error, message = "failed to read YAML file"}
	}
	defer delete(raw, allocator)
	return mar_unmarshal_any(string(raw), dst, opts, allocator)
}

// unmarshal decodes UTF-8 YAML bytes directly into ptr using allocator.
@(require_results)
unmarshal :: proc(
	data: []byte,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return mar_unmarshal_any(string(data), any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_string decodes a UTF-8 YAML string directly into ptr using allocator.
@(require_results)
unmarshal_string :: proc(
	data: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return mar_unmarshal_any(data, any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_file reads a YAML file at path and decodes it directly into ptr.
@(require_results)
unmarshal_file :: proc(
	path: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return mar_unmarshal_file_any(path, any{ptr, typeid_of(T)}, opts, allocator)
}
