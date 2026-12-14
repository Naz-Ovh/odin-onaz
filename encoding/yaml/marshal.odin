// Direct-to-buffer Go-style YAML 1.2 Core Schema marshaling from typed Odin
// values without an intermediate DOM document, supporting custom hooks,
// multi-variant unions, string/integer maps, and readable literal blocks.
package yaml

import "base:runtime"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"

@(private)
Marshal_Ctx :: struct {
	e:     Emitter,
	opts:  Marshal_Options,
	cache: Field_Cache,
	alloc: runtime.Allocator,
}

@(private, require_results)
find_custom_marshaler :: proc(m: ^Marshal_Ctx, id: typeid) -> (Custom_Marshaler, bool) {
	for entry in m.opts.custom_marshalers {
		if entry.id == id && entry.fn != nil {
			return entry.fn, true
		}
	}
	return nil, false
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
	return resolve_plain_scalar(s) != .String
}

@(private, require_results)
can_emit_block_literal :: proc(s: string) -> bool {
	has_nl := false
	has_non_nl := false
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '\n' {
			has_nl = true
			continue
		}
		if c == '\r' || c == 0x7F || (c < 0x20 && c != '\t') {
			return false
		}
		has_non_nl = true
	}
	return has_nl && has_non_nl
}

@(private)
emit_yaml_block_literal :: proc(m: ^Marshal_Ctx, s: string, depth: int) {
	trailing := 0
	for i := len(s) - 1; i >= 0 && s[i] == '\n'; i -= 1 {
		trailing += 1
	}
	content_depth := depth if depth > 0 else 1
	strings.write_byte(&m.e.b, '|')
	if s[0] == ' ' || s[0] == '\t' || s[0] == '\n' {
		ind := content_depth * int(m.e.opts.indent) if depth == 0 else int(m.e.opts.indent)
		if ind >= 1 && ind <= 9 {
			strings.write_byte(&m.e.b, u8('0' + ind))
		}
	}
	if trailing == 0 {
		strings.write_byte(&m.e.b, '-')
	} else if trailing >= 2 {
		strings.write_byte(&m.e.b, '+')
	}
	strings.write_byte(&m.e.b, '\n')

	body := s[:len(s) - trailing]
	pos := 0
	for pos <= len(body) {
		nl := strings.index_byte(body[pos:], '\n')
		line := body[pos : pos + nl] if nl >= 0 else body[pos:]
		if len(line) > 0 {
			emit_indent(&m.e, content_depth)
			strings.write_string(&m.e.b, line)
		}
		if nl < 0 {
			break
		}
		strings.write_byte(&m.e.b, '\n')
		pos += nl + 1
	}
	if trailing >= 2 {
		for _ in 0 ..< (trailing - 1) {
			strings.write_byte(&m.e.b, '\n')
		}
	}
}

@(private)
emit_yaml_key_or_scalar :: proc(m: ^Marshal_Ctx, s: string, allow_block: bool, depth: int) {
	if allow_block && can_emit_block_literal(s) {
		emit_yaml_block_literal(m, s, depth)
		return
	}
	if !yaml_scalar_needs_quotes(s) {
		strings.write_string(&m.e.b, s)
		return
	}
	emit_double_quoted(&m.e, s)
}

@(private, require_results)
val_is_block_container :: proc(m: ^Marshal_Ctx, v: any) -> bool {
	if _, has_hook := find_custom_marshaler(m, v.id); has_hook {
		return false
	}
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		return false
	}
	if _, has_hook := find_custom_marshaler(m, unwrapped.id); has_hook {
		return false
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct:
		for f in field_cache_get(&m.cache, unwrapped.id, "yaml") {
			fv := any{rawptr(uintptr(unwrapped.data) + f.offset), f.ti.id}
			if _, has_fh := find_custom_marshaler(m, fv.id); has_fh {
				return true
			}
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

@(private, require_results)
marshal_bit_set :: proc(m: ^Marshal_Ctx, v: any, bti: ^runtime.Type_Info_Bit_Set, size, depth: int, inline_first: bool) -> Marshal_Error {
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
				strings.write_byte(&m.e.b, '\n')
				emit_indent(&m.e, depth)
			}
			first = false
			strings.write_string(&m.e.b, "- ")
			if m.opts.use_enum_names {
				emit_yaml_key_or_scalar(m, eti.names[idx], false, depth)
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
			strings.write_byte(&m.e.b, '\n')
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
			strings.write_byte(&m.e.b, '\n')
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
		if _, has_hook := find_custom_marshaler(m, fv.id); !has_hook {
			if (f.omit_empty || m.opts.omit_empty_all) && is_empty_any(fv) {
				continue
			}
		}
		if !first || inline_first {
			strings.write_byte(&m.e.b, '\n')
			emit_indent(&m.e, depth)
		}
		first = false
		emit_yaml_key_or_scalar(m, f.name, false, depth)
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
	if err := collect_map_entries((^mem.Raw_Map)(v.data), tmi, m.opts.sort_maps_by_key, &entries); err != .None {
		return err
	}
	if len(entries) == 0 {
		strings.write_string(&m.e.b, "{}")
		return .None
	}
	for &e, i in entries {
		ev := any{e.val, tmi.value.id}
		if i > 0 || inline_first {
			strings.write_byte(&m.e.b, '\n')
			emit_indent(&m.e, depth)
		}
		emit_yaml_key_or_scalar(m, map_kv_key_str(&e), false, depth)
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
marshal_scalar :: proc(m: ^Marshal_Ctx, unwrapped: any, ti: ^runtime.Type_Info, depth: int) -> Marshal_Error {
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_String:
		s := string((^cstring)(unwrapped.data)^) if var.is_cstring else (^string)(unwrapped.data)^
		emit_yaml_key_or_scalar(m, s, true, depth)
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
					emit_yaml_key_or_scalar(m, var.names[idx], false, depth)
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
	if custom_fn, ok := find_custom_marshaler(m, v.id); ok {
		return custom_fn(&m.e.b, v, &m.opts)
	}
	unwrapped, is_null := unwrap_nullable(v)
	if is_null {
		strings.write_string(&m.e.b, "null")
		return .None
	}
	if unwrapped.id != v.id {
		if custom_fn, ok := find_custom_marshaler(m, unwrapped.id); ok {
			return custom_fn(&m.e.b, unwrapped, &m.opts)
		}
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
	return marshal_scalar(m, unwrapped, ti, depth)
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
			b     = b^,
			opts  = Emit_Opts{indent = u8(indent), width = 80},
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
	strings.write_byte(&ctx.e.b, '\n')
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
