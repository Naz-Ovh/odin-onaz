// Canonical TOML 1.1 emitter, toml-test typed JSON emitter, and natural JSON
// emitter, ported from teptris (MIT License) with core:strconv float output.
package toml

import "base:runtime"
import "core:math"
import "core:strconv"
import "core:strings"

@(private)
Emit_Alloc_State :: struct {
	backing: runtime.Allocator,
	failed:  bool,
}

@(private)
emit_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Emit_Alloc_State)(allocator_data)
	data, err := st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	if err != nil {
		st.failed = true
	}
	return data, err
}

@(private)
emit_hex_escape :: proc(b: ^strings.Builder, c: u8) {
	hex := "0123456789ABCDEF"
	seq := [6]u8{'\\', 'u', '0', '0', hex[(c >> 4) & 0xF], hex[c & 0xF]}
	strings.write_bytes(b, seq[:])
}

@(private)
put_digits2 :: proc(b: ^strings.Builder, v: u32) {
	strings.write_byte(b, u8('0' + (v / 10) % 10))
	strings.write_byte(b, u8('0' + v % 10))
}

@(private)
put_digits4 :: proc(b: ^strings.Builder, v: u32) {
	put_digits2(b, v / 100)
	put_digits2(b, v % 100)
}

@(private)
emit_dt :: proc(b: ^strings.Builder, dt: Datetime, kind: Kind) {
	if kind != .Time_Local {
		put_digits4(b, u32(dt.year))
		strings.write_byte(b, '-')
		put_digits2(b, u32(dt.month))
		strings.write_byte(b, '-')
		put_digits2(b, u32(dt.day))
		if kind != .Date_Local {
			strings.write_byte(b, 'T')
		}
	}
	if kind != .Date_Local {
		put_digits2(b, u32(dt.hour))
		strings.write_byte(b, ':')
		put_digits2(b, u32(dt.minute))
		strings.write_byte(b, ':')
		put_digits2(b, u32(dt.second))
	}
	if dt.nanosecond != 0 && kind != .Date_Local {
		strings.write_byte(b, '.')
		frac: [9]u8
		v := dt.nanosecond
		for i := 8; i >= 0; i -= 1 {
			frac[i] = u8('0' + v % 10)
			v /= 10
		}
		last := 9
		for last > 1 && frac[last - 1] == '0' {
			last -= 1
		}
		strings.write_bytes(b, frac[:last])
	}
	if kind == .Datetime_Offset {
		off := dt.offset_seconds
		if off == 0 {
			strings.write_byte(b, 'Z')
		} else {
			a := -off if off < 0 else off
			strings.write_byte(b, '-' if off < 0 else '+')
			put_digits2(b, u32(a / 3600))
			strings.write_byte(b, ':')
			put_digits2(b, u32((a % 3600) / 60))
		}
	}
}

@(private)
emit_float :: proc(b: ^strings.Builder, f: f64) {
	if math.is_nan(f) {
		strings.write_string(b, "nan")
		return
	}
	if math.is_inf(f, 1) {
		strings.write_string(b, "inf")
		return
	}
	if math.is_inf(f, -1) {
		strings.write_string(b, "-inf")
		return
	}
	buf: [64]u8
	s, ok := strconv.write_float(buf[:], f, 'g', -1, 64, {})
	if !ok {
		strings.write_string(b, "0.0")
		return
	}
	strings.write_string(b, s)
	has_dot_or_exp := false
	for i in 0 ..< len(s) {
		if s[i] == '.' || s[i] == 'e' || s[i] == 'E' {
			has_dot_or_exp = true
			break
		}
	}
	if !has_dot_or_exp {
		strings.write_string(b, ".0")
	}
}

@(private)
can_emit_literal :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '\'' || (c < 0x20 && c != '\t') || c == 0x7F {
			return false
		}
	}
	return true
}

@(private)
emit_basic_bytes :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	i := 0
	for i < len(s) {
		start := i
		for i < len(s) {
			c := s[i]
			if c == '"' || c == '\\' || c < 0x20 || c == 0x7F {
				break
			}
			i += 1
		}
		if i > start {
			strings.write_string(b, s[start:i])
		}
		if i >= len(s) {
			break
		}
		c := s[i]
		i += 1
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\b':
			strings.write_string(b, "\\b")
		case '\t':
			strings.write_string(b, "\\t")
		case '\n':
			strings.write_string(b, "\\n")
		case '\f':
			strings.write_string(b, "\\f")
		case '\r':
			strings.write_string(b, "\\r")
		case:
			emit_hex_escape(b, c)
		}
	}
	strings.write_byte(b, '"')
}

@(private)
emit_toml_string :: proc(b: ^strings.Builder, s: string) {
	if can_emit_literal(s) {
		strings.write_byte(b, '\'')
		strings.write_string(b, s)
		strings.write_byte(b, '\'')
		return
	}
	emit_basic_bytes(b, s)
}

@(private)
emit_key :: proc(b: ^strings.Builder, key: string) {
	bare := len(key) > 0
	for i in 0 ..< len(key) {
		if !is_barekey(key[i]) {
			bare = false
			break
		}
	}
	if bare {
		strings.write_string(b, key)
		return
	}
	emit_toml_string(b, key)
}

@(private)
emit_value :: proc(b: ^strings.Builder, n: ^Node) {
	switch n.kind {
	case .String:
		emit_toml_string(b, n.str)
	case .Integer:
		strings.write_i64(b, n.i)
	case .Float:
		emit_float(b, n.f)
	case .Boolean:
		strings.write_string(b, "true" if n.b else "false")
	case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
		emit_dt(b, n.dt, n.kind)
	case .Array:
		strings.write_byte(b, '[')
		for i in 0 ..< n.array_len {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			emit_value(b, n.items[i])
		}
		strings.write_byte(b, ']')
	case .Table:
		strings.write_byte(b, '{')
		for i in 0 ..< n.table_len {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			e := n.entries[i]
			emit_key(b, e.key)
			strings.write_string(b, " = ")
			emit_value(b, e.value)
		}
		strings.write_byte(b, '}')
	}
}

@(private, require_results)
is_section_node :: proc(v: ^Node) -> bool {
	if v.kind == .Table {
		return !(.Inline in v.flags)
	}
	if v.kind == .Array {
		return (.Aot in v.flags) && v.array_len > 0
	}
	return false
}

@(private)
emit_section :: proc(b: ^strings.Builder, prefix, key: string, n: ^Node, alloc: runtime.Allocator, failed: ^bool) {
	if failed^ {
		return
	}
	hb, herr := strings.builder_make(alloc)
	if herr != nil {
		failed^ = true
		return
	}
	defer strings.builder_destroy(&hb)
	if len(prefix) > 0 {
		strings.write_string(&hb, prefix)
		strings.write_byte(&hb, '.')
	}
	emit_key(&hb, key)
	if failed^ {
		return
	}
	hdr := strings.to_string(hb)

	if n.kind == .Array {
		for i in 0 ..< n.array_len {
			if failed^ {
				return
			}
			strings.write_string(b, "[[")
			strings.write_string(b, hdr)
			strings.write_string(b, "]]\n")
			emit_table_children(b, hdr, n.items[i], alloc, failed)
		}
		return
	}
	strings.write_byte(b, '[')
	strings.write_string(b, hdr)
	strings.write_string(b, "]\n")
	emit_table_children(b, hdr, n, alloc, failed)
}

@(private)
emit_table_children :: proc(b: ^strings.Builder, prefix: string, t: ^Node, alloc: runtime.Allocator, failed: ^bool) {
	for i in 0 ..< t.table_len {
		if failed^ {
			return
		}
		e := t.entries[i]
		if !is_section_node(e.value) {
			emit_key(b, e.key)
			strings.write_string(b, " = ")
			emit_value(b, e.value)
			strings.write_byte(b, '\n')
		}
	}
	for i in 0 ..< t.table_len {
		if failed^ {
			return
		}
		e := t.entries[i]
		if is_section_node(e.value) {
			emit_section(b, prefix, e.key, e.value, alloc, failed)
		}
	}
}

// emit renders doc as canonical TOML text allocated with allocator.
@(require_results)
emit :: proc(doc: ^Document, allocator := context.allocator) -> (string, Status) {
	if doc == nil || doc.root == nil || doc.err.status != .Ok {
		return "", .Err_Arg
	}
	alloc_state := Emit_Alloc_State{backing = allocator}
	tracked := runtime.Allocator{procedure = emit_alloc_proc, data = &alloc_state}
	b, berr := strings.builder_make(tracked)
	if berr != nil {
		return "", .Err_Alloc
	}
	emit_table_children(&b, "", doc.root, tracked, &alloc_state.failed)
	if alloc_state.failed {
		strings.builder_destroy(&b)
		return "", .Err_Alloc
	}
	return strings.to_string(b), .Ok
}

@(private)
emit_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	i := 0
	for i < len(s) {
		start := i
		for i < len(s) {
			c := s[i]
			if c == '"' || c == '\\' || c < 0x20 {
				break
			}
			i += 1
		}
		if i > start {
			strings.write_string(b, s[start:i])
		}
		if i >= len(s) {
			break
		}
		c := s[i]
		i += 1
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\b':
			strings.write_string(b, "\\b")
		case '\t':
			strings.write_string(b, "\\t")
		case '\n':
			strings.write_string(b, "\\n")
		case '\f':
			strings.write_string(b, "\\f")
		case '\r':
			strings.write_string(b, "\\r")
		case:
			emit_hex_escape(b, c)
		}
	}
	strings.write_byte(b, '"')
}

@(private, require_results)
json_type_name :: proc(k: Kind) -> string {
	switch k {
	case .String:
		return "string"
	case .Integer:
		return "integer"
	case .Float:
		return "float"
	case .Boolean:
		return "bool"
	case .Datetime_Offset:
		return "datetime"
	case .Datetime_Local:
		return "datetime-local"
	case .Date_Local:
		return "date-local"
	case .Time_Local:
		return "time-local"
	case .Array, .Table:
		return ""
	}
	return ""
}

@(private)
emit_json_tagged_value :: proc(b: ^strings.Builder, n: ^Node) {
	switch n.kind {
	case .Table:
		strings.write_byte(b, '{')
		for i in 0 ..< n.table_len {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			e := n.entries[i]
			emit_json_string(b, e.key)
			strings.write_byte(b, ':')
			emit_json_tagged_value(b, e.value)
		}
		strings.write_byte(b, '}')
	case .Array:
		strings.write_byte(b, '[')
		for i in 0 ..< n.array_len {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			emit_json_tagged_value(b, n.items[i])
		}
		strings.write_byte(b, ']')
	case .String:
		strings.write_string(b, `{"type":"string","value":`)
		emit_json_string(b, n.str)
		strings.write_byte(b, '}')
	case .Integer:
		strings.write_string(b, `{"type":"integer","value":"`)
		strings.write_i64(b, n.i)
		strings.write_string(b, `"}`)
	case .Float:
		strings.write_string(b, `{"type":"float","value":"`)
		emit_float(b, n.f)
		strings.write_string(b, `"}`)
	case .Boolean:
		strings.write_string(b, `{"type":"bool","value":"`)
		strings.write_string(b, "true" if n.b else "false")
		strings.write_string(b, `"}`)
	case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
		strings.write_string(b, `{"type":"`)
		strings.write_string(b, json_type_name(n.kind))
		strings.write_string(b, `","value":"`)
		emit_dt(b, n.dt, n.kind)
		strings.write_string(b, `"}`)
	}
}

@(private)
emit_json_nat_value :: proc(b: ^strings.Builder, n: ^Node) {
	switch n.kind {
	case .Table:
		strings.write_byte(b, '{')
		for i in 0 ..< n.table_len {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			e := n.entries[i]
			emit_json_string(b, e.key)
			strings.write_byte(b, ':')
			emit_json_nat_value(b, e.value)
		}
		strings.write_byte(b, '}')
	case .Array:
		strings.write_byte(b, '[')
		for i in 0 ..< n.array_len {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			emit_json_nat_value(b, n.items[i])
		}
		strings.write_byte(b, ']')
	case .String:
		emit_json_string(b, n.str)
	case .Integer:
		strings.write_i64(b, n.i)
	case .Float:
		if math.is_nan(n.f) || math.is_inf(n.f, 0) {
			strings.write_string(b, "null")
		} else {
			emit_float(b, n.f)
		}
	case .Boolean:
		strings.write_string(b, "true" if n.b else "false")
	case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
		strings.write_byte(b, '"')
		emit_dt(b, n.dt, n.kind)
		strings.write_byte(b, '"')
	}
}

// emit_json renders doc in the toml-test tagged JSON dialect.
@(require_results)
emit_json :: proc(doc: ^Document, allocator := context.allocator) -> (string, Status) {
	if doc == nil || doc.root == nil || doc.err.status != .Ok {
		return "", .Err_Arg
	}
	alloc_state := Emit_Alloc_State{backing = allocator}
	tracked := runtime.Allocator{procedure = emit_alloc_proc, data = &alloc_state}
	b, berr := strings.builder_make(tracked)
	if berr != nil {
		return "", .Err_Alloc
	}
	emit_json_tagged_value(&b, doc.root)
	if alloc_state.failed {
		strings.builder_destroy(&b)
		return "", .Err_Alloc
	}
	return strings.to_string(b), .Ok
}

// emit_json_natural renders doc as plain host-shaped JSON (non-finite floats
// become null, datetimes become RFC 3339 strings).
@(require_results)
emit_json_natural :: proc(doc: ^Document, allocator := context.allocator) -> (string, Status) {
	if doc == nil || doc.root == nil || doc.err.status != .Ok {
		return "", .Err_Arg
	}
	alloc_state := Emit_Alloc_State{backing = allocator}
	tracked := runtime.Allocator{procedure = emit_alloc_proc, data = &alloc_state}
	b, berr := strings.builder_make(tracked)
	if berr != nil {
		return "", .Err_Alloc
	}
	emit_json_nat_value(&b, doc.root)
	if alloc_state.failed {
		strings.builder_destroy(&b)
		return "", .Err_Alloc
	}
	return strings.to_string(b), .Ok
}
