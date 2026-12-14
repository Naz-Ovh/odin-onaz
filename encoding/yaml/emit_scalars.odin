// Scalar style heuristics, quoting rules, and literal/folded block writers
// for onaz:encoding/yaml, ported from cyaml's cyaml_emitter.c.
package yaml

import "base:runtime"
import "core:strings"

@(private)
Emitter :: struct {
	b:           strings.Builder,
	opts:        Emit_Opts,
	doc:         ^Document,
	is_dump:     bool,
	comment_idx: int,
	last_line:   u32,
	alloc:       runtime.Allocator,
}

@(private)
emit_last :: proc(e: ^Emitter) -> u8 {
	n := strings.builder_len(e.b)
	return e.b.buf[n - 1] if n > 0 else 0
}

@(private)
emit_prev :: proc(e: ^Emitter) -> u8 {
	n := strings.builder_len(e.b)
	return e.b.buf[n - 2] if n > 1 else 0
}

@(private)
emit_needs_nl :: proc(e: ^Emitter) -> bool {
	return strings.builder_len(e.b) > 0 && emit_last(e) != '\n'
}

@(private)
emit_indent :: proc(e: ^Emitter, depth: int) {
	n := depth * int(e.opts.indent)
	for _ in 0 ..< n {
		strings.write_byte(&e.b, ' ')
	}
}

@(private, require_results)
needs_structural_quoting :: proc(s: string) -> bool {
	if len(s) == 0 {
		return true
	}
	first := s[0]
	second := s[1] if len(s) > 1 else u8(0)
	if is_white(first) || is_white(s[len(s) - 1]) {
		return true
	}
	if is_flow(first) {
		return true
	}
	if (first == '-' || first == ':' || first == '?') && is_blankz(second) {
		return true
	}
	if len(s) >= 3 && (s[:3] == "---" || s[:3] == "...") {
		return true
	}
	switch first {
	case '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`':
		return true
	}
	if s[len(s) - 1] == ':' {
		return true
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if is_break(c) || c == 0x7F || (c < 0x20 && c != '\t') {
			return true
		}
		if c == '#' && i > 0 && is_white(s[i - 1]) {
			return true
		}
		if c == ':' && i + 1 < len(s) && is_white(s[i + 1]) {
			return true
		}
	}
	return false
}

@(private, require_results)
needs_quoting_ex :: proc(s: string, tag_len: u32) -> bool {
	if needs_structural_quoting(s) {
		return true
	}
	if tag_len == 0 && resolve_plain_scalar(s) != .String {
		return true
	}
	return false
}

@(private, require_results)
can_be_single :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		c := s[i]
		if c < 0x20 && c != '\t' && c != '\n' && c != '\r' {
			return false
		}
	}
	return true
}

@(private)
emit_double_quoted :: proc(e: ^Emitter, s: string) {
	strings.write_byte(&e.b, '"')
	pos := 0
	for pos < len(s) {
		cp, consumed := utf8_decode(s[pos:])
		if consumed <= 0 || cp == CP_INVALID {
			write_escape(&e.b, rune(s[pos]))
			pos += 1
			continue
		}
		if cp == '"' {
			strings.write_string(&e.b, `\"`)
		} else if !write_escape(&e.b, cp) {
			if e.is_dump && i32(cp) > 0x7F {
				write_unicode_escape(&e.b, cp)
			} else {
				strings.write_string(&e.b, s[pos : pos + consumed])
			}
		}
		pos += consumed
	}
	strings.write_byte(&e.b, '"')
}

@(private)
emit_single_quoted :: proc(e: ^Emitter, s: string, depth: int) {
	strings.write_byte(&e.b, '\'')
	pos := 0
	prev_was_nl := false
	for pos < len(s) {
		cp, consumed := utf8_decode(s[pos:])
		if consumed <= 0 || cp == CP_INVALID {
			strings.write_byte(&e.b, s[pos])
			prev_was_nl = false
			pos += 1
			continue
		}
		if cp == '\'' {
			strings.write_string(&e.b, "''")
			prev_was_nl = false
		} else if cp == '\n' {
			strings.write_string(&e.b, "\n" if prev_was_nl else "\n\n")
			next_pos := pos + consumed
			if next_pos >= len(s) || s[next_pos] != '\n' {
				emit_indent(e, depth if depth > 0 else 1)
			}
			prev_was_nl = true
		} else {
			strings.write_string(&e.b, s[pos : pos + consumed])
			prev_was_nl = false
		}
		pos += consumed
	}
	strings.write_byte(&e.b, '\'')
}

@(private, require_results)
block_needs_indicator :: proc(e: ^Emitter, s: string, leading_breaks: u8) -> bool {
	if len(s) == 0 {
		return false
	}
	pos := 0
	for pos < len(s) && is_break(s[pos]) {
		pos += 1
	}
	if pos >= len(s) {
		return false
	}
	if s[pos] == ' ' {
		return true
	}
	if pos > 0 && s[pos] == '#' {
		return true
	}
	if pos > 0 && leading_breaks == 0 {
		return true
	}
	if e.is_dump && pos >= 2 {
		return true
	}
	return false
}

@(private)
emit_literal :: proc(e: ^Emitter, s: string, n: ^Node, depth: int) {
	in_map_val := emit_prev(e) == ':' && emit_last(e) == ' '
	strings.write_byte(&e.b, '|')

	trailing := 0
	clen := len(s)
	for clen > 0 && is_break(s[clen - 1]) {
		clen -= 1
		trailing += 1
	}
	empty_content := clen == 0
	need_ind := (len(s) > 0 && block_needs_indicator(e, s, n.leading_breaks)) ||
		(empty_content && n.chomp == .Keep && in_map_val)
	if need_ind {
		strings.write_byte(&e.b, '0' + e.opts.indent)
	}
	emitted_keep := false
	if n.chomp == .Strip {
		strings.write_byte(&e.b, '-')
	} else if n.chomp == .Keep && (empty_content || trailing >= 2) {
		strings.write_byte(&e.b, '+')
		emitted_keep = true
	}
	strings.write_byte(&e.b, '\n')

	body := s[:clen]
	content_depth := depth if depth > 0 else 1
	pos := 0
	for pos < len(body) {
		line_start := pos
		for pos < len(body) && !is_break(body[pos]) {
			pos += 1
		}
		if pos > line_start {
			emit_indent(e, content_depth)
			strings.write_string(&e.b, body[line_start:pos])
		}
		if pos < len(body) {
			strings.write_byte(&e.b, '\n')
			if body[pos] == '\r' && pos + 1 < len(body) && body[pos + 1] == '\n' {
				pos += 2
			} else {
				pos += 1
			}
		}
	}
	if emitted_keep {
		if empty_content {
			breaks := int(n.leading_breaks) if n.trailing_breaks == 0 else int(n.trailing_breaks)
			for _ in 0 ..< breaks {
				strings.write_byte(&e.b, '\n')
			}
		} else if n.trailing_breaks >= 2 {
			for _ in 1 ..< int(n.trailing_breaks) {
				strings.write_byte(&e.b, '\n')
			}
		}
	}
}

@(private)
emit_folded :: proc(e: ^Emitter, s: string, n: ^Node, depth: int) {
	strings.write_byte(&e.b, '>')
	trailing := 0
	clen := len(s)
	for clen > 0 && is_break(s[clen - 1]) {
		clen -= 1
		trailing += 1
	}
	empty_content := clen == 0
	if block_needs_indicator(e, s, n.leading_breaks) {
		strings.write_byte(&e.b, '0' + e.opts.indent)
	}
	if n.chomp == .Strip {
		strings.write_byte(&e.b, '-')
	} else if n.chomp == .Keep && (empty_content || trailing >= 2) {
		strings.write_byte(&e.b, '+')
	}
	strings.write_byte(&e.b, '\n')

	body := s[:clen]
	content_depth := depth if depth > 0 else 1
	pos := 0
	for pos < len(body) {
		line_start := pos
		for pos < len(body) && !is_break(body[pos]) {
			pos += 1
		}
		had_content := pos > line_start
		more_indented := had_content && body[line_start] == ' '
		if had_content {
			emit_indent(e, content_depth)
			strings.write_string(&e.b, body[line_start:pos])
		}
		if pos < len(body) {
			break_count := 0
			for pos < len(body) && is_break(body[pos]) {
				if body[pos] == '\r' && pos + 1 < len(body) && body[pos + 1] == '\n' {
					pos += 2
				} else {
					pos += 1
				}
				break_count += 1
			}
			next_more := pos < len(body) && body[pos] == ' '
			newlines := break_count
			if had_content && !more_indented && !next_more {
				newlines += 1
			}
			for _ in 0 ..< newlines {
				strings.write_byte(&e.b, '\n')
			}
		}
	}
	if n.chomp == .Keep && trailing >= 2 {
		for _ in 1 ..< trailing {
			strings.write_byte(&e.b, '\n')
		}
	}
}

@(private)
emit_scalar :: proc(e: ^Emitter, n: ^Node, depth: int) {
	s, ok := scalar_string(e.doc, n, e.alloc)
	defer delete(s, e.alloc)
	if !ok {
		strings.write_string(&e.b, `""`)
		return
	}
	style := n.style
	emit_str := s
	switch style {
	case .Plain:
		sk := resolve_scalar_kind(e.doc, n)
		if n.tag.len == 0 && sk != .String {
			if sk == .Null {
				emit_str = "null"
			} else if needs_structural_quoting(s) {
				style = .Double
			}
		} else if needs_quoting_ex(s, n.tag.len) {
			style = .Double
			if len(s) >= 3 && (s[:3] == "---" || s[:3] == "...") && can_be_single(s) {
				style = .Single
			}
		}
	case .Single:
		if !can_be_single(s) {
			style = .Double
		}
	case .Double:
	case .Literal, .Folded:
		if len(s) == 0 {
			style = .Double
		} else if n.chomp != .Keep {
			clen := len(s)
			for clen > 0 && s[clen - 1] == '\n' {
				clen -= 1
			}
			if clen > 0 && is_white(s[clen - 1]) {
				style = .Double
			}
		}
	}
	switch style {
	case .Double:
		emit_double_quoted(e, emit_str)
	case .Single:
		emit_single_quoted(e, emit_str, depth)
	case .Literal:
		emit_literal(e, emit_str, n, depth)
	case .Folded:
		emit_folded(e, emit_str, n, depth)
	case .Plain:
		strings.write_string(&e.b, emit_str)
	}
}
