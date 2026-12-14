// Compact JSON serializer following YAML 1.2 Core Schema values, with alias
// expansion cycle detection and the alias node budget.
package yaml

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
Json_Emitter :: struct {
	b:           strings.Builder,
	t:           ^Tree,
	doc:         int,
	visited:     [dynamic]Node_Id,
	alias_nodes: u64,
	alias_limit: u64,
	in_alias:    int,
	failed:      bool,
	alloc:       runtime.Allocator,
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
		if c < 0x80 {
			strings.write_byte(&e.b, c)
			i += 1
			continue
		}
		cp, n := utf8_decode(s[i:])
		if n <= 0 || cp == CP_INVALID {
			strings.write_string(&e.b, "\xEF\xBF\xBD")
			i += 1
			continue
		}
		strings.write_string(&e.b, s[i : i + n])
		i += n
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
	if len(int_part) == 0 || j >= len(int_part) {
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
	sk := scalar_kind_node(e.t, n)
	if sk == .Null {
		strings.write_string(&e.b, "null")
		return
	}
	s := n.val
	switch sk {
	case .Null:
		strings.write_string(&e.b, "null")
	case .Bool:
		b, _ := parse_core_bool(s)
		strings.write_string(&e.b, "true" if b else "false")
	case .Int:
		if len(s) >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'o') {
			if uv, uok := parse_u64_str(s); uok {
				fmt.sbprintf(&e.b, "%d", uv)
				return
			}
			json_quoted_string(e, s)
			return
		}
		json_write_decimal_int(e, s)
	case .Float:
		if _, fok := parse_core_special_float(s); fok {
			json_quoted_string(e, s)
			return
		}
		if !scan_float(s) && scan_int_decimal(s) {
			json_write_decimal_int(e, s)
			return
		}
		json_write_norm_float(e, s)
	case .String:
		json_quoted_string(e, s)
	}
}

@(private, require_results)
json_is_visited :: proc(e: ^Json_Emitter, id: Node_Id) -> bool {
	for v in e.visited {
		if v == id {
			return true
		}
	}
	return false
}

@(private)
json_write_node :: proc(e: ^Json_Emitter, id: Node_Id, depth: int) {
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
	if id == NO_NODE || int(id) >= len(e.t.nodes) {
		strings.write_string(&e.b, "null")
		return
	}
	n := &e.t.nodes[int(id)]
	switch n.kind {
	case .Null, .Scalar:
		json_write_scalar(e, n)
	case .Alias:
		target := n.alias_target
		if target == NO_NODE || json_is_visited(e, target) {
			e.failed = true
			return
		}
		append(&e.visited, target)
		e.in_alias += 1
		json_write_node(e, target, depth)
		e.in_alias -= 1
		pop(&e.visited)
	case .Seq:
		strings.write_byte(&e.b, '[')
		first := true
		for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
			if !first {
				strings.write_byte(&e.b, ',')
			}
			first = false
			json_write_node(e, ch, depth + 1)
			if e.failed {
				return
			}
		}
		strings.write_byte(&e.b, ']')
	case .Map:
		strings.write_byte(&e.b, '{')
		first := true
		for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
			if !first {
				strings.write_byte(&e.b, ',')
			}
			first = false
			cn := &e.t.nodes[int(ch)]
			json_quoted_string(e, cn.key)
			strings.write_byte(&e.b, ':')
			json_write_node(e, ch, depth + 1)
			if e.failed {
				return
			}
		}
		strings.write_byte(&e.b, '}')
	}
}

@(private, require_results)
json_write_doc_root :: proc(e: ^Json_Emitter, root_id: Node_Id) -> bool {
	json_write_node(e, root_id, 0)
	return !e.failed
}

// to_json_doc serializes one document root (used by the test-suite runner).
@(private, require_results)
to_json_doc :: proc(t: ^Tree, doc_index: int, allocator := context.allocator) -> (string, bool) {
	if t == nil || doc_index < 0 || doc_index >= len(t.docs) {
		return "", false
	}
	e := Json_Emitter{
		t           = t,
		doc         = doc_index,
		visited     = make([dynamic]Node_Id, 0, 8, allocator),
		alias_limit = u64(t.max_alias_nodes),
		alloc       = allocator,
	}
	defer delete(e.visited)
	strings.builder_init_len_cap(&e.b, 0, 128, allocator)
	if !json_write_doc_root(&e, t.docs[doc_index].root) {
		strings.builder_destroy(&e.b)
		return "", false
	}
	return strings.to_string(e.b), true
}

// to_json converts the tree to compact JSON: a single document becomes its
// root value, multiple documents become an array of root values.
@(require_results)
to_json :: proc(t: ^Tree, allocator := context.allocator) -> (string, bool) {
	if t == nil {
		return "", false
	}
	if len(t.docs) == 0 {
		s, err := strings.clone("[]", allocator)
		return s, err == nil
	}
	if len(t.docs) == 1 {
		return to_json_doc(t, 0, allocator)
	}
	e := Json_Emitter{
		t           = t,
		visited     = make([dynamic]Node_Id, 0, 8, allocator),
		alias_limit = u64(t.max_alias_nodes),
		alloc       = allocator,
	}
	defer delete(e.visited)
	strings.builder_init_len_cap(&e.b, 0, 128, allocator)
	strings.write_byte(&e.b, '[')
	for i in 0 ..< len(t.docs) {
		if i > 0 {
			strings.write_byte(&e.b, ',')
		}
		clear(&e.visited)
		e.in_alias = 0
		e.alias_nodes = 0
		e.alias_limit = u64(t.max_alias_nodes)
		e.failed = false
		if !json_write_doc_root(&e, t.docs[i].root) {
			strings.builder_destroy(&e.b)
			return "", false
		}
	}
	strings.write_byte(&e.b, ']')
	return strings.to_string(e.b), true
}
