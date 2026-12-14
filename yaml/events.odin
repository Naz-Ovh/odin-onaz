// YAML 1.2 canonical event-stream formatter (+STR/+DOC/+SEQ/+MAP/=VAL/=ALI)
// compatible with yaml-test-suite, ported from cyaml's cyaml_events.c.
package yaml

import "base:runtime"
import "core:strings"

@(private)
Event_Buf :: struct {
	b:      strings.Builder,
	doc:    ^Document,
	indent: bool,
	alloc:  runtime.Allocator,
}

@(private)
event_write_indent :: proc(e: ^Event_Buf, depth: int) {
	if !e.indent {
		return
	}
	for _ in 0 ..< depth {
		strings.write_byte(&e.b, ' ')
	}
}

@(private)
event_write_pct_decode :: proc(e: ^Event_Buf, s: string) {
	i := 0
	for i < len(s) {
		if s[i] == '%' && i + 2 < len(s) {
			h1 := hex_value(s[i + 1])
			h2 := hex_value(s[i + 2])
			if h1 >= 0 && h2 >= 0 {
				strings.write_byte(&e.b, u8((h1 << 4) | h2))
				i += 3
				continue
			}
		}
		strings.write_byte(&e.b, s[i])
		i += 1
	}
}

@(private)
event_escape_value :: proc(e: ^Event_Buf, s: string) {
	hex := "0123456789ABCDEF"
	pos := 0
	for pos < len(s) {
		cp, consumed := utf8_decode(s[pos:])
		if consumed <= 0 || cp == CP_INVALID {
			c := s[pos]
			strings.write_string(&e.b, `\x`)
			strings.write_byte(&e.b, hex[(c >> 4) & 0xF])
			strings.write_byte(&e.b, hex[c & 0xF])
			pos += 1
			continue
		}
		switch cp {
		case '\n':
			strings.write_string(&e.b, `\n`)
		case '\r':
			strings.write_string(&e.b, `\r`)
		case '\t':
			strings.write_string(&e.b, `\t`)
		case '\\':
			strings.write_string(&e.b, `\\`)
		case 0:
			strings.write_string(&e.b, `\0`)
		case:
			if is_printable(cp) && i32(cp) >= 0x20 {
				strings.write_string(&e.b, s[pos : pos + consumed])
			} else {
				write_escape(&e.b, cp)
			}
		}
		pos += consumed
	}
}

@(private, require_results)
resolve_flow_scalar_event :: proc(s: string, style: Scalar_Style, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, len(s) + 1, alloc)
	pos := 0
	first_line := true

	for pos < len(s) {
		line_start := pos
		line_end := pos
		for line_end < len(s) && s[line_end] != '\n' && s[line_end] != '\r' {
			line_end += 1
		}
		content_start := line_start
		content_end := line_end
		if !first_line {
			for content_start < content_end && is_white(s[content_start]) {
				content_start += 1
			}
		}
		next_pos := line_end
		if next_pos < len(s) && s[next_pos] == '\r' {
			next_pos += 1
		}
		if next_pos < len(s) && s[next_pos] == '\n' {
			next_pos += 1
		}
		if next_pos < len(s) {
			for content_end > content_start && is_white(s[content_end - 1]) {
				content_end -= 1
			}
		}
		if content_end > content_start {
			if style == .Single {
				i := content_start
				for i < content_end {
					if s[i] == '\'' && i + 1 < content_end && s[i + 1] == '\'' {
						strings.write_byte(&b, '\'')
						i += 2
					} else {
						strings.write_byte(&b, s[i])
						i += 1
					}
				}
			} else {
				strings.write_string(&b, s[content_start:content_end])
			}
		}
		if line_end < len(s) {
			pos = next_pos
			empty_lines := 0
			scan := pos
			for scan < len(s) {
				for scan < len(s) && is_white(s[scan]) {
					scan += 1
				}
				if scan < len(s) && is_break(s[scan]) {
					empty_lines += 1
					if s[scan] == '\r' {
						scan += 1
					}
					if scan < len(s) && s[scan] == '\n' {
						scan += 1
					}
					pos = scan
				} else {
					break
				}
			}
			if empty_lines > 0 {
				for _ in 0 ..< empty_lines {
					strings.write_byte(&b, '\n')
				}
			} else if pos < len(s) {
				strings.write_byte(&b, ' ')
			}
			first_line = false
		} else {
			pos = line_end
		}
	}
	return strings.to_string(b)
}

@(private)
event_write_anchor :: proc(e: ^Event_Buf, n: ^Node) {
	if n.anchor.len > 0 {
		strings.write_string(&e.b, " &")
		strings.write_string(&e.b, span_slice(e.doc, n.anchor))
	}
}

@(private)
event_write_tag :: proc(e: ^Event_Buf, n: ^Node) {
	if n.tag.len == 0 {
		return
	}
	strings.write_string(&e.b, " <")
	tag := span_slice(e.doc, n.tag)

	if len(tag) >= 3 && tag[0] == '!' && tag[1] == '<' && tag[len(tag) - 1] == '>' {
		strings.write_string(&e.b, tag[2 : len(tag) - 1])
	} else if len(tag) > 0 && tag[0] == '!' {
		handle_len := 1
		if len(tag) >= 2 && tag[1] == '!' {
			handle_len = 2
		} else {
			for i in 1 ..< len(tag) {
				if tag[i] == '!' {
					handle_len = i + 1
					break
				}
			}
		}
		expanded := false
		for i in 0 ..< int(e.doc.tag_count) {
			td := e.doc.tags[i]
			h := span_slice(e.doc, td.handle)
			if len(h) == handle_len && h == tag[:handle_len] {
				strings.write_string(&e.b, span_slice(e.doc, td.prefix))
				if len(tag) > handle_len {
					event_write_pct_decode(e, tag[handle_len:])
				}
				expanded = true
				break
			}
		}
		if !expanded {
			if handle_len == 2 && tag[1] == '!' {
				strings.write_string(&e.b, "tag:yaml.org,2002:")
				if len(tag) > 2 {
					strings.write_string(&e.b, tag[2:])
				}
			} else {
				strings.write_string(&e.b, tag)
			}
		}
	} else {
		strings.write_string(&e.b, tag)
	}
	strings.write_byte(&e.b, '>')
}

@(private)
event_write_folded_break :: proc(
	e: ^Event_Buf,
	s: string,
	pos: ^int,
	block_indent: int,
	current_is_spaced, empty_line: bool,
) {
	break_count := 0
	for pos^ < len(s) && is_break(s[pos^]) {
		if s[pos^] == '\r' {
			pos^ += 1
		}
		if pos^ < len(s) && s[pos^] == '\n' {
			pos^ += 1
		}
		break_count += 1
		peek := pos^
		peek_indent := 0
		for peek < len(s) && s[peek] == ' ' && peek_indent < block_indent {
			peek += 1
			peek_indent += 1
		}
		if peek >= len(s) || is_break(s[peek]) {
			pos^ = peek
		} else {
			break
		}
	}

	peek := pos^
	peek_indent := 0
	for peek < len(s) && s[peek] == ' ' && peek_indent < block_indent {
		peek += 1
		peek_indent += 1
	}
	next_is_spaced := peek < len(s) && is_white(s[peek])
	next_has_content := peek < len(s) && !is_break(s[peek])
	around_spaced := current_is_spaced || next_is_spaced

	if break_count == 1 && !empty_line && !around_spaced && next_has_content {
		strings.write_byte(&e.b, ' ')
	} else if around_spaced {
		for _ in 0 ..< break_count {
			strings.write_string(&e.b, `\n`)
		}
	} else {
		newlines := break_count if (empty_line || !next_has_content) else break_count - 1
		for _ in 0 ..< newlines {
			strings.write_string(&e.b, `\n`)
		}
	}
}

@(private)
event_write_block_scalar :: proc(e: ^Event_Buf, n: ^Node, s: string) {
	if len(s) == 0 {
		if n.chomp == .Keep {
			for _ in 0 ..< int(n.leading_breaks) {
				strings.write_string(&e.b, `\n`)
			}
		}
	} else {
		for _ in 0 ..< int(n.leading_breaks) {
			strings.write_string(&e.b, `\n`)
		}
	}

	block_indent := int(n.indent)
	pos := 0
	for pos < len(s) {
		line_indent := 0
		for pos < len(s) && s[pos] == ' ' && line_indent < block_indent {
			pos += 1
			line_indent += 1
		}
		current_is_spaced := pos < len(s) && is_white(s[pos])
		line_start := pos
		for pos < len(s) && !is_break(s[pos]) {
			pos += 1
		}
		empty_line := pos == line_start
		if pos > line_start {
			event_escape_value(e, s[line_start:pos])
		}
		if pos < len(s) && is_break(s[pos]) {
			if n.style == .Folded {
				event_write_folded_break(e, s, &pos, block_indent, current_is_spaced, empty_line)
			} else {
				for pos < len(s) && is_break(s[pos]) {
					if s[pos] == '\r' {
						pos += 1
					}
					if pos < len(s) && s[pos] == '\n' {
						pos += 1
					}
					strings.write_string(&e.b, `\n`)
					peek := pos
					pi := 0
					for peek < len(s) && s[peek] == ' ' && pi < block_indent {
						peek += 1
						pi += 1
					}
					if peek >= len(s) || is_break(s[peek]) {
						pos = peek
					} else {
						break
					}
				}
			}
		}
	}

	if n.chomp == .Keep {
		for _ in 0 ..< int(n.trailing_breaks) {
			strings.write_string(&e.b, `\n`)
		}
	} else if n.chomp == .Clip && n.trailing_breaks > 0 && len(s) > 0 {
		strings.write_string(&e.b, `\n`)
	}
}

@(private)
event_write_scalar :: proc(e: ^Event_Buf, n: ^Node, depth: int) {
	event_write_indent(e, depth)
	strings.write_string(&e.b, "=VAL")
	event_write_anchor(e, n)
	event_write_tag(e, n)
	strings.write_byte(&e.b, ' ')

	style_ch := u8(':')
	switch n.style {
	case .Single:
		style_ch = '\''
	case .Double:
		style_ch = '"'
	case .Literal:
		style_ch = '|'
	case .Folded:
		style_ch = '>'
	case .Plain:
		style_ch = ':'
	}
	strings.write_byte(&e.b, style_ch)

	raw := span_slice(e.doc, n.span)
	if n.style == .Double {
		decoded, ok := scalar_string(e.doc, n, e.alloc)
		defer delete(decoded, e.alloc)
		if ok {
			event_escape_value(e, decoded)
		}
	} else if n.style == .Single || n.style == .Plain {
		resolved := resolve_flow_scalar_event(raw, n.style, e.alloc)
		defer delete(resolved, e.alloc)
		event_escape_value(e, resolved)
	} else {
		event_write_block_scalar(e, n, raw)
	}
	strings.write_byte(&e.b, '\n')
}

@(private)
event_write_node :: proc(e: ^Event_Buf, n: ^Node, depth: int) {
	if n == nil || n.kind == .None {
		event_write_indent(e, depth)
		strings.write_string(&e.b, "=VAL :\n")
		return
	}
	switch n.kind {
	case .None:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "=VAL :\n")
	case .Null:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "=VAL")
		event_write_anchor(e, n)
		event_write_tag(e, n)
		strings.write_string(&e.b, " :\n")
	case .Scalar:
		event_write_scalar(e, n, depth)
	case .Seq:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "+SEQ")
		if n.coll == .Flow {
			strings.write_string(&e.b, " []")
		}
		event_write_anchor(e, n)
		event_write_tag(e, n)
		strings.write_byte(&e.b, '\n')
		for ch in n.seq {
			event_write_node(e, ch, depth + 1)
		}
		event_write_indent(e, depth)
		strings.write_string(&e.b, "-SEQ\n")
	case .Map:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "+MAP")
		if n.coll == .Flow {
			strings.write_string(&e.b, " {}")
		}
		event_write_anchor(e, n)
		event_write_tag(e, n)
		strings.write_byte(&e.b, '\n')
		for pair in n.map_pairs {
			event_write_node(e, pair.key, depth + 1)
			event_write_node(e, pair.val, depth + 1)
		}
		event_write_indent(e, depth)
		strings.write_string(&e.b, "-MAP\n")
	case .Alias:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "=ALI *")
		strings.write_string(&e.b, span_slice(e.doc, n.anchor))
		strings.write_byte(&e.b, '\n')
	}
}

@(private)
event_write_document :: proc(e: ^Event_Buf, doc: ^Document) {
	event_write_indent(e, 1)
	if .Doc_Start in doc.flags {
		strings.write_string(&e.b, "+DOC ---\n")
	} else {
		strings.write_string(&e.b, "+DOC\n")
	}
	if doc.root == nil {
		event_write_indent(e, 2)
		strings.write_string(&e.b, "=VAL :\n")
	} else {
		saved := e.doc
		e.doc = doc
		event_write_node(e, doc.root, 2)
		e.doc = saved
	}
	event_write_indent(e, 1)
	if .Doc_End in doc.flags {
		strings.write_string(&e.b, "-DOC ...\n")
	} else {
		strings.write_string(&e.b, "-DOC\n")
	}
}

// events emits a single Document as a YAML event-stream string.
@(require_results)
events :: proc(doc: ^Document, indent := false, allocator := context.allocator) -> (string, bool) {
	if doc == nil {
		return "", false
	}
	e := Event_Buf{doc = doc, indent = indent, alloc = allocator}
	strings.builder_init_len_cap(&e.b, 0, 256, allocator)
	strings.write_string(&e.b, "+STR\n")
	event_write_document(&e, doc)
	strings.write_string(&e.b, "-STR" if indent else "-STR\n")
	return strings.to_string(e.b), true
}

// stream_events emits every Document in stream as a YAML event-stream string.
@(require_results)
stream_events :: proc(
	stream: ^Stream,
	indent := false,
	allocator := context.allocator,
) -> (string, bool) {
	if stream == nil {
		return "", false
	}
	e := Event_Buf{indent = indent, alloc = allocator}
	strings.builder_init_len_cap(&e.b, 0, 256, allocator)
	strings.write_string(&e.b, "+STR\n")
	for &doc in stream.docs {
		event_write_document(&e, &doc)
	}
	strings.write_string(&e.b, "-STR" if indent else "-STR\n")
	return strings.to_string(e.b), true
}
