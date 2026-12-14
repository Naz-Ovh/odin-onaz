// Shared reflection, type-cache, numeric/container helpers, custom hook types,
// and zero-alloc error-path tracking for YAML marshal and unmarshal.
package yaml

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"

MAX_ERROR_PATH :: 64

// Custom_Marshaler writes a custom YAML representation directly into b.
Custom_Marshaler :: #type proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error

// Custom_Marshal_Entry pairs a typeid with a custom YAML marshaler callback.
Custom_Marshal_Entry :: struct {
	id: typeid,
	fn: Custom_Marshaler,
}

// Custom_Unmarshaler decodes node within doc into dst using alloc.
Custom_Unmarshaler :: #type proc(doc: ^Document, node: ^Node, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error

// Custom_Unmarshal_Entry pairs a typeid with a custom YAML unmarshaler callback.
Custom_Unmarshal_Entry :: struct {
	id: typeid,
	fn: Custom_Unmarshaler,
}

// Marshal_Options configures YAML marshaling formatting.
Marshal_Options :: struct {
	use_enum_names:    bool,
	sort_maps_by_key:  bool,
	omit_empty_all:    bool,
	indent:            int,
	custom_marshalers: []Custom_Marshal_Entry,
}

MARSHAL_DEFAULT :: Marshal_Options{
	use_enum_names = true,
	indent         = 2,
}

// Marshal_Error classifies YAML marshaling failures.
Marshal_Error :: enum u8 {
	None = 0,
	Unsupported_Type,
	Invalid_Key,
	Out_Of_Memory,
}

// Unmarshal_Options configures YAML struct unmarshaling.
Unmarshal_Options :: struct {
	disallow_unknown_fields: bool,
	keep_aliases:            bool,
	max_depth:               u32,
	custom_unmarshalers:     []Custom_Unmarshal_Entry,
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

// Unmarshal_Error describes a YAML unmarshaling failure with line/col and path.
Unmarshal_Error :: struct {
	kind:     Unmarshal_Error_Kind,
	line:     int,
	column:   int,
	message:  string,
	path_buf: [128]u8,
	path_len: u8,
}

// unmarshal_error_path returns the formatted field path (e.g. "mirrors[1].weight").
@(require_results)
unmarshal_error_path :: proc(err: ^Unmarshal_Error) -> string {
	if err == nil || err.path_len == 0 {
		return ""
	}
	return string(err.path_buf[:err.path_len])
}

@(private)
Path_Seg :: struct {
	key:      string,
	is_index: bool,
	index:    int,
}

@(private)
Path_Stack :: struct {
	segs:  [MAX_ERROR_PATH]Path_Seg,
	depth: int,
}

@(private)
path_push_key :: proc(ps: ^Path_Stack, key: string) {
	if ps.depth < MAX_ERROR_PATH {
		ps.segs[ps.depth] = Path_Seg{key = key}
	}
	ps.depth += 1
}

@(private)
path_push_index :: proc(ps: ^Path_Stack, idx: int) {
	if ps.depth < MAX_ERROR_PATH {
		ps.segs[ps.depth] = Path_Seg{is_index = true, index = idx}
	}
	ps.depth += 1
}

@(private)
path_pop :: proc(ps: ^Path_Stack) {
	if ps.depth > 0 {
		ps.depth -= 1
	}
}

@(private)
format_error_path :: proc(ps: ^Path_Stack, err: ^Unmarshal_Error, extra_key := "") {
	n := 0
	cap := len(err.path_buf)
	append_str := proc(buf: []u8, pos: ^int, cap: int, s: string) {
		take := min(len(s), cap - pos^)
		if take > 0 {
			copy(buf[pos^:pos^ + take], s[:take])
			pos^ += take
		}
	}
	count := min(ps.depth, MAX_ERROR_PATH)
	for i in 0 ..< count {
		seg := ps.segs[i]
		if seg.is_index {
			idx_buf: [24]u8
			idx_s := fmt.bprintf(idx_buf[:], "[%d]", seg.index)
			append_str(err.path_buf[:], &n, cap, idx_s)
		} else {
			if n > 0 {
				append_str(err.path_buf[:], &n, cap, ".")
			}
			append_str(err.path_buf[:], &n, cap, seg.key)
		}
	}
	if len(extra_key) > 0 {
		if n > 0 {
			append_str(err.path_buf[:], &n, cap, ".")
		}
		append_str(err.path_buf[:], &n, cap, extra_key)
	}
	err.path_len = u8(n)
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
parse_field_tag :: proc(raw_tag, key, default_name: string) -> (name: string, skip, omit_empty: bool) {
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
collect_struct_fields :: proc(tid: typeid, base_off: uintptr, tag_key: string, out: ^[dynamic]Struct_Field_Meta) {
	ti := runtime.type_info_base(type_info_of(tid))
	st, sok := ti.variant.(^runtime.Type_Info_Struct)
	if !sok {
		return
	}
	for i in 0 ..< int(st.field_count) {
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

@(private, require_results)
write_int_checked :: proc(ptr: rawptr, iti: ^runtime.Type_Info_Integer, size: int, val: i64, uval: u64, is_unsigned: bool) -> Unmarshal_Error_Kind {
	if iti.signed {
		sval := val
		if is_unsigned {
			if uval > u64(max(i64)) {
				return .Integer_Overflow
			}
			sval = i64(uval)
		}
		switch size {
		case 1:
			if sval < i64(min(i8)) || sval > i64(max(i8)) {
				return .Integer_Overflow
			}
			(^i8)(ptr)^ = i8(sval)
		case 2:
			if sval < i64(min(i16)) || sval > i64(max(i16)) {
				return .Integer_Overflow
			}
			(^i16)(ptr)^ = i16(sval)
		case 4:
			if sval < i64(min(i32)) || sval > i64(max(i32)) {
				return .Integer_Overflow
			}
			(^i32)(ptr)^ = i32(sval)
		case 8:
			(^i64)(ptr)^ = sval
		case 16:
			(^i128)(ptr)^ = i128(sval)
		case:
			return .Unsupported_Type
		}
		return .None
	}
	uv := uval
	if !is_unsigned {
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
read_any_int :: proc(ptr: rawptr, iti: ^runtime.Type_Info_Integer, size: int) -> (ival: i64, uval: u64, is_signed: bool, ok: bool) {
	if iti.signed {
		switch size {
		case 1:
			return i64((^i8)(ptr)^), 0, true, true
		case 2:
			return i64((^i16)(ptr)^), 0, true, true
		case 4:
			return i64((^i32)(ptr)^), 0, true, true
		case 8:
			return (^i64)(ptr)^, 0, true, true
		case 16:
			v128 := (^i128)(ptr)^
			if v128 < i128(min(i64)) || v128 > i128(max(i64)) {
				return 0, 0, true, false
			}
			return i64(v128), 0, true, true
		}
		return 0, 0, true, false
	}
	uv: u64
	switch size {
	case 1:
		uv = u64((^u8)(ptr)^)
	case 2:
		uv = u64((^u16)(ptr)^)
	case 4:
		uv = u64((^u32)(ptr)^)
	case 8:
		uv = (^u64)(ptr)^
	case 16:
		v128 := (^u128)(ptr)^
		if v128 > u128(max(u64)) {
			return 0, 0, false, false
		}
		uv = u64(v128)
	case:
		return 0, 0, false, false
	}
	return 0, uv, false, true
}

@(private, require_results)
read_bit_set_bits :: proc(ptr: rawptr, size: int) -> (u128, bool) {
	switch size {
	case 0:
		return 0, true
	case 1:
		return u128((^u8)(ptr)^), true
	case 2:
		return u128((^u16)(ptr)^), true
	case 4:
		return u128((^u32)(ptr)^), true
	case 8:
		return u128((^u64)(ptr)^), true
	case 16:
		return (^u128)(ptr)^, true
	}
	return 0, false
}

@(private, require_results)
unwrap_nullable :: proc(v: any) -> (inner: any, is_null: bool) {
	if v.data == nil || v.id == nil {
		return {}, true
	}
	cur := v
	for {
		ti := runtime.type_info_base(type_info_of(cur.id))
		#partial switch var in ti.variant {
		case ^runtime.Type_Info_Pointer:
			p := (^rawptr)(cur.data)^
			if p == nil {
				return {}, true
			}
			cur = any{p, var.elem.id}
		case ^runtime.Type_Info_Union:
			vid := reflect.union_variant_typeid(cur)
			if vid == nil {
				return {}, true
			}
			cur = any{cur.data, vid}
		case:
			return cur, false
		}
	}
}

@(private, require_results)
is_empty_any :: proc(v: any) -> bool {
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		return true
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_String:
		if var.is_cstring {
			cs := (^cstring)(unwrapped.data)^
			return cs == nil || len(cs) == 0
		}
		return len((^string)(unwrapped.data)^) == 0
	case ^runtime.Type_Info_Boolean:
		return !(^bool)(unwrapped.data)^
	case ^runtime.Type_Info_Integer:
		iv, uv, signed, ok := read_any_int(unwrapped.data, var, ti.size)
		return ok && ((signed && iv == 0) || (!signed && uv == 0))
	case ^runtime.Type_Info_Float:
		switch ti.size {
		case 2:
			return (^f16)(unwrapped.data)^ == 0
		case 4:
			return (^f32)(unwrapped.data)^ == 0
		case 8:
			return (^f64)(unwrapped.data)^ == 0
		}
	case ^runtime.Type_Info_Slice:
		return (^mem.Raw_Slice)(unwrapped.data).len == 0
	case ^runtime.Type_Info_Dynamic_Array:
		return (^mem.Raw_Dynamic_Array)(unwrapped.data).len == 0
	case ^runtime.Type_Info_Array:
		return var.count == 0
	case ^runtime.Type_Info_Map:
		return (^mem.Raw_Map)(unwrapped.data).len == 0
	case ^runtime.Type_Info_Bit_Set:
		bits, ok := read_bit_set_bits(unwrapped.data, ti.size)
		return ok && bits == 0
	}
	return false
}

@(private, require_results)
sequence_raw_view :: proc(v: any, ti: ^runtime.Type_Info) -> (base: rawptr, count: int, elem: ^runtime.Type_Info) {
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Slice:
		raw := (^mem.Raw_Slice)(v.data)
		return raw.data, raw.len, var.elem
	case ^runtime.Type_Info_Dynamic_Array:
		raw := (^mem.Raw_Dynamic_Array)(v.data)
		return raw.data, raw.len, var.elem
	case ^runtime.Type_Info_Array:
		return v.data, var.count, var.elem
	}
	return nil, 0, nil
}

@(private)
Map_KV :: struct {
	key:      string,
	key_buf:  [32]u8,
	key_len:  u8,
	key_int:  i64,
	key_uint: u64,
	val:      rawptr,
}

@(private, require_results)
map_kv_key_str :: proc(kv: ^Map_KV) -> string {
	return string(kv.key_buf[:kv.key_len]) if kv.key_len > 0 else kv.key
}

@(private, require_results)
collect_map_entries :: proc(
	raw_map: ^mem.Raw_Map,
	tmi: ^runtime.Type_Info_Map,
	sort_keys: bool,
	out: ^[dynamic]Map_KV,
) -> Marshal_Error {
	if raw_map.len == 0 || tmi.map_info == nil {
		return .None
	}
	kbase := runtime.type_info_base(tmi.key)
	is_int_key := false
	is_signed_key := false
	is_cstr := false
	iti: ^runtime.Type_Info_Integer
	#partial switch kv in kbase.variant {
	case ^runtime.Type_Info_String:
		if kv.encoding != .UTF_8 {
			return .Invalid_Key
		}
		is_cstr = kv.is_cstring
	case ^runtime.Type_Info_Integer:
		is_int_key = true
		is_signed_key = kv.signed
		iti = kv
	case:
		return .Invalid_Key
	}

	map_cap := uintptr(runtime.map_cap(raw_map^))
	ks, vs, hs, _, _ := runtime.map_kvh_data_dynamic(raw_map^, tmi.map_info)
	for b in 0 ..< map_cap {
		if !runtime.map_hash_is_valid(hs[b]) {
			continue
		}
		kp := rawptr(runtime.map_cell_index_dynamic(ks, tmi.map_info.ks, b))
		vp := rawptr(runtime.map_cell_index_dynamic(vs, tmi.map_info.vs, b))
		if !is_int_key {
			kstr := string((^cstring)(kp)^) if is_cstr else (^string)(kp)^
			append(out, Map_KV{key = kstr, val = vp})
			continue
		}
		iv, uv, signed, ok := read_any_int(kp, iti, kbase.size)
		if !ok {
			return .Invalid_Key
		}
		item := Map_KV{key_int = iv, key_uint = uv, val = vp}
		ks_out: string
		if signed {
			ks_out, _ = strconv.write_int(item.key_buf[:], iv, 10)
		} else {
			ks_out, _ = strconv.write_uint(item.key_buf[:], uv, 10)
		}
		item.key_len = u8(len(ks_out))
		append(out, item)
	}
	if sort_keys && len(out) > 1 {
		if is_int_key && is_signed_key {
			slice.sort_by(out[:], proc(a, b: Map_KV) -> bool { return a.key_int < b.key_int })
		} else if is_int_key {
			slice.sort_by(out[:], proc(a, b: Map_KV) -> bool { return a.key_uint < b.key_uint })
		} else {
			slice.sort_by(out[:], proc(a, b: Map_KV) -> bool { return a.key < b.key })
		}
	}
	return .None
}
