// JSON serialization (to_json / stream_to_json) following YAML 1.2 Core Schema,
// ported from cyaml's cyaml_json.c.
package yaml

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
Json_Emitter :: struct {
	b:       strings.Builder,
	indent:  int,
	doc:     ^Document,
	visited: [dynamic]^Node,
	alloc:   runtime.Allocator,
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

@(private, require_results)
is_json_number :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '-' {
		i += 1
	}
	if i >= len(s) {
		return false
	}
	if s[i] == '0' {
		i += 1
	} else if s[i] >= '1' && s[i] <= '9' {
		for i < len(s) && is_digit(s[i]) {
			i += 1
		}
	} else {
		return false
	}
	if i < len(s) && s[i] == '.' {
		i += 1
		if i >= len(s) || !is_digit(s[i]) {
			return false
		}
		for i < len(s) && is_digit(s[i]) {
			i += 1
		}
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		if i >= len(s) || !is_digit(s[i]) {
			return false
		}
		for i < len(s) && is_digit(s[i]) {
			i += 1
		}
	}
	return i == len(s)
}

@(private)
json_write_scalar :: proc(e: ^Json_Emitter, n: ^Node) {
	str, ok := scalar_string(e.doc, n, e.alloc)
	defer delete(str, e.alloc)
	if !ok {
		strings.write_string(&e.b, "null")
		return
	}
	tag := span_slice(e.doc, n.tag)
	if n.style == .Plain && tag != "!" {
		if len(str) == 0 || str == "~" || ascii_ieq(str, "null") {
			strings.write_string(&e.b, "null")
			return
		}
		if ascii_ieq(str, "true") {
			strings.write_string(&e.b, "true")
			return
		}
		if ascii_ieq(str, "false") {
			strings.write_string(&e.b, "false")
			return
		}
		if len(str) >= 3 {
			i := 1 if (str[0] == '-' || str[0] == '+') else 0
			if i + 2 < len(str) && str[i] == '0' {
				p := str[i + 1]
				if p == 'x' || p == 'X' || p == 'o' || p == 'O' {
					if ival, iok := parse_i64_str(str); iok {
						fmt.sbprintf(&e.b, "%d", ival)
						return
					}
				}
			}
		}
		if is_json_number(str) {
			out_len := len(str)
			if dot := strings.index_byte(str, '.'); dot >= 0 {
				all_zeros := true
				for j in (dot + 1) ..< len(str) {
					if str[j] != '0' {
						all_zeros = false
						break
					}
				}
				if all_zeros {
					out_len = dot
				}
			}
			strings.write_string(&e.b, str[:out_len])
			return
		}
	}
	json_quoted_string(e, str)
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

@(private)
json_write_node :: proc(e: ^Json_Emitter, n: ^Node, depth: int) {
	if n == nil {
		strings.write_string(&e.b, "null")
		return
	}
	switch n.kind {
	case .None, .Null:
		if span_slice(e.doc, n.tag) == "!!str" {
			strings.write_string(&e.b, `""`)
		} else {
			strings.write_string(&e.b, "null")
		}
	case .Scalar:
		json_write_scalar(e, n)
	case .Alias:
		if n.alias_target == nil || json_is_visited(e, n.alias_target) {
			strings.write_string(&e.b, "null")
		} else {
			append(&e.visited, n.alias_target)
			json_write_node(e, n.alias_target, depth)
			pop(&e.visited)
		}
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
			key := pair.key
			if key != nil && key.kind == .Alias && key.alias_target != nil {
				key = key.alias_target
			}
			kstr, kok := scalar_string(e.doc, key, e.alloc)
			defer delete(kstr, e.alloc)
			json_quoted_string(e, kstr if kok else "")
			strings.write_byte(&e.b, ':')
			if e.indent > 0 {
				strings.write_byte(&e.b, ' ')
			}
			json_write_node(e, pair.val, depth + 1)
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
		indent  = max(indent, 0),
		doc     = doc,
		visited = make([dynamic]^Node, 0, 16, allocator),
		alloc   = allocator,
	}
	defer delete(e.visited)
	strings.builder_init_len_cap(&e.b, 0, EMIT_INIT_CAP, allocator)

	json_write_node(&e, doc.root, 0)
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
		clear(&e.visited)
		json_write_node(&e, doc.root, 1)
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
