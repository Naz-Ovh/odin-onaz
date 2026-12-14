// High-speed Go-style TOML unmarshaling directly into typed Odin values with
// per-call struct-field caching, single-pass DOM parsing, and explicit
// caller-controlled allocator ownership.
package toml

import "base:runtime"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strings"

// Unmarshal_Options configures TOML struct unmarshaling.
Unmarshal_Options :: struct {
	disallow_unknown_fields: bool,
	max_depth:               u32,
}

UNMARSHAL_DEFAULT :: Unmarshal_Options{}

// Unmarshal_Error_Kind classifies unmarshaling failures.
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

// Unmarshal_Error describes a TOML unmarshaling failure. Messages are static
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
	hash:       u64,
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
			hash       = key_hash(fname),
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
	opts:  Unmarshal_Options,
	alloc: runtime.Allocator,
	cache: Field_Cache,
}

@(private, require_results)
make_err :: proc(kind: Unmarshal_Error_Kind, msg: string, line := 0, col := 0) -> Unmarshal_Error {
	return Unmarshal_Error{kind = kind, line = line, column = col, message = msg}
}

@(private, require_results)
write_int_checked :: proc(ptr: rawptr, iti: ^runtime.Type_Info_Integer, size: int, val: i64) -> Unmarshal_Error_Kind {
	if iti.signed {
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
	if val < 0 {
		return .Integer_Overflow
	}
	uv := u64(val)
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
unmarshal_bit_set :: proc(node: ^Node, dst: any, bti: ^runtime.Type_Info_Bit_Set, size: int) -> Unmarshal_Error {
	if node.kind != .Array {
		return make_err(.Type_Mismatch, "expected TOML array for bit_set")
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
				return make_err(ek, "invalid enum member in bit_set")
			}
			v = ev
		} else if item.kind == .Integer {
			v = item.i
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
	if node.kind != .Table {
		return make_err(.Type_Mismatch, "expected TOML table for struct")
	}
	fields := field_cache_get(&u.cache, dst.id, "toml")
	matched := 0
	for f in fields {
		e, _ := dom_table_probe_slot(node, f.hash, f.name)
		if e == nil {
			continue
		}
		matched += 1
		ft_ptr := rawptr(uintptr(dst.data) + f.offset)
		if err := unmarshal_node(u, e.value, any{ft_ptr, f.ti.id}); err.kind != .None {
			return err
		}
	}
	if u.opts.disallow_unknown_fields && matched < node.table_len {
		return make_err(.Unknown_Field, "unknown TOML table key")
	}
	return {}
}

@(private, require_results)
unmarshal_sequence :: proc(
	u: ^Unmarshal_Ctx,
	node: ^Node,
	dst: any,
	ti: ^runtime.Type_Info,
) -> Unmarshal_Error {
	if node.kind != .Array {
		return make_err(.Type_Mismatch, "expected TOML array")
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
			return make_err(.Type_Mismatch, "TOML array exceeds fixed array capacity")
		}
		base_ptr = dst.data
	case:
		return make_err(.Unsupported_Type, "unsupported sequence type")
	}

	for i in 0 ..< count {
		ep := rawptr(uintptr(base_ptr) + uintptr(i * elem.size))
		if err := unmarshal_node(u, node.items[i], any{ep, elem.id}); err.kind != .None {
			return err
		}
	}
	return {}
}

@(private, require_results)
unmarshal_map :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any, tmi: ^runtime.Type_Info_Map) -> Unmarshal_Error {
	if node.kind != .Table {
		return make_err(.Type_Mismatch, "expected TOML table for map")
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
	if node.table_len == 0 {
		return {}
	}
	cap_need := uintptr((node.table_len * 100 + runtime.MAP_LOAD_FACTOR - 1) / runtime.MAP_LOAD_FACTOR)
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
	for i in 0 ..< node.table_len {
		entry := node.entries[i]
		mem.zero(elem_ptr, val_size)
		if err := unmarshal_node(u, entry.value, any{elem_ptr, tmi.value.id}); err.kind != .None {
			return err
		}
		key_clone, kerr := strings.clone(entry.key, u.alloc)
		if kerr != nil {
			return make_err(.Out_Of_Memory, "out of memory cloning map key")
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
		if node.kind != .String {
			return make_err(.Type_Mismatch, "expected TOML string")
		}
		if v.is_cstring {
			cs, cerr := strings.clone_to_cstring(node.str, u.alloc)
			if cerr != nil {
				return make_err(.Out_Of_Memory, "out of memory cloning cstring")
			}
			(^cstring)(dst.data)^ = cs
		} else {
			s, serr := strings.clone(node.str, u.alloc)
			if serr != nil {
				return make_err(.Out_Of_Memory, "out of memory cloning string")
			}
			(^string)(dst.data)^ = s
		}
		return {}
	case ^runtime.Type_Info_Boolean:
		if node.kind != .Boolean {
			return make_err(.Type_Mismatch, "expected TOML boolean")
		}
		(^bool)(dst.data)^ = node.b
		return {}
	case ^runtime.Type_Info_Integer:
		if node.kind != .Integer {
			return make_err(.Type_Mismatch, "expected TOML integer")
		}
		if ik := write_int_checked(dst.data, v, ti.size, node.i); ik != .None {
			return make_err(ik, "integer value out of target range")
		}
		return {}
	case ^runtime.Type_Info_Float:
		fv: f64
		if node.kind == .Float {
			fv = node.f
		} else if node.kind == .Integer {
			fv = f64(node.i)
		} else {
			return make_err(.Type_Mismatch, "expected TOML float")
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
		ev, ek := resolve_enum_node(node, v)
		if ek != .None {
			return make_err(ek, "invalid enum value")
		}
		bti := runtime.type_info_base(v.base)
		biti, bok := bti.variant.(^runtime.Type_Info_Integer)
		if !bok {
			return make_err(.Unsupported_Type, "unsupported enum backing type")
		}
		if ik := write_int_checked(dst.data, biti, bti.size, ev); ik != .None {
			return make_err(ik, "enum value out of range")
		}
		return {}
	}
	return make_err(.Unsupported_Type, "unsupported target type")
}

@(private, require_results)
unmarshal_node :: proc(u: ^Unmarshal_Ctx, node: ^Node, dst: any) -> Unmarshal_Error {
	if node == nil || dst.data == nil {
		return make_err(.Invalid_Target, "nil target")
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
	if ti.id == typeid_of(Datetime) {
		#partial switch node.kind {
		case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
			(^Datetime)(dst.data)^ = node.dt
			return {}
		}
		return make_err(.Type_Mismatch, "expected TOML datetime")
	}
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
		return unmarshal_bit_set(node, dst, v, ti.size)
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
	doc, st := parse(data, Options{max_depth = opts.max_depth}, allocator)
	defer document_destroy(&doc)
	if st != .Ok {
		de := document_error(&doc)
		return make_err(.Parse_Error, de.message, de.line, de.column)
	}
	root := document_root(&doc)
	if root == nil {
		return make_err(.Parse_Error, "missing TOML document root")
	}
	ctx := Unmarshal_Ctx{opts = opts, alloc = allocator}
	field_cache_init(&ctx.cache, allocator)
	defer field_cache_destroy(&ctx.cache)
	return unmarshal_node(&ctx, root, dst)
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
		return make_err(.Io_Error, "failed to read TOML file")
	}
	defer delete(raw, allocator)
	return unmarshal_any(string(raw), dst, opts, allocator)
}

// unmarshal decodes UTF-8 TOML bytes directly into ptr using allocator for all
// strings, slices, dynamic arrays, pointers, and maps.
@(require_results)
unmarshal :: proc(
	data: []byte,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_any(string(data), any{ptr, typeid_of(T)}, opts, allocator)
}

// unmarshal_string decodes a UTF-8 TOML string directly into ptr.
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
