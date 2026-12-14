// Direct-to-buffer Go-style YAML 1.2 Core Schema marshaling from typed Odin
// values without building an intermediate DOM document.
package yaml

import "base:runtime"
import "core:math"
import "core:mem"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"

// Marshal_Options configures YAML marshaling formatting.
Marshal_Options :: struct {
	use_enum_names:   bool,
	sort_maps_by_key: bool,
	omit_empty_all:   bool,
	indent:           int,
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

@(private)
Marshal_Ctx :: struct {
	e:     Emitter,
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
yaml_scalar_needs_quotes :: proc(s: string) -> bool {
	if needs_quoting_ex(s, 0) {
		return true
	}
	if is_blank(s[0]) || is_blank(s[len(s) - 1]) {
		return true
	}
	if s[0] == '+' || s[0] == '.' {
		return true
	}
	if scan_int(s) || scan_float(s) {
		return true
	}
	return false
}

@(private)
emit_yaml_str :: proc(m: ^Marshal_Ctx, s: string) {
	if !yaml_scalar_needs_quotes(s) {
		strings.write_string(&m.e.b, s)
		return
	}
	emit_double_quoted(&m.e, s)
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
val_is_block_container :: proc(m: ^Marshal_Ctx, v: any) -> bool {
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		return false
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct:
		for f in field_cache_get(&m.cache, unwrapped.id, "yaml") {
			fv := any{rawptr(uintptr(unwrapped.data) + f.offset), f.ti.id}
			if !((f.omit_empty || m.opts.omit_empty_all) && is_empty_any(fv)) {
				return true
			}
		}
		return false
	case ^runtime.Type_Info_Map:
		return (^mem.Raw_Map)(unwrapped.data).len > 0
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		_, count, _ := sequence_raw_view(unwrapped, ti)
		return count > 0
	case ^runtime.Type_Info_Bit_Set:
		bits, ok := read_bit_set_bits(unwrapped.data, ti.size)
		return ok && bits != 0
	}
	return false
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
marshal_bit_set :: proc(m: ^Marshal_Ctx, v: any, bti: ^runtime.Type_Info_Bit_Set, size: int, depth: int, inline_first: bool) -> Marshal_Error {
	bits, ok := read_bit_set_bits(v.data, size)
	if !ok {
		return .Unsupported_Type
	}
	if bits == 0 {
		strings.write_string(&m.e.b, "[]")
		return .None
	}
	elem_ti := runtime.type_info_base(bti.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	if inline_first {
		strings.write_byte(&m.e.b, '\n')
	}
	first := true
	if is_enum {
		for ev, idx in eti.values {
			bit := i64(ev) - bti.lower
			if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 {
				continue
			}
			if !first || inline_first {
				if emit_needs_nl(&m.e) {
					strings.write_byte(&m.e.b, '\n')
				}
				emit_indent(&m.e, depth)
			}
			first = false
			strings.write_string(&m.e.b, "- ")
			if m.opts.use_enum_names {
				emit_yaml_str(m, eti.names[idx])
			} else {
				strings.write_i64(&m.e.b, i64(ev))
			}
		}
		return .None
	}
	for bval := bti.lower; bval <= bti.upper; bval += 1 {
		bit := bval - bti.lower
		if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 {
			continue
		}
		if !first || inline_first {
			if emit_needs_nl(&m.e) {
				strings.write_byte(&m.e.b, '\n')
			}
			emit_indent(&m.e, depth)
		}
		first = false
		strings.write_string(&m.e.b, "- ")
		strings.write_i64(&m.e.b, bval)
	}
	return .None
}

@(private, require_results)
marshal_seq :: proc(m: ^Marshal_Ctx, v: any, ti: ^runtime.Type_Info, depth: int, inline_first: bool) -> Marshal_Error {
	base, count, elem := sequence_raw_view(v, ti)
	if count == 0 {
		strings.write_string(&m.e.b, "[]")
		return .None
	}
	for i in 0 ..< count {
		item := any{rawptr(uintptr(base) + uintptr(i * elem.size)), elem.id}
		if i > 0 || inline_first {
			if emit_needs_nl(&m.e) {
				strings.write_byte(&m.e.b, '\n')
			}
			emit_indent(&m.e, depth)
		}
		strings.write_string(&m.e.b, "- ")
		item_is_block := val_is_block_container(m, item)
		unwrapped, is_null := unwrap_nullable(item)
		if !is_null && item_is_block {
			uti := runtime.type_info_base(type_info_of(unwrapped.id))
			_, is_seq := uti.variant.(^runtime.Type_Info_Slice)
			_, is_dyn := uti.variant.(^runtime.Type_Info_Dynamic_Array)
			_, is_arr := uti.variant.(^runtime.Type_Info_Array)
			if is_seq || is_dyn || is_arr {
				strings.write_byte(&m.e.b, '\n')
				emit_indent(&m.e, depth + 1)
				if err := marshal_value(m, item, depth + 1, false); err != .None {
					return err
				}
				continue
			}
		}
		if err := marshal_value(m, item, depth + 1, false); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
marshal_struct :: proc(m: ^Marshal_Ctx, v: any, depth: int, inline_first: bool) -> Marshal_Error {
	fields := field_cache_get(&m.cache, v.id, "yaml")
	first := true
	for f in fields {
		fv := any{rawptr(uintptr(v.data) + f.offset), f.ti.id}
		if (f.omit_empty || m.opts.omit_empty_all) && is_empty_any(fv) {
			continue
		}
		if !first || inline_first {
			if emit_needs_nl(&m.e) {
				strings.write_byte(&m.e.b, '\n')
			}
			emit_indent(&m.e, depth)
		}
		first = false
		emit_yaml_str(m, f.name)
		strings.write_byte(&m.e.b, ':')
		if val_is_block_container(m, fv) {
			strings.write_byte(&m.e.b, '\n')
			emit_indent(&m.e, depth + 1)
			if err := marshal_value(m, fv, depth + 1, false); err != .None {
				return err
			}
		} else {
			strings.write_byte(&m.e.b, ' ')
			if err := marshal_value(m, fv, depth + 1, true); err != .None {
				return err
			}
		}
	}
	if first {
		strings.write_string(&m.e.b, "{}")
	}
	return .None
}

@(private, require_results)
marshal_map :: proc(m: ^Marshal_Ctx, v: any, tmi: ^runtime.Type_Info_Map, depth: int, inline_first: bool) -> Marshal_Error {
	entries := make([dynamic]Map_KV, 0, (^mem.Raw_Map)(v.data).len, m.alloc)
	defer delete(entries)
	if err := collect_map_entries(m, (^mem.Raw_Map)(v.data), tmi, &entries); err != .None {
		return err
	}
	if len(entries) == 0 {
		strings.write_string(&m.e.b, "{}")
		return .None
	}
	for e, i in entries {
		ev := any{e.val, tmi.value.id}
		if i > 0 || inline_first {
			if emit_needs_nl(&m.e) {
				strings.write_byte(&m.e.b, '\n')
			}
			emit_indent(&m.e, depth)
		}
		emit_yaml_str(m, e.key)
		strings.write_byte(&m.e.b, ':')
		if val_is_block_container(m, ev) {
			strings.write_byte(&m.e.b, '\n')
			emit_indent(&m.e, depth + 1)
			if err := marshal_value(m, ev, depth + 1, false); err != .None {
				return err
			}
		} else {
			strings.write_byte(&m.e.b, ' ')
			if err := marshal_value(m, ev, depth + 1, true); err != .None {
				return err
			}
		}
	}
	return .None
}

@(private, require_results)
marshal_scalar :: proc(m: ^Marshal_Ctx, unwrapped: any, ti: ^runtime.Type_Info) -> Marshal_Error {
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_String:
		s := string((^cstring)(unwrapped.data)^) if var.is_cstring else (^string)(unwrapped.data)^
		emit_yaml_str(m, s)
	case ^runtime.Type_Info_Boolean:
		strings.write_string(&m.e.b, "true" if (^bool)(unwrapped.data)^ else "false")
	case ^runtime.Type_Info_Integer:
		iv, uv, signed, ok := read_any_int(unwrapped.data, var, ti.size)
		if !ok {
			return .Unsupported_Type
		}
		if signed {
			strings.write_i64(&m.e.b, iv)
		} else {
			strings.write_u64(&m.e.b, uv)
		}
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
			strings.write_string(&m.e.b, ".nan")
		} else if math.is_inf(fv, 1) {
			strings.write_string(&m.e.b, ".inf")
		} else if math.is_inf(fv, -1) {
			strings.write_string(&m.e.b, "-.inf")
		} else {
			fbuf: [64]u8
			fs, fok := strconv.write_float(fbuf[:], fv, 'g', -1, 64, {})
			strings.write_string(&m.e.b, fs if fok else "0")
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
					emit_yaml_str(m, var.names[idx])
					return .None
				}
			}
		}
		strings.write_i64(&m.e.b, val)
	case:
		return .Unsupported_Type
	}
	return .None
}

@(private, require_results)
marshal_value :: proc(m: ^Marshal_Ctx, v: any, depth: int, inline_first: bool) -> Marshal_Error {
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		strings.write_string(&m.e.b, "null")
		return .None
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct:
		return marshal_struct(m, unwrapped, depth, inline_first)
	case ^runtime.Type_Info_Map:
		return marshal_map(m, unwrapped, var, depth, inline_first)
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		return marshal_seq(m, unwrapped, ti, depth, inline_first)
	case ^runtime.Type_Info_Bit_Set:
		return marshal_bit_set(m, unwrapped, var, ti.size, depth, inline_first)
	}
	return marshal_scalar(m, unwrapped, ti)
}

// marshal_to_builder serializes any typed Odin value directly into b as YAML.
@(require_results)
marshal_to_builder :: proc(b: ^strings.Builder, v: any, opts := MARSHAL_DEFAULT) -> Marshal_Error {
	if b == nil {
		return .Unsupported_Type
	}
	indent := opts.indent if opts.indent > 0 else 2
	alloc := b.buf.allocator if b.buf.allocator.procedure != nil else context.allocator
	ctx := Marshal_Ctx{
		e = Emitter{
			b    = b^,
			opts = Emit_Opts{indent = u8(indent), width = 80},
			alloc = alloc,
		},
		opts  = opts,
		alloc = alloc,
	}
	field_cache_init(&ctx.cache, alloc)
	defer {
		b^ = ctx.e.b
		field_cache_destroy(&ctx.cache)
	}
	if err := marshal_value(&ctx, v, 0, false); err != .None {
		return err
	}
	if strings.builder_len(ctx.e.b) == 0 || ctx.e.b.buf[strings.builder_len(ctx.e.b) - 1] != '\n' {
		strings.write_byte(&ctx.e.b, '\n')
	}
	return .None
}

// marshal_string serializes v into a YAML string allocated with allocator.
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

// marshal serializes v into YAML bytes allocated with allocator.
@(require_results)
marshal :: proc(v: any, opts := MARSHAL_DEFAULT, allocator := context.allocator) -> ([]byte, Marshal_Error) {
	s, err := marshal_string(v, opts, allocator)
	return transmute([]byte)s, err
}
