// High-speed Go-style YAML 1.2 Core Schema unmarshaling directly into typed
// Odin values with per-call struct-field caching, automatic alias expansion,
// and explicit caller-controlled allocator ownership.
package yaml

import "base:runtime"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strings"

// Unmarshal_Options configures YAML struct unmarshaling.
Unmarshal_Options :: struct {
	disallow_unknown_fields: bool,
	keep_aliases:            bool,
	max_depth:               u32,
}

UNMARSHAL_DEFAULT :: Unmarshal_Options{}

// Unmarshal_Error_Kind classifies YAML unmarshaling failures.
Unmarshal_Error_Kind :: enum u8 {
	None = 0,
	Parse_Error,
	Io_Error,
	Invalid_Target,
	Type_Mismatch,
	Integer_Overflow,
	Unknown_Field,
	Unsupported_Type,
	Out_Of_Memory,
}

// Unmarshal_Error describes a YAML unmarshaling failure. Messages are static
// string literals so callers never need to free error values.
Unmarshal_Error :: struct {
	kind:    Unmarshal_Error_Kind,
	line:    int,
	column:  int,
	message: string,
}

@(private)
Struct_Field_Meta :: struct {
	name:       string,
	offset:     uintptr,
	ti:         ^runtime.Type_Info,
	omit_empty: bool,
}

@(private)
Field_Cache :: struct {
	entries: map[typeid][]Struct_Field_Meta,
	alloc:   runtime.Allocator,
}

@(private)
field_cache_init :: proc(fc: ^Field_Cache, alloc: runtime.Allocator) {
	fc.alloc = alloc
	fc.entries = make(map[typeid][]Struct_Field_Meta, 16, alloc)
}

@(private)
field_cache_destroy :: proc(fc: ^Field_Cache) {
	for _, list in fc.entries {
		delete(list, fc.alloc)
	}
	delete(fc.entries)
	fc^ = {}
}

@(private)
parse_field_tag :: proc(raw_tag: string, key: string, default_name: string) -> (name: string, skip, omit_empty: bool) {
	val, has_tag := reflect.struct_tag_lookup(reflect.Struct_Tag(raw_tag), key)
	if !has_tag {
		return default_name, false, false
	}
	if val == "-" {
		return "", true, false
	}
	comma := strings.index_byte(val, ',')
	cname := val[:comma] if comma >= 0 else val
	rest := val[comma + 1:] if comma >= 0 else ""
	name = cname if len(cname) > 0 else default_name
	for len(rest) > 0 {
		next_c := strings.index_byte(rest, ',')
		opt := rest[:next_c] if next_c >= 0 else rest
		if opt == "omitempty" {
			omit_empty = true
		}
		if next_c < 0 {
			break
		}
		rest = rest[next_c + 1:]
	}
	return name, false, omit_empty
}

@(private)
collect_struct_fields :: proc(
	tid: typeid,
	base_off: uintptr,
	tag_key: string,
	out: ^[dynamic]Struct_Field_Meta,
) {
	ti := runtime.type_info_base(type_info_of(tid))
	st, sok := ti.variant.(^runtime.Type_Info_Struct)
	if !sok {
		return
	}
	n := int(st.field_count)
	for i in 0 ..< n {
		ft := st.types[i]
		off := base_off + st.offsets[i]
		if .Using in st.field_flags[i] {
			ft_base := runtime.type_info_base(ft)
			if _, is_sub := ft_base.variant.(^runtime.Type_Info_Struct); is_sub {
				collect_struct_fields(ft.id, off, tag_key, out)
				continue
			}
		}
		fname, skip, omit := parse_field_tag(st.tags[i], tag_key, st.names[i])
		if skip {
			continue
		}
		append(out, Struct_Field_Meta{
			name       = fname,
			offset     = off,
			ti         = ft,
			omit_empty = omit,
		})
	}
}

@(private, require_results)
field_cache_get :: proc(fc: ^Field_Cache, tid: typeid, tag_key: string) -> []Struct_Field_Meta {
	if existing, ok := fc.entries[tid]; ok {
		return existing
	}
	list := make([dynamic]Struct_Field_Meta, 0, 16, fc.alloc)
	collect_struct_fields(tid, 0, tag_key, &list)
	slice_out := list[:]
	fc.entries[tid] = slice_out
	return slice_out
}

@(private)
Unmarshal_Ctx :: struct {
	doc:   ^Document,
	opts:  Unmarshal_Options,
	alloc: runtime.Allocator,
	cache: Field_Cache,
}

@(private, require_results)
make_err :: proc(kind: Unmarshal_Error_Kind, msg: string, line := 0, col := 0) -> Unmarshal_Error {
	return Unmarshal_Error{kind = kind, line = line, column = col, message = msg}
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

// read_scalar_view returns a temporary decoded scalar string without allocating
// when the source span is a single-line plain scalar.
@(private, require_results)
read_scalar_view :: proc(doc: ^Document, n: ^Node, tmp_alloc: runtime.Allocator) -> (s: string, allocated: bool, ok: bool) {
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
write_int_checked :: proc(ptr: rawptr, iti: ^runtime.Type_Info_Integer, size: int, val: i64, uval: u64, is_unsigned: bool) -> Unmarshal_Error_Kind {
	if iti.signed {
		if is_unsigned {
			if uval > u64(max(i64)) {
				return .Integer_Overflow
			}
			return write_int_signed(ptr, size, i64(uval))
		}
		return write_int_signed(ptr, size, val)
	}
	uv: u64
	if is_unsigned {
		uv = uval
	} else {
		if val < 0 {
			return .Integer_Overflow
		}
		uv = u64(val)
	}
	switch size {
	case 1:
		if uv > u64(max(u8)) {
			return .Integer_Overflow
		}
		(^u8)(ptr)^ = u8(uv)
	case 2:
		if uv > u64(max(u16)) {
			return .Integer_Overflow
		}
		(^u16)(ptr)^ = u16(uv)
	case 4:
		if uv > u64(max(u32)) {
			return .Integer_Overflow
		}
		(^u32)(ptr)^ = u32(uv)
	case 8:
		(^u64)(ptr)^ = uv
	case 16:
		(^u128)(ptr)^ = u128(uv)
	case:
		return .Unsupported_Type
	}
	return .None
}

@(private, require_results)
write_int_signed :: proc(ptr: rawptr, size: int, val: i64) -> Unmarshal_Error_Kind {
	switch size {
	case 1:
		if val < i64(min(i8)) || val > i64(max(i8)) {
			return .Integer_Overflow
		}
		(^i8)(ptr)^ = i8(val)
	case 2:
		if val < i64(min(i16)) || val > i64(max(i16)) {
			return .Integer_Overflow
		}
		(^i16)(ptr)^ = i16(val)
	case 4:
		if val < i64(min(i32)) || val > i64(max(i32)) {
			return .Integer_Overflow
		}
		(^i32)(ptr)^ = i32(val)
	case 8:
		(^i64)(ptr)^ = val
	case 16:
		(^i128)(ptr)^ = i128(val)
	case:
		return .Unsupported_Type
	}
	return .None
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
		return make_err(.Type_Mismatch, "expected YAML sequence for bit_set")
	}
	elem_ti := runtime.type_info_base(bti.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	bits := u128(0)
	for item in node.seq {
		v: i64
		if is_enum {
			ev, ek := resolve_enum_node(u, item, eti)
			if ek != .None {
				return make_err(ek, "invalid enum member in bit_set")
			}
			v = ev
		} else if iv, iok := as_int(u.doc, item); iok {
			v = iv
		} else {
			return make_err(.Type_Mismatch, "expected integer or enum string in bit_set")
		}
		if v < bti.lower || v > bti.upper {
			return make_err(.Integer_Overflow, "bit_set element out of range")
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
		return make_err(.Unsupported_Type, "unsupported bit_set backing size")
	}
	return {}
}

@(private, require_results)
unmarshal_struct :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any) -> Unmarshal_Error {
	if node.kind != .Map {
		return make_err(.Type_Mismatch, "expected YAML mapping for struct")
	}
	fields := field_cache_get(&u.cache, dst.id, "yaml")
	for pair in node.map_pairs {
		kstr, kalloc, kok := read_scalar_view(u.doc, pair.key, u.cache.alloc)
		defer if kalloc {
			delete(kstr, u.cache.alloc)
		}
		if !kok {
			if u.opts.disallow_unknown_fields {
				return make_err(.Unknown_Field, "non-scalar YAML mapping key")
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
				return make_err(.Unknown_Field, "unknown YAML mapping key")
			}
			continue
		}
		fp := rawptr(uintptr(dst.data) + found.offset)
		if err := unmarshal_node(u, pair.val, any{fp, found.ti.id}); err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
unmarshal_sequence :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	if node.kind != .Seq {
		return make_err(.Type_Mismatch, "expected YAML sequence")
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
				return make_err(.Out_Of_Memory, "out of memory allocating slice")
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
				return make_err(.Out_Of_Memory, "out of memory allocating dynamic array")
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
			return make_err(.Type_Mismatch, "YAML sequence exceeds fixed array capacity")
		}
		base_ptr = dst.data
	case:
		return make_err(.Unsupported_Type, "unsupported sequence type")
	}

	for item, i in node.seq {
		ep := rawptr(uintptr(base_ptr) + uintptr(i * elem.size))
		if err := unmarshal_node(u, item, any{ep, elem.id}); err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
unmarshal_map :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, tmi: ^runtime.Type_Info_Map) -> Unmarshal_Error {
	if node.kind != .Map {
		return make_err(.Type_Mismatch, "expected YAML mapping for map")
	}
	kbase := runtime.type_info_base(tmi.key)
	kst, kis := kbase.variant.(^runtime.Type_Info_String)
	if !kis || kst.encoding != .UTF_8 {
		return make_err(.Unsupported_Type, "only UTF-8 string map keys are supported")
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
		return make_err(.Out_Of_Memory, "out of memory reserving map")
	}

	val_size := tmi.value.size
	val_align := max(tmi.value.align, 1)
	stack_elem: [64]u64
	stack_zero: [64]u64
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
			if len(eb) > 0 {
				delete(eb, u.cache.alloc)
			}
			if len(zb) > 0 {
				delete(zb, u.cache.alloc)
			}
			return make_err(.Out_Of_Memory, "out of memory allocating map scratch")
		}
		heap_elem = eb
		heap_zero = zb
		elem_ptr = raw_data(heap_elem)
		zero_ptr = raw_data(heap_zero)
	}

	is_cstr := reflect.is_cstring(tmi.key)
	for pair in node.map_pairs {
		key_clone, kalloc, kok := read_scalar_view(u.doc, pair.key, u.alloc)
		if !kok {
			return make_err(.Type_Mismatch, "expected scalar string map key")
		}
		if !kalloc {
			cloned, cerr := strings.clone(key_clone, u.alloc)
			if cerr != nil {
				return make_err(.Out_Of_Memory, "out of memory cloning map key")
			}
			key_clone = cloned
		}
		mem.zero(elem_ptr, val_size)
		if err := unmarshal_node(u, pair.val, any{elem_ptr, tmi.value.id}); err.kind != .None {
			delete(key_clone, u.alloc)
			return err
		}
		key_cstr: cstring
		kptr := rawptr(&key_clone)
		if is_cstr {
			key_cstr = cstring(raw_data(key_clone))
			kptr = rawptr(&key_cstr)
		}
		_, vptr, _, merr := runtime.__dynamic_map_entry(raw_map, tmi.map_info, kptr, zero_ptr)
		if merr != nil {
			delete(key_clone, u.alloc)
			return make_err(.Out_Of_Memory, "out of memory inserting map entry")
		}
		if val_size > 0 {
			mem.copy(vptr, elem_ptr, val_size)
		}
	}
	return {}
}

@(private, require_results)
unmarshal_scalar :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, ti: ^runtime.Type_Info) -> Unmarshal_Error {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_String:
		if node.kind != .Scalar {
			return make_err(.Type_Mismatch, "expected YAML string scalar")
		}
		dec, dok := scalar_string(u.doc, node, u.alloc)
		if !dok {
			return make_err(.Out_Of_Memory, "failed decoding YAML string scalar")
		}
		if v.is_cstring {
			cs, cerr := strings.clone_to_cstring(dec, u.alloc)
			delete(dec, u.alloc)
			if cerr != nil {
				return make_err(.Out_Of_Memory, "out of memory cloning cstring")
			}
			(^cstring)(dst.data)^ = cs
		} else {
			(^string)(dst.data)^ = dec
		}
		return {}
	case ^runtime.Type_Info_Boolean:
		bv, bok := as_bool(u.doc, node)
		if !bok {
			return make_err(.Type_Mismatch, "expected YAML boolean")
		}
		(^bool)(dst.data)^ = bv
		return {}
	case ^runtime.Type_Info_Integer:
		if v.signed {
			iv, iok := as_int(u.doc, node)
			if !iok {
				if _, uok := as_uint(u.doc, node); uok {
					return make_err(.Integer_Overflow, "integer value overflows signed target")
				}
				return make_err(.Type_Mismatch, "expected YAML integer")
			}
			if ik := write_int_checked(dst.data, v, ti.size, iv, 0, false); ik != .None {
				return make_err(ik, "integer value out of target range")
			}
			return {}
		}
		uv, uok := as_uint(u.doc, node)
		if !uok {
			if iv, iok := as_int(u.doc, node); iok && iv < 0 {
				return make_err(.Integer_Overflow, "negative integer for unsigned target")
			}
			return make_err(.Type_Mismatch, "expected unsigned YAML integer")
		}
		if ik := write_int_checked(dst.data, v, ti.size, 0, uv, true); ik != .None {
			return make_err(ik, "unsigned integer out of target range")
		}
		return {}
	case ^runtime.Type_Info_Float:
		fv, fok := as_float(u.doc, node)
		if !fok {
			return make_err(.Type_Mismatch, "expected YAML float")
		}
		switch ti.size {
		case 2:
			(^f16)(dst.data)^ = f16(fv)
		case 4:
			(^f32)(dst.data)^ = f32(fv)
		case 8:
			(^f64)(dst.data)^ = fv
		case:
			return make_err(.Unsupported_Type, "unsupported float size")
		}
		return {}
	case ^runtime.Type_Info_Enum:
		ev, ek := resolve_enum_node(u, node, v)
		if ek != .None {
			return make_err(ek, "invalid enum value")
		}
		bti := runtime.type_info_base(v.base)
		biti, bok := bti.variant.(^runtime.Type_Info_Integer)
		if !bok {
			return make_err(.Unsupported_Type, "unsupported enum backing type")
		}
		if ik := write_int_checked(dst.data, biti, bti.size, ev, 0, false); ik != .None {
			return make_err(ik, "enum value out of range")
		}
		return {}
	}
	return make_err(.Unsupported_Type, "unsupported target type")
}

@(private, require_results)
node_is_yaml_null :: proc(doc: ^Document, node: ^Node) -> bool {
	if node == nil || node.kind == .Null || node.kind == .None {
		return true
	}
	if node.kind == .Scalar && node.style == .Plain {
		return is_null_val(doc, node)
	}
	return false
}

@(private, require_results)
unmarshal_node :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any) -> Unmarshal_Error {
	if dst.data == nil {
		return make_err(.Invalid_Target, "nil target")
	}
	if node_is_yaml_null(u.doc, node) {
		return {}
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Pointer:
		buf, aerr := mem.alloc_bytes(max(v.elem.size, 1), max(v.elem.align, 1), u.alloc)
		if aerr != nil {
			return make_err(.Out_Of_Memory, "out of memory allocating pointer")
		}
		p := raw_data(buf)
		(^rawptr)(dst.data)^ = p
		return unmarshal_node(u, node, any{p, v.elem.id})
	case ^runtime.Type_Info_Union:
		if v.no_nil || len(v.variants) != 1 {
			return make_err(.Unsupported_Type, "only single-variant Maybe(T) unions are supported")
		}
		inner := v.variants[0]
		if err := unmarshal_node(u, node, any{dst.data, inner.id}); err.kind != .None {
			return err
		}
		reflect.set_union_variant_type_info(dst, inner)
		return {}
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
unmarshal_any :: proc(
	data: string,
	dst: any,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	if dst.data == nil {
		return make_err(.Invalid_Target, "nil destination pointer")
	}
	popts := OPTS_DEFAULT
	if opts.max_depth > 0 {
		popts.max_depth = opts.max_depth
	}
	doc, perr := parse(data, popts, allocator)
	defer document_destroy(&doc)
	if perr.code != .None {
		return make_err(.Parse_Error, perr.msg, int(perr.span.start_line), int(perr.span.start_col))
	}
	if doc.root == nil {
		return {}
	}
	if !opts.keep_aliases {
		if !resolve_aliases(&doc, allocator) {
			return make_err(.Parse_Error, "cyclic or unresolved YAML alias")
		}
	}
	ctx := Unmarshal_Ctx{doc = &doc, opts = opts, alloc = allocator}
	field_cache_init(&ctx.cache, allocator)
	defer field_cache_destroy(&ctx.cache)
	return unmarshal_node(&ctx, doc.root, dst)
}

@(private, require_results)
unmarshal_file_any :: proc(
	path: string,
	dst: any,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	raw, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return make_err(.Io_Error, "failed to read YAML file")
	}
	defer delete(raw, allocator)
	return unmarshal_any(string(raw), dst, opts, allocator)
}

// unmarshal decodes UTF-8 YAML bytes directly into ptr using allocator for all
// decoded strings, slices, dynamic arrays, pointers, and maps.
@(require_results)
unmarshal :: proc(
	data: []byte,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(string(data), any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_string decodes a UTF-8 YAML string directly into ptr.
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
