// YAML 1.2 DOM serializer (emit) for round-tripping parsed documents.
package yaml

import "core:fmt"
import "core:math"
import "core:strings"

// emit serializes doc into clean 2-space indented YAML text.
@(require_results)
emit :: proc(doc: Document, allocator := context.allocator) -> (text: string, err: Error) {
	b, aerr := strings.builder_make_len_cap(0, 256, allocator)
	if aerr != nil {
		return "", Error{kind = .Alloc_Failed, message = "out of memory"}
	}
	ok := false
	defer if !ok {
		strings.builder_destroy(&b)
	}
	if doc.root == nil {
		strings.write_string(&b, "null\n")
		ok = true
		return strings.to_string(b), {}
	}
	emit_node(&b, doc.root, 0, true)
	if strings.builder_len(b) == 0 || b.buf[strings.builder_len(b) - 1] != '\n' {
		strings.write_byte(&b, '\n')
	}
	ok = true
	return strings.to_string(b), {}
}

@(private = "file")
emit_indent :: proc(b: ^strings.Builder, spaces: int) {
	for _ in 0 ..< spaces {
		strings.write_byte(b, ' ')
	}
}

@(private = "file")
emit_node :: proc(b: ^strings.Builder, n: ^Node, indent: int, top: bool) {
	if n == nil {
		strings.write_string(b, "null")
		return
	}
	switch n.kind {
	case .Null:
		strings.write_string(b, "null")
	case .Bool:
		strings.write_string(b, "true" if n.bval else "false")
	case .Int:
		fmt.sbprintf(b, "%d", n.ival)
	case .Float:
		if math.is_nan(n.fval) {
			strings.write_string(b, ".nan")
		} else if math.is_inf(n.fval, 1) {
			strings.write_string(b, ".inf")
		} else if math.is_inf(n.fval, -1) {
			strings.write_string(b, "-.inf")
		} else {
			fmt.sbprintf(b, "%v", n.fval)
		}
	case .String:
		emit_string(b, n.sval)
	case .Sequence:
		if len(n.seq) == 0 {
			strings.write_string(b, "[]")
			return
		}
		if !top {
			strings.write_byte(b, '\n')
		}
		for item, i in n.seq {
			if i > 0 {
				strings.write_byte(b, '\n')
			}
			emit_indent(b, indent)
			strings.write_string(b, "- ")
			if item != nil && item.kind == .Mapping && len(item.pairs) > 0 {
				emit_map_in_seq(b, item, indent + 2)
			} else if item != nil && item.kind == .Sequence && len(item.seq) > 0 {
				emit_node(b, item, indent + 2, false)
			} else {
				emit_node(b, item, indent + 2, false)
			}
		}
	case .Mapping:
		if len(n.pairs) == 0 {
			strings.write_byte(b, '{')
			strings.write_byte(b, '}')
			return
		}
		if !top {
			strings.write_byte(b, '\n')
		}
		for pr, i in n.pairs {
			if i > 0 {
				strings.write_byte(b, '\n')
			}
			emit_indent(b, indent)
			emit_node(b, pr.key, indent, true)
			strings.write_byte(b, ':')
			if pr.value != nil && ((pr.value.kind == .Mapping && len(pr.value.pairs) > 0) || (pr.value.kind == .Sequence && len(pr.value.seq) > 0)) {
				emit_node(b, pr.value, indent + 2, false)
			} else {
				strings.write_byte(b, ' ')
				emit_node(b, pr.value, indent + 2, false)
			}
		}
	}
}

@(private = "file")
emit_map_in_seq :: proc(b: ^strings.Builder, m: ^Node, indent: int) {
	for pr, i in m.pairs {
		if i > 0 {
			strings.write_byte(b, '\n')
			emit_indent(b, indent)
		}
		emit_node(b, pr.key, indent, true)
		strings.write_byte(b, ':')
		if pr.value != nil && ((pr.value.kind == .Mapping && len(pr.value.pairs) > 0) || (pr.value.kind == .Sequence && len(pr.value.seq) > 0)) {
			emit_node(b, pr.value, indent + 2, false)
		} else {
			strings.write_byte(b, ' ')
			emit_node(b, pr.value, indent + 2, false)
		}
	}
}

@(private = "file")
emit_string :: proc(b: ^strings.Builder, s: string) {
	if !needs_quotes(s) {
		strings.write_string(b, s)
		return
	}
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		ch := s[i]
		switch ch {
		case '"': strings.write_string(b, "\\\"")
		case '\\': strings.write_string(b, "\\\\")
		case '\n': strings.write_string(b, "\\n")
		case '\r': strings.write_string(b, "\\r")
		case '\t': strings.write_string(b, "\\t")
		case '\b': strings.write_string(b, "\\b")
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, "\\x%02x", ch)
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private = "file")
needs_quotes :: proc(s: string) -> bool {
	if len(s) == 0 {
		return true
	}
	if s == "~" || s == "null" || s == "Null" || s == "NULL" || s == "true" || s == "True" || s == "TRUE" || s == "false" || s == "False" || s == "FALSE" {
		return true
	}
	if s == ".inf" || s == "+.inf" || s == "-.inf" || s == ".nan" {
		return true
	}
	first := s[0]
	if (first >= '0' && first <= '9') || first == '-' || first == '+' || first == '.' {
		return true
	}
	if first == ' ' || s[len(s) - 1] == ' ' {
		return true
	}
	if first == '&' || first == '*' || first == '!' || first == '|' || first == '>' || first == '\'' || first == '"' || first == '%' || first == '@' || first == '`' || first == '?' {
		return true
	}
	for i in 0 ..< len(s) {
		ch := s[i]
		if ch < 0x20 || ch == '\t' || ch == ':' || ch == '#' || ch == '{' || ch == '}' || ch == '[' || ch == ']' || ch == ',' {
			return true
		}
	}
	return false
}
