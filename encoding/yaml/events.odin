// YAML 1.2 canonical event-stream formatter (+STR/+DOC/+SEQ/+MAP/=VAL/=ALI)
// compatible with yaml-test-suite test.event files.
package yaml

import "base:runtime"
import "core:strings"

@(private)
Event_Buf :: struct {
	b:     strings.Builder,
	t:     ^Tree,
	alloc: runtime.Allocator,
}

@(private)
event_write_indent :: proc(e: ^Event_Buf, depth: int) {
	_ = e
	_ = depth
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

@(private)
event_write_anchor :: proc(e: ^Event_Buf, anchor: string) {
	if len(anchor) > 0 {
		strings.write_string(&e.b, " &")
		strings.write_string(&e.b, anchor)
	}
}

@(private)
event_write_tag :: proc(e: ^Event_Buf, tag: string, doc_index: int) {
	if len(tag) == 0 {
		return
	}
	strings.write_string(&e.b, " <")
	if len(tag) >= 3 && tag[0] == '!' && tag[1] == '<' && tag[len(tag) - 1] == '>' {
		strings.write_string(&e.b, tag[2 : len(tag) - 1])
	} else if tag[0] == '!' {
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
		if e.t != nil && doc_index >= 0 && doc_index < len(e.t.docs) {
			di := e.t.docs[doc_index]
			off := int(di.tags_off)
			cnt := int(di.tag_count)
			if off >= 0 && cnt >= 0 && off + cnt <= len(e.t.tags) {
				for td in e.t.tags[off : off + cnt] {
					if len(td.handle) == handle_len && td.handle == tag[:handle_len] {
						strings.write_string(&e.b, td.prefix)
						if len(tag) > handle_len {
							event_write_pct_decode(e, tag[handle_len:])
						}
						expanded = true
						break
					}
				}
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
event_style_char :: proc(style: Scalar_Style) -> u8 {
	switch style {
	case .Single:
		return '\''
	case .Double:
		return '"'
	case .Literal:
		return '|'
	case .Folded:
		return '>'
	case .Plain:
		return ':'
	}
	return ':'
}

@(private)
event_write_scalar_event :: proc(
	e: ^Event_Buf,
	value, anchor, tag: string,
	style: Scalar_Style,
	doc_index: int,
	depth: int,
) {
	event_write_indent(e, depth)
	strings.write_string(&e.b, "=VAL")
	event_write_anchor(e, anchor)
	event_write_tag(e, tag, doc_index)
	strings.write_byte(&e.b, ' ')
	strings.write_byte(&e.b, event_style_char(style))
	event_escape_value(e, value)
	strings.write_byte(&e.b, '\n')
}

@(private)
event_write_node :: proc(e: ^Event_Buf, id: Node_Id, depth: int) {
	if id == NO_NODE || int(id) >= len(e.t.nodes) {
		event_write_indent(e, depth)
		strings.write_string(&e.b, "=VAL :\n")
		return
	}
	n := &e.t.nodes[int(id)]
	switch n.kind {
	case .Null, .Scalar:
		event_write_scalar_event(e, n.val, n.anchor, n.tag, node_val_style(n), int(n.doc_index), depth)
	case .Alias:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "=ALI *")
		if len(n.val) > 0 {
			strings.write_string(&e.b, n.val)
		} else {
			strings.write_string(&e.b, n.anchor)
		}
		strings.write_byte(&e.b, '\n')
	case .Seq:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "+SEQ")
		if coll_is_flow(n) {
			strings.write_string(&e.b, " []")
		}
		event_write_anchor(e, n.anchor)
		event_write_tag(e, n.tag, int(n.doc_index))
		strings.write_byte(&e.b, '\n')
		for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
			event_write_node(e, ch, depth + 1)
		}
		event_write_indent(e, depth)
		strings.write_string(&e.b, "-SEQ\n")
	case .Map:
		event_write_indent(e, depth)
		strings.write_string(&e.b, "+MAP")
		if coll_is_flow(n) {
			strings.write_string(&e.b, " {}")
		}
		event_write_anchor(e, n.anchor)
		event_write_tag(e, n.tag, int(n.doc_index))
		strings.write_byte(&e.b, '\n')
		for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
			side := complex_key_for(e.t, ch)
			if side != NO_NODE {
				event_write_node(e, side, depth + 1)
			} else {
				cn := &e.t.nodes[int(ch)]
				event_write_scalar_event(
					e,
					cn.key,
					cn.key_anchor,
					cn.key_tag,
					node_key_style(cn),
					int(cn.doc_index),
					depth + 1,
				)
			}
			event_write_node(e, ch, depth + 1)
		}
		event_write_indent(e, depth)
		strings.write_string(&e.b, "-MAP\n")
	}
}

// events formats all documents in the tree in exact yaml-test-suite test.event format.
@(require_results)
events :: proc(t: ^Tree, allocator := context.allocator) -> (string, bool) {
	if t == nil {
		return "", false
	}
	e := Event_Buf{t = t, alloc = allocator}
	strings.builder_init_len_cap(&e.b, 0, 256, allocator)
	strings.write_string(&e.b, "+STR\n")
	for i in 0 ..< len(t.docs) {
		di := t.docs[i]
		if .Explicit_Start in di.flags {
			strings.write_string(&e.b, "+DOC ---\n")
		} else {
			strings.write_string(&e.b, "+DOC\n")
		}
		event_write_node(&e, di.root, 2)
		if .Explicit_End in di.flags {
			strings.write_string(&e.b, "-DOC ...\n")
		} else {
			strings.write_string(&e.b, "-DOC\n")
		}
	}
	strings.write_string(&e.b, "-STR\n")
	return strings.to_string(e.b), true
}
