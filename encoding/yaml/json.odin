// JSON serialization (to_json / stream_to_json) following YAML 1.2 Core Schema,
// ported from cyaml's cyaml_json.c.
package yaml

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
Json_Emitter :: struct {
	b:           strings.Builder,
	indent:      int,
	doc:         ^Document,
	visited:     [dynamic]^Node,
	alias_nodes: u64,
	alias_limit: u64,
	in_alias:    int,
	failed:      bool,
	alloc:       runtime.Allocator,
}

@(private)
json_write_indent :: proc(e: ^Json_Emitter, depth: int) {
	if e.indent <= 0 {
		return
	}
	for _ in 0 ..< depth * e.indent {
		strings.write_byte(&e.b, ' ')
	}
}

@(private)
json_write_newline :: proc(e: ^Json_Emitter) {
	if e.indent > 0 {
		strings.write_byte(&e.b, '\n')
	}
}

@(private)
json_quoted_string :: proc(e: ^Json_Emitter, s: string) {
	strings.write_byte(&e.b, '"')
	i := 0
	for i < len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(&e.b, `\"`)
			i += 1
			continue
		case '\\':
			strings.write_string(&e.b, `\\`)
			i += 1
			continue
		case '\b':
			strings.write_string(&e.b, `\b`)
			i += 1
			continue
		case '\f':
			strings.write_string(&e.b, `\f`)
			i += 1
			continue
		case '\n':
			strings.write_string(&e.b, `\n`)
			i += 1
			continue
		case '\r':
			strings.write_string(&e.b, `\r`)
			i += 1
			continue
		case '\t':
			strings.write_string(&e.b, `\t`)
			i += 1
			continue
		}
		if c < 0x20 {
			fmt.sbprintf(&e.b, "\\u%04x", c)
			i += 1
			continue
		}
		if is_ascii(c) {
			strings.write_byte(&e.b, c)
			i += 1
			continue
		}
		cp, bytes := utf8_decode(s[i:])
		if bytes <= 0 || cp == CP_INVALID {
			strings.write_string(&e.b, "\xEF\xBF\xBD")
			i += 1
			continue
		}
		strings.write_string(&e.b, s[i : i + bytes])
		i += bytes
	}
	strings.write_byte(&e.b, '"')
}

@(private)
json_write_decimal_int :: proc(e: ^Json_Emitter, s: string) {
	i := 0
	neg := false
	if i < len(s) && (s[i] == '-' || s[i] == '+') {
		neg = s[i] == '-'
		i += 1
	}
	for i + 1 < len(s) && s[i] == '0' {
		i += 1
	}
	digs := s[i:]
	if len(digs) == 0 || digs == "0" {
		strings.write_byte(&e.b, '0')
		return
	}
	if neg {
		strings.write_byte(&e.b, '-')
	}
	strings.write_string(&e.b, digs)
}

@(private)
json_write_norm_float :: proc(e: ^Json_Emitter, s: string) {
	i := 0
	neg := false
	if i < len(s) && (s[i] == '-' || s[i] == '+') {
		neg = s[i] == '-'
		i += 1
	}
	if neg {
		strings.write_byte(&e.b, '-')
	}
	int_start := i
	for i < len(s) && is_digit(s[i]) {
		i += 1
	}
	int_part := s[int_start:i]
	j := 0
	for j + 1 < len(int_part) && int_part[j] == '0' {
		j += 1
	}
	if j >= len(int_part) {
		strings.write_byte(&e.b, '0')
	} else {
		strings.write_string(&e.b, int_part[j:])
	}
	if i < len(s) && s[i] == '.' {
		strings.write_byte(&e.b, '.')
		i += 1
		frac_start := i
		for i < len(s) && is_digit(s[i]) {
			i += 1
		}
		if i == frac_start {
			strings.write_byte(&e.b, '0')
		} else {
			strings.write_string(&e.b, s[frac_start:i])
		}
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		strings.write_byte(&e.b, 'e')
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			strings.write_byte(&e.b, s[i])
			i += 1
		}
		strings.write_string(&e.b, s[i:])
	}
}

@(private)
json_write_scalar :: proc(e: ^Json_Emitter, n: ^Node) {
	sk := resolve_scalar_kind(e.doc, n)
	if sk == .Null {
		strings.write_string(&e.b, "null")
		return
	}
	str, ok := scalar_string(e.doc, n, e.alloc)
	defer if ok {
		delete(str, e.alloc)
	}
	if !ok {
		strings.write_string(&e.b, `""`)
		return
	}
	switch sk {
	case .Null:
		strings.write_string(&e.b, "null")
	case .Bool:
		b, _ := parse_core_bool(str)
		strings.write_string(&e.b, "true" if b else "false")
	case .Int:
		if len(str) >= 2 && str[0] == '0' && (str[1] == 'x' || str[1] == 'o') {
			if uv, uok := parse_u64_str(str); uok {
				fmt.sbprintf(&e.b, "%d", uv)
				return
			}
			json_quoted_string(e, str)
			return
		}
		json_write_decimal_int(e, str)
	case .Float:
		if _, fok := parse_core_special_float(str); fok {
			json_quoted_string(e, str)
			return
		}
		if !scan_float(str) && scan_int_decimal(str) {
			json_write_decimal_int(e, str)
			return
		}
		json_write_norm_float(e, str)
	case .String:
		json_quoted_string(e, str)
	}
}

@(private, require_results)
json_is_visited :: proc(e: ^Json_Emitter, n: ^Node) -> bool {
	for v in e.visited {
		if v == n {
			return true
		}
	}
	return false
}

@(private, require_results)
json_resolve_map_key :: proc(e: ^Json_Emitter, k: ^Node) -> (^Node, bool) {
	cur := k
	for cur != nil && cur.kind == .Alias {
		if cur.alias_target == nil || json_is_visited(e, cur.alias_target) {
			e.failed = true
			return nil, false
		}
		e.alias_nodes += 1
		if e.alias_limit > 0 && e.alias_nodes > e.alias_limit {
			e.failed = true
			return nil, false
		}
		cur = cur.alias_target
	}
	return cur, true
}

@(private)
json_write_node :: proc(e: ^Json_Emitter, n: ^Node, depth: int) {
	if e.failed {
		return
	}
	if e.in_alias > 0 {
		e.alias_nodes += 1
		if e.alias_limit > 0 && e.alias_nodes > e.alias_limit {
			e.failed = true
			return
		}
	}
	if n == nil {
		strings.write_string(&e.b, "null")
		return
	}
	switch n.kind {
	case .None, .Null, .Scalar:
		json_write_scalar(e, n)
	case .Alias:
		if n.alias_target == nil || json_is_visited(e, n.alias_target) {
			e.failed = true
			return
		}
		append(&e.visited, n.alias_target)
		e.in_alias += 1
		json_write_node(e, n.alias_target, depth)
		e.in_alias -= 1
		pop(&e.visited)
	case .Seq:
		strings.write_byte(&e.b, '[')
		if len(n.seq) == 0 {
			strings.write_byte(&e.b, ']')
			return
		}
		json_write_newline(e)
		for ch, i in n.seq {
			if i > 0 {
				strings.write_byte(&e.b, ',')
				json_write_newline(e)
			}
			json_write_indent(e, depth + 1)
			json_write_node(e, ch, depth + 1)
			if e.failed {
				return
			}
		}
		json_write_newline(e)
		json_write_indent(e, depth)
		strings.write_byte(&e.b, ']')
	case .Map:
		strings.write_byte(&e.b, '{')
		if len(n.map_pairs) == 0 {
			strings.write_byte(&e.b, '}')
			return
		}
		json_write_newline(e)
		for pair, i in n.map_pairs {
			if i > 0 {
				strings.write_byte(&e.b, ',')
				json_write_newline(e)
			}
			json_write_indent(e, depth + 1)
			key, kok_a := json_resolve_map_key(e, pair.key)
			if !kok_a {
				return
			}
			kstr, kok := scalar_string(e.doc, key, e.alloc)
			defer if kok {
				delete(kstr, e.alloc)
			}
			json_quoted_string(e, kstr if kok else "")
			strings.write_byte(&e.b, ':')
			if e.indent > 0 {
				strings.write_byte(&e.b, ' ')
			}
			json_write_node(e, pair.val, depth + 1)
			if e.failed {
				return
			}
		}
		json_write_newline(e)
		json_write_indent(e, depth)
		strings.write_byte(&e.b, '}')
	}
}

// to_json converts a single Document into JSON (indent == 0 produces compact JSON).
@(require_results)
to_json :: proc(doc: ^Document, indent := 2, allocator := context.allocator) -> (string, bool) {
	if doc == nil {
		return "", false
	}
	e := Json_Emitter{
		indent      = max(indent, 0),
		doc         = doc,
		visited     = make([dynamic]^Node, 0, 16, allocator),
		alias_limit = u64(doc.max_alias_nodes),
		alloc       = allocator,
	}
	defer delete(e.visited)
	strings.builder_init_len_cap(&e.b, 0, EMIT_INIT_CAP, allocator)

	json_write_node(&e, doc.root, 0)
	if e.failed {
		strings.builder_destroy(&e.b)
		return "", false
	}
	if e.indent > 0 {
		strings.write_byte(&e.b, '\n')
	}
	return strings.to_string(e.b), true
}

// stream_to_json converts a YAML Stream into JSON (single doc -> value; multi-doc -> array).
@(require_results)
stream_to_json :: proc(
	stream: ^Stream,
	indent := 2,
	allocator := context.allocator,
) -> (string, bool) {
	if stream == nil {
		return "", false
	}
	if len(stream.docs) == 0 {
		return strings.clone("[]", allocator), true
	}
	if len(stream.docs) == 1 {
		return to_json(&stream.docs[0], indent, allocator)
	}
	e := Json_Emitter{
		indent  = max(indent, 0),
		visited = make([dynamic]^Node, 0, 16, allocator),
		alloc   = allocator,
	}
	defer delete(e.visited)
	strings.builder_init_len_cap(&e.b, 0, EMIT_INIT_CAP, allocator)

	strings.write_byte(&e.b, '[')
	if e.indent > 0 {
		strings.write_byte(&e.b, '\n')
	}
	for &doc, i in stream.docs {
		if e.indent > 0 {
			json_write_indent(&e, 1)
		}
		e.doc = &doc
		e.alias_nodes = 0
		e.alias_limit = u64(doc.max_alias_nodes)
		e.in_alias = 0
		clear(&e.visited)
		json_write_node(&e, doc.root, 1)
		if e.failed {
			strings.builder_destroy(&e.b)
			return "", false
		}
		if i + 1 < len(stream.docs) {
			strings.write_byte(&e.b, ',')
		}
		if e.indent > 0 {
			strings.write_byte(&e.b, '\n')
		}
	}
	strings.write_byte(&e.b, ']')
	if e.indent > 0 {
		strings.write_byte(&e.b, '\n')
	}
	return strings.to_string(e.b), true
}
