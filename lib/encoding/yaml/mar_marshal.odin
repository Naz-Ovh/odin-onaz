// Direct-to-buffer Go-style YAML 1.2 Core Schema marshaling from typed Odin
// values without building an intermediate tree, with custom hooks, unions,
// string/integer maps, and multiline literal blocks.
package yaml

import "base:runtime"
import "core:math"
import "core:mem"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "onaz:encoding/codec"

@(private)
Mar_Writer :: struct {
	b:           ^strings.Builder,
	opts:        Marshal_Options,
	indent:      int,
	alloc:       runtime.Allocator,
	cache:       codec.Field_Cache,
	last_tid:    typeid,
	last_fields: []codec.Struct_Field_Meta,
	last_valid:  bool,
}

@(private, require_results)
mar_find_hook :: proc(m: ^Mar_Writer, id: typeid) -> (Custom_Marshaler, bool) {
	if len(m.opts.custom_marshalers) == 0 {
		return nil, false
	}
	idx, ok := codec.find_hook_index(m.opts.custom_marshalers, id)
	if !ok {
		return nil, false
	}
	return m.opts.custom_marshalers[idx].fn, true
}

@(private, require_results)
mar_cached_fields :: proc(m: ^Mar_Writer, tid: typeid) -> []codec.Struct_Field_Meta {
	if m.last_valid && m.last_tid == tid {
		return m.last_fields
	}
	fields := codec.field_cache_get(&m.cache, tid, "yaml")
	m.last_tid = tid
	m.last_fields = fields
	m.last_valid = true
	return fields
}

@(private, require_results)
mar_unwrap_typed :: proc(v: any) -> (inner: any, ti: ^runtime.Type_Info, is_null: bool) {
	if v.data == nil || v.id == nil {
		return {}, nil, true
	}
	cur := v
	for {
		ti_cur := runtime.type_info_base(type_info_of(cur.id))
		#partial switch var in ti_cur.variant {
		case ^runtime.Type_Info_Pointer:
			p := (^rawptr)(cur.data)^
			if p == nil {
				return {}, nil, true
			}
			cur = any{p, var.elem.id}
		case ^runtime.Type_Info_Union:
			vid := reflect.union_variant_typeid(cur)
			if vid == nil {
				return {}, nil, true
			}
			cur = any{cur.data, vid}
		case:
			return cur, ti_cur, false
		}
	}
}

@(private)
mar_write_indent :: proc(m: ^Mar_Writer, spaces: int) {
	if spaces <= 0 {
		return
	}
	spaces_str := "                                                                "
	if spaces <= len(spaces_str) {
		strings.write_string(m.b, spaces_str[:spaces])
		return
	}
	for _ in 0 ..< spaces {
		strings.write_byte(m.b, ' ')
	}
}

@(private, require_results)
mar_looks_yaml11_bool :: proc(s: string) -> bool {
	switch len(s) {
	case 1:
		return ascii_ieq(s, "y") || ascii_ieq(s, "n")
	case 2:
		return ascii_ieq(s, "no") || ascii_ieq(s, "on")
	case 3:
		return ascii_ieq(s, "yes") || ascii_ieq(s, "off")
	}
	return false
}

@(private)
mar_emit_double_quoted :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	pos := 0
	hex := "0123456789ABCDEF"
	for pos < len(s) {
		cp, consumed := utf8_decode(s[pos:])
		if consumed <= 0 || cp == CP_INVALID {
			c := s[pos]
			buf := [4]u8{'\\', 'x', hex[(c >> 4) & 0xF], hex[c & 0xF]}
			strings.write_bytes(b, buf[:])
			pos += 1
			continue
		}
		if !write_escape(b, cp) {
			strings.write_string(b, s[pos:pos + consumed])
		}
		pos += consumed
	}
	strings.write_byte(b, '"')
}

@(private)
mar_emit_block_literal :: proc(m: ^Mar_Writer, s: string, line_indent: int) {
	trailing := 0
	for i := len(s) - 1; i >= 0 && s[i] == '\n'; i -= 1 {
		trailing += 1
	}
	content_indent := line_indent + m.indent
	strings.write_byte(m.b, '|')
	if s[0] == ' ' || s[0] == '\t' || s[0] == '\n' {
		if m.indent >= 1 && m.indent <= 9 {
			strings.write_byte(m.b, u8('0' + m.indent))
		}
	}
	if trailing == 0 {
		strings.write_byte(m.b, '-')
	} else if trailing >= 2 {
		strings.write_byte(m.b, '+')
	}
	strings.write_byte(m.b, '\n')

	body := s[:len(s) - trailing]
	pos := 0
	for pos <= len(body) {
		nl := strings.index_byte(body[pos:], '\n')
		line := body[pos:pos + nl] if nl >= 0 else body[pos:]
		if len(line) > 0 {
			mar_write_indent(m, content_indent)
			strings.write_string(m.b, line)
		}
		if nl < 0 {
			break
		}
		strings.write_byte(m.b, '\n')
		pos += nl + 1
	}
	if trailing >= 2 {
		for _ in 0 ..< (trailing - 1) {
			strings.write_byte(m.b, '\n')
		}
	}
}

@(private)
mar_emit_string_scalar :: proc(m: ^Mar_Writer, s: string, allow_block: bool, line_indent: int) {
	if len(s) == 0 {
		mar_emit_double_quoted(m.b, s)
		return
	}
	first := s[0]
	last := s[len(s) - 1]
	need_quote := false
	if is_blank(first) || is_blank(last) || is_flow(first) || first == '+' || first == '.' {
		need_quote = true
	}
	second := s[1] if len(s) > 1 else u8(0)
	if (first == '-' || first == ':' || first == '?') && is_blankz(second) {
		need_quote = true
	}
	if len(s) >= 3 && (s[:3] == "---" || s[:3] == "...") {
		need_quote = true
	}
	switch first {
	case '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`':
		need_quote = true
	}
	if last == ':' {
		need_quote = true
	}
	has_nl := false
	has_non_nl := false
	bad_ctrl := false
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '\n' {
			has_nl = true
			need_quote = true
			continue
		}
		if c == '\r' || c == 0x7F || (c < 0x20 && c != '\t') {
			bad_ctrl = true
			need_quote = true
			has_non_nl = true
			continue
		}
		has_non_nl = true
		if c == '#' && i > 0 && is_white(s[i - 1]) {
			need_quote = true
		}
		if c == ':' && i + 1 < len(s) && is_white(s[i + 1]) {
			need_quote = true
		}
	}
	if allow_block && has_nl && has_non_nl && !bad_ctrl {
		mar_emit_block_literal(m, s, line_indent)
		return
	}
	if !need_quote && (resolve_plain_scalar(s) != .String || mar_looks_yaml11_bool(s)) {
		need_quote = true
	}
	if need_quote {
		mar_emit_double_quoted(m.b, s)
		return
	}
	strings.write_string(m.b, s)
}

@(private, require_results)
mar_struct_has_entries :: proc(m: ^Mar_Writer, v: any, fields: []codec.Struct_Field_Meta) -> bool {
	for f in fields {
		fv := any{rawptr(uintptr(v.data) + f.offset), f.ti.id}
		if len(m.opts.custom_marshalers) > 0 {
			if _, has_hook := mar_find_hook(m, fv.id); has_hook {
				return true
			}
		}
		if !((f.omit_empty || m.opts.omit_empty_all) && codec.is_empty_any(fv)) {
			return true
		}
	}
	return false
}

@(private, require_results)
mar_emit_scalar_value :: proc(m: ^Mar_Writer, unwrapped: any, ti: ^runtime.Type_Info, line_indent: int) -> Marshal_Error {
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_String:
		s := string((^cstring)(unwrapped.data)^) if var.is_cstring else (^string)(unwrapped.data)^
		mar_emit_string_scalar(m, s, true, line_indent)
	case ^runtime.Type_Info_Boolean:
		strings.write_string(m.b, "true" if (^bool)(unwrapped.data)^ else "false")
	case ^runtime.Type_Info_Integer:
		iv, uv, signed, ok := codec.read_any_int(unwrapped.data, var, ti.size)
		if !ok {
			return .Unsupported_Type
		}
		if signed {
			strings.write_i64(m.b, iv)
		} else {
			strings.write_u64(m.b, uv)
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
			strings.write_string(m.b, ".nan")
		} else if math.is_inf(fv, 1) {
			strings.write_string(m.b, ".inf")
		} else if math.is_inf(fv, -1) {
			strings.write_string(m.b, "-.inf")
		} else {
			fbuf: [64]u8
			fs, fok := strconv.write_float(fbuf[:], fv, 'g', -1, 64, {})
			strings.write_string(m.b, fs if fok else "0")
		}
	case ^runtime.Type_Info_Enum:
		bti := runtime.type_info_base(var.base)
		biti, bok := bti.variant.(^runtime.Type_Info_Integer)
		if !bok {
			return .Unsupported_Type
		}
		iv, uv, signed, ok := codec.read_any_int(unwrapped.data, biti, bti.size)
		if !ok || (!signed && uv > u64(max(i64))) {
			return .Unsupported_Type
		}
		val := iv if signed else i64(uv)
		if m.opts.use_enum_names {
			for ev, idx in var.values {
				if i64(ev) == val {
					mar_emit_string_scalar(m, var.names[idx], false, line_indent)
					return .None
				}
			}
		}
		strings.write_i64(m.b, val)
	case:
		return .Unsupported_Type
	}
	return .None
}

@(private, require_results)
mar_emit_after_colon :: proc(m: ^Mar_Writer, v: any, line_indent: int) -> Marshal_Error {
	if len(m.opts.custom_marshalers) > 0 {
		if custom_fn, ok := mar_find_hook(m, v.id); ok {
			strings.write_byte(m.b, ' ')
			return custom_fn(m.b, v, &m.opts)
		}
	}
	unwrapped, ti, is_null := mar_unwrap_typed(v)
	if is_null {
		strings.write_string(m.b, " null")
		return .None
	}
	if unwrapped.id != v.id && len(m.opts.custom_marshalers) > 0 {
		if custom_fn, ok := mar_find_hook(m, unwrapped.id); ok {
			strings.write_byte(m.b, ' ')
			return custom_fn(m.b, unwrapped, &m.opts)
		}
	}
	child_indent := line_indent + m.indent
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct:
		fields := mar_cached_fields(m, unwrapped.id)
		if mar_struct_has_entries(m, unwrapped, fields) {
			strings.write_string(m.b, "\n")
			mar_write_indent(m, child_indent)
			return mar_emit_struct_entries_with(m, unwrapped, fields, child_indent)
		}
		strings.write_string(m.b, " {}")
		return .None
	case ^runtime.Type_Info_Map:
		raw := (^mem.Raw_Map)(unwrapped.data)
		if raw.len > 0 {
			strings.write_string(m.b, "\n")
			mar_write_indent(m, child_indent)
			return mar_emit_map_entries(m, raw, var, child_indent)
		}
		strings.write_string(m.b, " {}")
		return .None
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		_, count, _ := codec.sequence_raw_view(unwrapped, ti)
		if count > 0 {
			strings.write_string(m.b, "\n")
			mar_write_indent(m, child_indent)
			return mar_emit_seq_entries(m, unwrapped, ti, child_indent)
		}
		strings.write_string(m.b, " []")
		return .None
	case ^runtime.Type_Info_Bit_Set:
		bits, ok := codec.read_bit_set_bits(unwrapped.data, ti.size)
		if !ok {
			return .Unsupported_Type
		}
		if bits != 0 {
			strings.write_string(m.b, "\n")
			mar_write_indent(m, child_indent)
			return mar_emit_bitset_entries(m, unwrapped, var, ti.size, child_indent)
		}
		strings.write_string(m.b, " []")
		return .None
	case:
		strings.write_byte(m.b, ' ')
		return mar_emit_scalar_value(m, unwrapped, ti, line_indent)
	}
}

@(private, require_results)
mar_emit_struct_entries_with :: proc(
	m: ^Mar_Writer,
	v: any,
	fields: []codec.Struct_Field_Meta,
	line_indent: int,
) -> Marshal_Error {
	first := true
	for f in fields {
		fv := any{rawptr(uintptr(v.data) + f.offset), f.ti.id}
		has_hook := false
		if len(m.opts.custom_marshalers) > 0 {
			_, has_hook = mar_find_hook(m, fv.id)
		}
		if !has_hook {
			if (f.omit_empty || m.opts.omit_empty_all) && codec.is_empty_any(fv) {
				continue
			}
		}
		if !first {
			strings.write_byte(m.b, '\n')
			mar_write_indent(m, line_indent)
		}
		first = false
		mar_emit_string_scalar(m, f.name, false, line_indent)
		strings.write_byte(m.b, ':')
		if err := mar_emit_after_colon(m, fv, line_indent); err != .None {
			return err
		}
	}
	if first {
		strings.write_string(m.b, "{}")
	}
	return .None
}

@(private, require_results)
mar_emit_struct_entries :: proc(m: ^Mar_Writer, v: any, line_indent: int) -> Marshal_Error {
	fields := mar_cached_fields(m, v.id)
	return mar_emit_struct_entries_with(m, v, fields, line_indent)
}

@(private, require_results)
mar_emit_map_entries :: proc(
	m: ^Mar_Writer,
	raw_map: ^mem.Raw_Map,
	tmi: ^runtime.Type_Info_Map,
	line_indent: int,
) -> Marshal_Error {
	entries := make([dynamic]codec.Map_KV, 0, raw_map.len, m.alloc)
	defer delete(entries)
	if codec.collect_map_entries(raw_map, tmi, m.opts.sort_maps_by_key, &entries) != .None {
		return .Invalid_Key
	}
	if len(entries) == 0 {
		strings.write_string(m.b, "{}")
		return .None
	}
	for &e, i in entries {
		if i > 0 {
			strings.write_byte(m.b, '\n')
			mar_write_indent(m, line_indent)
		}
		ev := any{e.val, tmi.value.id}
		mar_emit_string_scalar(m, codec.map_kv_key_str(&e), false, line_indent)
		strings.write_byte(m.b, ':')
		if err := mar_emit_after_colon(m, ev, line_indent); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
mar_emit_bitset_entries :: proc(
	m: ^Mar_Writer,
	v: any,
	bti: ^runtime.Type_Info_Bit_Set,
	size: int,
	line_indent: int,
) -> Marshal_Error {
	bits, ok := codec.read_bit_set_bits(v.data, size)
	if !ok {
		return .Unsupported_Type
	}
	if bits == 0 {
		strings.write_string(m.b, "[]")
		return .None
	}
	elem_ti := runtime.type_info_base(bti.elem)
	eti, is_enum := elem_ti.variant.(^runtime.Type_Info_Enum)
	first := true
	if is_enum {
		for ev, idx in eti.values {
			bit := i64(ev) - bti.lower
			if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 {
				continue
			}
			if !first {
				strings.write_byte(m.b, '\n')
				mar_write_indent(m, line_indent)
			}
			first = false
			strings.write_string(m.b, "- ")
			if m.opts.use_enum_names {
				mar_emit_string_scalar(m, eti.names[idx], false, line_indent)
			} else {
				strings.write_i64(m.b, i64(ev))
			}
		}
		return .None
	}
	for bval := bti.lower; bval <= bti.upper; bval += 1 {
		bit := bval - bti.lower
		if bit < 0 || bit >= 128 || (bits & (u128(1) << u128(bit))) == 0 {
			continue
		}
		if !first {
			strings.write_byte(m.b, '\n')
			mar_write_indent(m, line_indent)
		}
		first = false
		strings.write_string(m.b, "- ")
		strings.write_i64(m.b, bval)
	}
	return .None
}

@(private, require_results)
mar_emit_seq_item :: proc(m: ^Mar_Writer, v: any, line_indent: int) -> Marshal_Error {
	if len(m.opts.custom_marshalers) > 0 {
		if custom_fn, ok := mar_find_hook(m, v.id); ok {
			strings.write_byte(m.b, ' ')
			return custom_fn(m.b, v, &m.opts)
		}
	}
	unwrapped, ti, is_null := mar_unwrap_typed(v)
	if is_null {
		strings.write_string(m.b, " null")
		return .None
	}
	if unwrapped.id != v.id && len(m.opts.custom_marshalers) > 0 {
		if custom_fn, ok := mar_find_hook(m, unwrapped.id); ok {
			strings.write_byte(m.b, ' ')
			return custom_fn(m.b, unwrapped, &m.opts)
		}
	}
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct:
		fields := mar_cached_fields(m, unwrapped.id)
		if mar_struct_has_entries(m, unwrapped, fields) {
			strings.write_byte(m.b, ' ')
			return mar_emit_struct_entries_with(m, unwrapped, fields, line_indent + 2)
		}
		strings.write_string(m.b, " {}")
		return .None
	case ^runtime.Type_Info_Map:
		raw := (^mem.Raw_Map)(unwrapped.data)
		if raw.len > 0 {
			strings.write_byte(m.b, ' ')
			return mar_emit_map_entries(m, raw, var, line_indent + 2)
		}
		strings.write_string(m.b, " {}")
		return .None
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		_, count, _ := codec.sequence_raw_view(unwrapped, ti)
		if count > 0 {
			strings.write_byte(m.b, '\n')
			mar_write_indent(m, line_indent + m.indent)
			return mar_emit_seq_entries(m, unwrapped, ti, line_indent + m.indent)
		}
		strings.write_string(m.b, " []")
		return .None
	case ^runtime.Type_Info_Bit_Set:
		bits, ok := codec.read_bit_set_bits(unwrapped.data, ti.size)
		if !ok {
			return .Unsupported_Type
		}
		if bits != 0 {
			strings.write_byte(m.b, '\n')
			mar_write_indent(m, line_indent + m.indent)
			return mar_emit_bitset_entries(m, unwrapped, var, ti.size, line_indent + m.indent)
		}
		strings.write_string(m.b, " []")
		return .None
	case:
		strings.write_byte(m.b, ' ')
		return mar_emit_scalar_value(m, unwrapped, ti, line_indent)
	}
}

@(private, require_results)
mar_emit_seq_entries :: proc(m: ^Mar_Writer, v: any, ti: ^runtime.Type_Info, line_indent: int) -> Marshal_Error {
	base, count, elem := codec.sequence_raw_view(v, ti)
	if count == 0 {
		strings.write_string(m.b, "[]")
		return .None
	}
	for i in 0 ..< count {
		if i > 0 {
			strings.write_byte(m.b, '\n')
			mar_write_indent(m, line_indent)
		}
		strings.write_byte(m.b, '-')
		item := any{rawptr(uintptr(base) + uintptr(i * elem.size)), elem.id}
		if err := mar_emit_seq_item(m, item, line_indent); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
mar_emit_root :: proc(m: ^Mar_Writer, v: any) -> Marshal_Error {
	if len(m.opts.custom_marshalers) > 0 {
		if custom_fn, ok := mar_find_hook(m, v.id); ok {
			return custom_fn(m.b, v, &m.opts)
		}
	}
	unwrapped, ti, is_null := mar_unwrap_typed(v)
	if is_null {
		strings.write_string(m.b, "null")
		return .None
	}
	if unwrapped.id != v.id && len(m.opts.custom_marshalers) > 0 {
		if custom_fn, ok := mar_find_hook(m, unwrapped.id); ok {
			return custom_fn(m.b, unwrapped, &m.opts)
		}
	}
	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Struct:
		fields := mar_cached_fields(m, unwrapped.id)
		if mar_struct_has_entries(m, unwrapped, fields) {
			return mar_emit_struct_entries_with(m, unwrapped, fields, 0)
		}
		strings.write_string(m.b, "{}")
		return .None
	case ^runtime.Type_Info_Map:
		raw := (^mem.Raw_Map)(unwrapped.data)
		if raw.len > 0 {
			return mar_emit_map_entries(m, raw, var, 0)
		}
		strings.write_string(m.b, "{}")
		return .None
	case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Array:
		_, count, _ := codec.sequence_raw_view(unwrapped, ti)
		if count > 0 {
			return mar_emit_seq_entries(m, unwrapped, ti, 0)
		}
		strings.write_string(m.b, "[]")
		return .None
	case ^runtime.Type_Info_Bit_Set:
		bits, ok := codec.read_bit_set_bits(unwrapped.data, ti.size)
		if !ok {
			return .Unsupported_Type
		}
		if bits != 0 {
			return mar_emit_bitset_entries(m, unwrapped, var, ti.size, 0)
		}
		strings.write_string(m.b, "[]")
		return .None
	case:
		return mar_emit_scalar_value(m, unwrapped, ti, 0)
	}
}

// marshal_to_builder serializes any typed Odin value directly into b as YAML.
@(require_results)
marshal_to_builder :: proc(b: ^strings.Builder, v: any, opts := MARSHAL_DEFAULT) -> Marshal_Error {
	if b == nil {
		return .Unsupported_Type
	}
	width := opts.indent
	if width <= 0 {
		width = 2
	} else if width > 9 {
		width = 9
	}
	alloc := b.buf.allocator if b.buf.allocator.procedure != nil else context.allocator
	m := Mar_Writer{
		b      = b,
		opts   = opts,
		indent = width,
		alloc  = alloc,
	}
	codec.field_cache_init(&m.cache, alloc)
	defer codec.field_cache_destroy(&m.cache)
	if err := mar_emit_root(&m, v); err != .None {
		return err
	}
	strings.write_byte(b, '\n')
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
