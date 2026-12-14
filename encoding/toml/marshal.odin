// Direct-to-buffer Go-style TOML marshaling from typed Odin values without
// building an intermediate DOM document.
package toml

import "base:runtime"
import "core:math"
import "core:mem"
import "core:reflect"
import "core:slice"
import "core:strings"

// Marshal_Options configures TOML marshaling behavior.
Marshal_Options :: struct {
	use_enum_names:   bool,
	sort_maps_by_key: bool,
	omit_empty_all:   bool,
}

MARSHAL_DEFAULT :: Marshal_Options{
	use_enum_names = true,
}

// Marshal_Error classifies TOML marshaling failures.
Marshal_Error :: enum u8 {
	None = 0,
	Unsupported_Type,
	Root_Must_Be_Table,
	Invalid_Key,
	Out_Of_Memory,
}

@(private)
Marshal_Ctx :: struct {
	b:     ^strings.Builder,
	opts:  Marshal_Options,
	cache: Field_Cache,
	alloc: runtime.Allocator,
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
			if var.no_nil || len(var.variants) != 1 {
				return cur, false
			}
			if reflect.is_nil(cur) {
				return {}, true
			}
			cur = any{cur.data, var.variants[0].id}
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
type_unwraps_to_table :: proc(ti: ^runtime.Type_Info) -> bool {
	cur := ti
	for cur != nil {
		base := runtime.type_info_base(cur)
		if base.id == typeid_of(Datetime) {
			return false
		}
		#partial switch v in base.variant {
		case ^runtime.Type_Info_Pointer:
			cur = v.elem
		case ^runtime.Type_Info_Union:
			if !v.no_nil && len(v.variants) == 1 {
				cur = v.variants[0]
			} else {
				return false
			}
		case ^runtime.Type_Info_Struct, ^runtime.Type_Info_Map:
			return true
		case:
			return false
		}
	}
	return false
}

@(private, require_results)
toml_val_is_section :: proc(v: any) -> bool {
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		return false
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	if ti.id == typeid_of(Datetime) {
		return false
	}
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct, ^runtime.Type_Info_Map:
		return true
	case ^runtime.Type_Info_Slice:
		return (^mem.Raw_Slice)(unwrapped.data).len > 0 && type_unwraps_to_table(var.elem)
	case ^runtime.Type_Info_Dynamic_Array:
		return (^mem.Raw_Dynamic_Array)(unwrapped.data).len > 0 && type_unwraps_to_table(var.elem)
	case ^runtime.Type_Info_Array:
		return var.count > 0 && type_unwraps_to_table(var.elem)
	}
	return false
}

@(private, require_results)
marshal_scalar_or_inline :: proc(m: ^Marshal_Ctx, v: any) -> Marshal_Error {
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		return .Unsupported_Type
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	if ti.id == typeid_of(Datetime) {
		dt := (^Datetime)(unwrapped.data)^
		has_date := dt.year != 0 || dt.month != 0 || dt.day != 0
		kind := Kind.Time_Local
		if has_date {
			if dt.offset_seconds != 0 {
				kind = .Datetime_Offset
			} else if dt.hour != 0 || dt.minute != 0 || dt.second != 0 || dt.nanosecond != 0 {
				kind = .Datetime_Local
			} else {
				kind = .Date_Local
			}
		}
		emit_dt(m.b, dt, kind)
		return .None
	}
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_String:
		s := string((^cstring)(unwrapped.data)^) if var.is_cstring else (^string)(unwrapped.data)^
		emit_toml_string(m.b, s)
	case ^runtime.Type_Info_Boolean:
		strings.write_string(m.b, "true" if (^bool)(unwrapped.data)^ else "false")
	case ^runtime.Type_Info_Integer:
		iv, uv, signed, ok := read_any_int(unwrapped.data, var, ti.size)
		if !ok || (!signed && uv > u64(max(i64))) {
			return .Unsupported_Type
		}
		strings.write_i64(m.b, iv if signed else i64(uv))
	case ^runtime.Type_Info_Float:
		fv: f64
		switch ti.size {
		case 2:
			fv = f64((^f16)(unwrapped.data)^)
		case 4:
			fv = f64((^f32)(unwrapped.data)^)
		case 8:
			fv = (^f64)(unwrapped.data)^
		case:
			return .Unsupported_Type
		}
		if math.is_nan(fv) {
			strings.write_string(m.b, "nan")
		} else {
			emit_float(m.b, fv)
		}
	case ^runtime.Type_Info_Enum:
		bti := runtime.type_info_base(var.base)
		biti, bok := bti.variant.(^runtime.Type_Info_Integer)
		if !bok {
			return .Unsupported_Type
		}
		iv, uv, signed, ok := read_any_int(unwrapped.data, biti, bti.size)
		if !ok || (!signed && uv > u64(max(i64))) {
			return .Unsupported_Type
		}
		val := iv if signed else i64(uv)
		if m.opts.use_enum_names {
			for ev, idx in var.values {
				if i64(ev) == val {
					emit_toml_string(m.b, var.names[idx])
					return .None
				}
			}
		}
		strings.write_i64(m.b, val)
	case ^runtime.Type_Info_Bit_Set:
		return marshal_bit_set(m, unwrapped, var, ti.size)
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		return marshal_inline_seq(m, unwrapped, ti)
	case ^runtime.Type_Info_Struct:
		return marshal_inline_struct(m, unwrapped)
	case ^runtime.Type_Info_Map:
		return marshal_inline_map(m, unwrapped, var)
	case:
		return .Unsupported_Type
	}
	return .None
}

@(private, require_results)
marshal_bit_set :: proc(m: ^Marshal_Ctx, v: any, bti: ^runtime.Type_Info_Bit_Set, size: int) -> Marshal_Error {
	bits, ok := read_bit_set_bits(v.data, size)
	if !ok {
		return .Unsupported_Type
	}
	elem_ti := runtime.type_info_base(bti.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	strings.write_byte(m.b, '[')
	first := true
	if is_enum {
		for ev, idx in eti.values {
			bit := i64(ev) - bti.lower
			if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 {
				continue
			}
			if !first {
				strings.write_string(m.b, ", ")
			}
			first = false
			if m.opts.use_enum_names {
				emit_toml_string(m.b, eti.names[idx])
			} else {
				strings.write_i64(m.b, i64(ev))
			}
		}
	} else {
		for bval := bti.lower; bval <= bti.upper; bval += 1 {
			bit := bval - bti.lower
			if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 {
				continue
			}
			if !first {
				strings.write_string(m.b, ", ")
			}
			first = false
			strings.write_i64(m.b, bval)
		}
	}
	strings.write_byte(m.b, ']')
	return .None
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

@(private, require_results)
marshal_inline_seq :: proc(m: ^Marshal_Ctx, v: any, ti: ^runtime.Type_Info) -> Marshal_Error {
	base, count, elem := sequence_raw_view(v, ti)
	strings.write_byte(m.b, '[')
	first := true
	for i in 0 ..< count {
		item := any{rawptr(uintptr(base) + uintptr(i * elem.size)), elem.id}
		if _, is_null := unwrap_nullable(item); is_null {
			continue
		}
		if !first {
			strings.write_string(m.b, ", ")
		}
		first = false
		if err := marshal_scalar_or_inline(m, item); err != .None {
			return err
		}
	}
	strings.write_byte(m.b, ']')
	return .None
}

@(private)
Map_KV :: struct {
	key: string,
	val: rawptr,
}

@(private, require_results)
collect_map_entries :: proc(m: ^Marshal_Ctx, raw_map: ^mem.Raw_Map, tmi: ^runtime.Type_Info_Map, out: ^[dynamic]Map_KV) -> Marshal_Error {
	kbase := runtime.type_info_base(tmi.key)
	kst, kis := kbase.variant.(^runtime.Type_Info_String)
	if !kis || kst.encoding != .UTF_8 {
		return .Invalid_Key
	}
	if raw_map.len == 0 || tmi.map_info == nil {
		return .None
	}
	map_cap := uintptr(runtime.map_cap(raw_map^))
	ks, vs, hs, _, _ := runtime.map_kvh_data_dynamic(raw_map^, tmi.map_info)
	is_cstr := kst.is_cstring
	for b in 0 ..< map_cap {
		if !runtime.map_hash_is_valid(hs[b]) {
			continue
		}
		kp := rawptr(runtime.map_cell_index_dynamic(ks, tmi.map_info.ks, b))
		vp := rawptr(runtime.map_cell_index_dynamic(vs, tmi.map_info.vs, b))
		kstr := string((^cstring)(kp)^) if is_cstr else (^string)(kp)^
		append(out, Map_KV{key = kstr, val = vp})
	}
	if m.opts.sort_maps_by_key && len(out) > 1 {
		slice.sort_by(out[:], proc(a, b: Map_KV) -> bool { return a.key < b.key })
	}
	return .None
}

@(private, require_results)
marshal_inline_struct :: proc(m: ^Marshal_Ctx, v: any) -> Marshal_Error {
	fields := field_cache_get(&m.cache, v.id, "toml")
	strings.write_byte(m.b, '{')
	first := true
	for f in fields {
		fv := any{rawptr(uintptr(v.data) + f.offset), f.ti.id}
		if _, is_null := unwrap_nullable(fv); is_null {
			continue
		}
		if (f.omit_empty || m.opts.omit_empty_all) && is_empty_any(fv) {
			continue
		}
		if !first {
			strings.write_string(m.b, ", ")
		}
		first = false
		emit_key(m.b, f.name)
		strings.write_string(m.b, " = ")
		if err := marshal_scalar_or_inline(m, fv); err != .None {
			return err
		}
	}
	strings.write_byte(m.b, '}')
	return .None
}

@(private, require_results)
marshal_inline_map :: proc(m: ^Marshal_Ctx, v: any, tmi: ^runtime.Type_Info_Map) -> Marshal_Error {
	entries := make([dynamic]Map_KV, 0, (^mem.Raw_Map)(v.data).len, m.alloc)
	defer delete(entries)
	if err := collect_map_entries(m, (^mem.Raw_Map)(v.data), tmi, &entries); err != .None {
		return err
	}
	strings.write_byte(m.b, '{')
	first := true
	for e in entries {
		ev := any{e.val, tmi.value.id}
		if _, is_null := unwrap_nullable(ev); is_null {
			continue
		}
		if !first {
			strings.write_string(m.b, ", ")
		}
		first = false
		emit_key(m.b, e.key)
		strings.write_string(m.b, " = ")
		if err := marshal_scalar_or_inline(m, ev); err != .None {
			return err
		}
	}
	strings.write_byte(m.b, '}')
	return .None
}

@(private, require_results)
marshal_section :: proc(m: ^Marshal_Ctx, prefix, key: string, v: any) -> Marshal_Error {
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		return .None
	}
	hb, herr := strings.builder_make(m.alloc)
	if herr != nil {
		return .Out_Of_Memory
	}
	defer strings.builder_destroy(&hb)
	if len(prefix) > 0 {
		strings.write_string(&hb, prefix)
		strings.write_byte(&hb, '.')
	}
	emit_key(&hb, key)
	hdr := strings.to_string(hb)

	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		base, count, elem := sequence_raw_view(unwrapped, ti)
		for i in 0 ..< count {
			elem_v := any{rawptr(uintptr(base) + uintptr(i * elem.size)), elem.id}
			ev, enull := unwrap_nullable(elem_v)
			if enull {
				continue
			}
			strings.write_string(m.b, "[[")
			strings.write_string(m.b, hdr)
			strings.write_string(m.b, "]]\n")
			if err := marshal_table_body(m, hdr, ev); err != .None {
				return err
			}
		}
		return .None
	}
	strings.write_byte(m.b, '[')
	strings.write_string(m.b, hdr)
	strings.write_string(m.b, "]\n")
	return marshal_table_body(m, hdr, unwrapped)
}

@(private, require_results)
marshal_table_body :: proc(m: ^Marshal_Ctx, prefix: string, v: any) -> Marshal_Error {
	ti := runtime.type_info_base(type_info_of(v.id))
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct:
		fields := field_cache_get(&m.cache, v.id, "toml")
		for f in fields {
			fv := any{rawptr(uintptr(v.data) + f.offset), f.ti.id}
			if _, is_null := unwrap_nullable(fv); is_null {
				continue
			}
			if (f.omit_empty || m.opts.omit_empty_all) && is_empty_any(fv) {
				continue
			}
			if toml_val_is_section(fv) {
				continue
			}
			emit_key(m.b, f.name)
			strings.write_string(m.b, " = ")
			if err := marshal_scalar_or_inline(m, fv); err != .None {
				return err
			}
			strings.write_byte(m.b, '\n')
		}
		for f in fields {
			fv := any{rawptr(uintptr(v.data) + f.offset), f.ti.id}
			if _, is_null := unwrap_nullable(fv); is_null {
				continue
			}
			if (f.omit_empty || m.opts.omit_empty_all) && is_empty_any(fv) {
				continue
			}
			if !toml_val_is_section(fv) {
				continue
			}
			if err := marshal_section(m, prefix, f.name, fv); err != .None {
				return err
			}
		}
		return .None
	case ^runtime.Type_Info_Map:
		entries := make([dynamic]Map_KV, 0, (^mem.Raw_Map)(v.data).len, m.alloc)
		defer delete(entries)
		if err := collect_map_entries(m, (^mem.Raw_Map)(v.data), var, &entries); err != .None {
			return err
		}
		for e in entries {
			ev := any{e.val, var.value.id}
			if _, is_null := unwrap_nullable(ev); is_null || toml_val_is_section(ev) {
				continue
			}
			emit_key(m.b, e.key)
			strings.write_string(m.b, " = ")
			if err := marshal_scalar_or_inline(m, ev); err != .None {
				return err
			}
			strings.write_byte(m.b, '\n')
		}
		for e in entries {
			ev := any{e.val, var.value.id}
			if _, is_null := unwrap_nullable(ev); is_null || !toml_val_is_section(ev) {
				continue
			}
			if err := marshal_section(m, prefix, e.key, ev); err != .None {
				return err
			}
		}
		return .None
	}
	return .Root_Must_Be_Table
}

// marshal_to_builder serializes a struct or string-keyed map directly into b.
@(require_results)
marshal_to_builder :: proc(b: ^strings.Builder, v: any, opts := MARSHAL_DEFAULT) -> Marshal_Error {
	if b == nil {
		return .Unsupported_Type
	}
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		return .Root_Must_Be_Table
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	if ti.id == typeid_of(Datetime) {
		return .Root_Must_Be_Table
	}
	#partial switch _ in ti.variant {
	case ^runtime.Type_Info_Struct, ^runtime.Type_Info_Map:
	case:
		return .Root_Must_Be_Table
	}
	alloc := b.buf.allocator if b.buf.allocator.procedure != nil else context.allocator
	ctx := Marshal_Ctx{b = b, opts = opts, alloc = alloc}
	field_cache_init(&ctx.cache, alloc)
	defer field_cache_destroy(&ctx.cache)
	return marshal_table_body(&ctx, "", unwrapped)
}

// marshal_string serializes v into a canonical TOML string allocated with allocator.
@(require_results)
marshal_string :: proc(v: any, opts := MARSHAL_DEFAULT, allocator := context.allocator) -> (string, Marshal_Error) {
	b, berr := strings.builder_make(allocator)
	if berr != nil {
		return "", .Out_Of_Memory
	}
	if err := marshal_to_builder(&b, v, opts); err != .None {
		strings.builder_destroy(&b)
		return "", err
	}
	return strings.to_string(b), .None
}

// marshal serializes v into canonical TOML bytes allocated with allocator.
@(require_results)
marshal :: proc(v: any, opts := MARSHAL_DEFAULT, allocator := context.allocator) -> ([]byte, Marshal_Error) {
	s, err := marshal_string(v, opts, allocator)
	return transmute([]byte)s, err
}
