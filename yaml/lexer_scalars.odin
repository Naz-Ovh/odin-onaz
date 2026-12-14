// Quoted, block (| and >), plain, and tag/anchor scalar lexing
// helpers for onaz:yaml.
package yaml

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"

@(private)
Scanner_Cursor :: struct {
	src:    string,
	pos:    int,
	line:   int,
	col:    int,
	alloc:  runtime.Allocator,
}

@(private)
cur_mark :: proc(c: ^Scanner_Cursor) -> Mark {
	return Mark{line = c.line, col = c.col, offset = c.pos}
}

@(private)
cur_eof :: proc(c: ^Scanner_Cursor) -> bool {
	return c.pos >= len(c.src)
}

@(private)
cur_peek :: proc(c: ^Scanner_Cursor, ahead := 0) -> u8 {
	idx := c.pos + ahead
	if idx < 0 || idx >= len(c.src) {
		return 0
	}
	return c.src[idx]
}

@(private)
cur_advance :: proc(c: ^Scanner_Cursor, count := 1) {
	for _ in 0 ..< count {
		if c.pos >= len(c.src) {
			return
		}
		ch := c.src[c.pos]
		c.pos += 1
		if ch == '\n' {
			c.line += 1
			c.col = 1
		} else {
			c.col += 1
		}
	}
}

@(private)
is_ws :: proc(ch: u8) -> bool {
	return ch == ' ' || ch == '\t'
}

@(private)
is_break :: proc(ch: u8) -> bool {
	return ch == '\n' || ch == 0
}

@(private)
is_flow_indicator :: proc(ch: u8) -> bool {
	return ch == ',' || ch == '[' || ch == ']' || ch == '{' || ch == '}'
}

@(private, require_results)
scan_single_quoted :: proc(c: ^Scanner_Cursor) -> (text: string, err: Error) {
	start_mark := cur_mark(c)
	cur_advance(c)
	b := strings.builder_make(context.temp_allocator)
	for !cur_eof(c) {
		ch := cur_peek(c)
		if ch == '\'' {
			if cur_peek(c, 1) == '\'' {
				strings.write_byte(&b, '\'')
				cur_advance(c, 2)
				continue
			}
			cur_advance(c)
			cloned, cerr := strings.clone(strings.to_string(b), c.alloc)
			if cerr != nil {
				return "", Error{kind = .Alloc_Failed, mark = start_mark, message = "out of memory"}
			}
			return cloned, {}
		}
		if ch == '\n' {
			append_folded_newline(c, &b)
			continue
		}
		strings.write_byte(&b, ch)
		cur_advance(c)
	}
	return "", Error{kind = .Unclosed_Quote, mark = start_mark, message = "unclosed single-quoted string"}
}

@(private, require_results)
scan_double_quoted :: proc(c: ^Scanner_Cursor) -> (text: string, err: Error) {
	start_mark := cur_mark(c)
	cur_advance(c)
	b := strings.builder_make(context.temp_allocator)
	for !cur_eof(c) {
		ch := cur_peek(c)
		if ch == '"' {
			cur_advance(c)
			cloned, cerr := strings.clone(strings.to_string(b), c.alloc)
			if cerr != nil {
				return "", Error{kind = .Alloc_Failed, mark = start_mark, message = "out of memory"}
			}
			return cloned, {}
		}
		if ch == '\\' {
			if esc_err := scan_dq_escape(c, &b); esc_err.kind != .None {
				return "", esc_err
			}
			continue
		}
		if ch == '\n' {
			append_folded_newline(c, &b)
			continue
		}
		strings.write_byte(&b, ch)
		cur_advance(c)
	}
	return "", Error{kind = .Unclosed_Quote, mark = start_mark, message = "unclosed double-quoted string"}
}

@(private, require_results)
scan_dq_escape :: proc(c: ^Scanner_Cursor, b: ^strings.Builder) -> Error {
	m := cur_mark(c)
	cur_advance(c)
	if cur_eof(c) {
		return Error{kind = .Bad_Escape, mark = m, message = "unterminated escape sequence"}
	}
	ch := cur_peek(c)
	cur_advance(c)
	switch ch {
	case '0': strings.write_byte(b, 0)
	case 'a': strings.write_byte(b, '\a')
	case 'b': strings.write_byte(b, '\b')
	case 't', '\t': strings.write_byte(b, '\t')
	case 'n': strings.write_byte(b, '\n')
	case 'v': strings.write_byte(b, '\v')
	case 'f': strings.write_byte(b, '\f')
	case 'r': strings.write_byte(b, '\r')
	case 'e': strings.write_byte(b, 0x1b)
	case ' ': strings.write_byte(b, ' ')
	case '"': strings.write_byte(b, '"')
	case '/': strings.write_byte(b, '/')
	case '\\': strings.write_byte(b, '\\')
	case 'N': strings.write_rune(b, 0x0085)
	case '_': strings.write_rune(b, 0x00A0)
	case 'L': strings.write_rune(b, 0x2028)
	case 'P': strings.write_rune(b, 0x2029)
	case '\n':
		for !cur_eof(c) && (cur_peek(c) == ' ' || cur_peek(c) == '\t') {
			cur_advance(c)
		}
	case 'x':
		return write_hex_rune(c, b, 2, m)
	case 'u':
		return write_hex_rune(c, b, 4, m)
	case 'U':
		return write_hex_rune(c, b, 8, m)
	case:
		return Error{kind = .Bad_Escape, mark = m, message = "unknown escape sequence"}
	}
	return {}
}

@(private = "file", require_results)
write_hex_rune :: proc(c: ^Scanner_Cursor, b: ^strings.Builder, digits: int, m: Mark) -> Error {
	val := u32(0)
	for _ in 0 ..< digits {
		ch := cur_peek(c)
		d, ok := hex_nibble(ch)
		if !ok {
			return Error{kind = .Bad_Escape, mark = m, message = "invalid hex unicode escape"}
		}
		val = (val << 4) | d
		cur_advance(c)
	}
	if !utf8.valid_rune(rune(val)) {
		return Error{kind = .Bad_Escape, mark = m, message = "invalid unicode scalar value"}
	}
	strings.write_rune(b, rune(val))
	return {}
}

@(private = "file")
hex_nibble :: proc(ch: u8) -> (u32, bool) {
	if ch >= '0' && ch <= '9' { return u32(ch - '0'), true }
	if ch >= 'a' && ch <= 'f' { return u32(ch - 'a' + 10), true }
	if ch >= 'A' && ch <= 'F' { return u32(ch - 'A' + 10), true }
	return 0, false
}

@(private = "file")
append_folded_newline :: proc(c: ^Scanner_Cursor, b: ^strings.Builder) {
	// Trim trailing inline spaces right before the break.
	raw := strings.to_string(b^)
	trimmed := len(raw)
	for trimmed > 0 && (raw[trimmed - 1] == ' ' || raw[trimmed - 1] == '\t') {
		trimmed -= 1
	}
	if trimmed < len(raw) {
		resize(&b.buf, trimmed)
	}
	cur_advance(c)
	empty_lines := 0
	for {
		for !cur_eof(c) && (cur_peek(c) == ' ' || cur_peek(c) == '\t') {
			cur_advance(c)
		}
		if cur_peek(c) == '\n' {
			empty_lines += 1
			cur_advance(c)
			continue
		}
		break
	}
	if empty_lines == 0 {
		strings.write_byte(b, ' ')
	} else {
		for _ in 0 ..< empty_lines {
			strings.write_byte(b, '\n')
		}
	}
}

@(private, require_results)
scan_block_scalar :: proc(c: ^Scanner_Cursor, folded: bool, parent_indent: int) -> (text: string, err: Error) {
	start_mark := cur_mark(c)
	cur_advance(c)
	chomp, explicit_indent, hdr_err := parse_block_header(c, start_mark)
	if hdr_err.kind != .None {
		return "", hdr_err
	}

	base_indent := (parent_indent + explicit_indent) if explicit_indent > 0 else -1
	raw_lines, trailing_breaks, det_err := collect_block_lines(c, base_indent, start_mark)
	if det_err.kind != .None {
		return "", det_err
	}

	out := format_block_lines(raw_lines, trailing_breaks, folded, chomp)
	cloned, cerr := strings.clone(out, c.alloc)
	if cerr != nil {
		return "", Error{kind = .Alloc_Failed, mark = start_mark, message = "out of memory"}
	}
	return cloned, {}
}

@(private = "file", require_results)
parse_block_header :: proc(c: ^Scanner_Cursor, m: Mark) -> (chomp: u8, explicit_indent: int, err: Error) {
	chomp = 'c'
	for !cur_eof(c) {
		ch := cur_peek(c)
		if ch == '-' || ch == '+' {
			if chomp != 'c' {
				return 0, 0, Error{kind = .Bad_Block_Header, mark = m, message = "duplicate chomping indicator"}
			}
			chomp = ch
			cur_advance(c)
		} else if ch >= '1' && ch <= '9' {
			if explicit_indent != 0 {
				return 0, 0, Error{kind = .Bad_Block_Header, mark = m, message = "duplicate indentation indicator"}
			}
			explicit_indent = int(ch - '0')
			cur_advance(c)
		} else {
			break
		}
	}
	for !cur_eof(c) && is_ws(cur_peek(c)) {
		cur_advance(c)
	}
	if cur_peek(c) == '#' {
		for !cur_eof(c) && cur_peek(c) != '\n' {
			cur_advance(c)
		}
	}
	if !is_break(cur_peek(c)) {
		return 0, 0, Error{kind = .Bad_Block_Header, mark = m, message = "invalid block scalar header"}
	}
	if cur_peek(c) == '\n' {
		cur_advance(c)
	}
	return chomp, explicit_indent, {}
}

@(private = "file")
Block_Line :: struct {
	text:      string,
	is_blank:  bool,
	indented:  bool,
}

@(private = "file", require_results)
collect_block_lines :: proc(c: ^Scanner_Cursor, base_indent: int, m: Mark) -> (lines: []Block_Line, trailing_breaks: int, err: Error) {
	eff_indent := base_indent
	max_blank_spaces := 0
	all_lines := make([dynamic]Block_Line, 0, 16, context.temp_allocator)

	for !cur_eof(c) {
		spaces := 0
		for cur_peek(c, spaces) == ' ' {
			spaces += 1
		}
		after := cur_peek(c, spaces)
		if after == '\n' || after == 0 {
			if eff_indent > 0 && spaces > eff_indent {
				cur_advance(c, spaces)
				append(&all_lines, Block_Line{text = c.src[c.pos - (spaces - eff_indent):c.pos], is_blank = false, indented = true})
			} else {
				if eff_indent < 0 && spaces > max_blank_spaces {
					max_blank_spaces = spaces
				}
				cur_advance(c, spaces)
				append(&all_lines, Block_Line{is_blank = true})
			}
			if cur_peek(c) == '\n' {
				cur_advance(c)
			}
			continue
		}
		if eff_indent < 0 {
			if spaces < max_blank_spaces {
				return nil, 0, Error{kind = .Bad_Indent, mark = m, message = "leading blank line indented more than block scalar"}
			}
			if spaces == 0 && (after == '-' || after == '.') && (is_doc_marker_at(c, 0, "---") || is_doc_marker_at(c, 0, "...")) {
				break
			}
			eff_indent = max(1, spaces)
		}
		if spaces < eff_indent {
			break
		}
		cur_advance(c, eff_indent)
		line_start := c.pos
		for !cur_eof(c) && cur_peek(c) != '\n' {
			cur_advance(c)
		}
		line_str := c.src[line_start:c.pos]
		more_indented := len(line_str) > 0 && (line_str[0] == ' ' || line_str[0] == '\t')
		append(&all_lines, Block_Line{text = line_str, is_blank = false, indented = more_indented})
		if cur_peek(c) == '\n' {
			cur_advance(c)
		}
	}

	last_nonblank := len(all_lines) - 1
	for last_nonblank >= 0 && all_lines[last_nonblank].is_blank {
		last_nonblank -= 1
	}
	if last_nonblank < 0 {
		return nil, len(all_lines), {}
	}
	trailing := len(all_lines) - 1 - last_nonblank + 1
	return all_lines[:last_nonblank + 1], trailing, {}
}

@(private = "file")
format_block_lines :: proc(lines: []Block_Line, trailing_breaks: int, folded: bool, chomp: u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	if !folded {
		for l, idx in lines {
			if idx > 0 {
				strings.write_byte(&b, '\n')
			}
			if !l.is_blank {
				strings.write_string(&b, l.text)
			}
		}
	} else {
		i := 0
		for i < len(lines) {
			l := lines[i]
			if l.is_blank {
				strings.write_byte(&b, '\n')
				i += 1
				continue
			}
			strings.write_string(&b, l.text)
			if i + 1 < len(lines) {
				next := lines[i + 1]
				if next.is_blank {
					if l.indented {
						strings.write_byte(&b, '\n')
					}
				} else if l.indented || next.indented {
					strings.write_byte(&b, '\n')
				} else {
					strings.write_byte(&b, ' ')
				}
			}
			i += 1
		}
	}

	if len(lines) == 0 {
		if chomp == '+' {
			for _ in 0 ..< trailing_breaks {
				strings.write_byte(&b, '\n')
			}
		}
		return strings.to_string(b)
	}
	switch chomp {
	case '-':
	case '+':
		for _ in 0 ..< trailing_breaks {
			strings.write_byte(&b, '\n')
		}
	case:
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(private)
is_doc_marker_at :: proc(c: ^Scanner_Cursor, col_offset: int, marker: string) -> bool {
	if c.pos + col_offset + len(marker) > len(c.src) {
		return false
	}
	for i in 0 ..< len(marker) {
		if c.src[c.pos + col_offset + i] != marker[i] {
			return false
		}
	}
	after := cur_peek(c, col_offset + len(marker))
	return after == 0 || after == ' ' || after == '\t' || after == '\n'
}

@(private, require_results)
scan_plain_scalar :: proc(c: ^Scanner_Cursor, flow_level: int, min_indent: int, start_mark: Mark) -> (text: string, err: Error) {
	b := strings.builder_make(context.temp_allocator)
	line_b := strings.builder_make(context.temp_allocator)
	pending_newlines := 0

	for !cur_eof(c) {
		if c.col == 1 && (is_doc_marker_at(c, 0, "---") || is_doc_marker_at(c, 0, "...")) {
			break
		}
		strings.builder_reset(&line_b)
		line_spaces := 0
		for !cur_eof(c) {
			ch := cur_peek(c)
			if ch == '\n' {
				break
			}
			if ch == '#' && (strings.builder_len(line_b) > 0 && is_ws(cur_peek(c, -1)) || c.pos == start_mark.offset) {
				break
			}
			if ch == ':' && is_plain_value_sep(cur_peek(c, 1), flow_level) {
				break
			}
			if flow_level > 0 && is_flow_indicator(ch) {
				break
			}
			if is_ws(ch) {
				line_spaces += 1
				strings.write_byte(&line_b, ch)
				cur_advance(c)
				continue
			}
			strings.write_byte(&line_b, ch)
			cur_advance(c)
		}
		chunk := strings.trim_right(strings.to_string(line_b), " \t")
		if len(chunk) > 0 {
			if strings.builder_len(b) > 0 {
				if pending_newlines <= 1 {
					strings.write_byte(&b, ' ')
				} else {
					for _ in 0 ..< (pending_newlines - 1) {
						strings.write_byte(&b, '\n')
					}
				}
			}
			strings.write_string(&b, chunk)
			pending_newlines = 0
		}
		if cur_peek(c) != '\n' {
			break
		}
		// Look ahead across newlines/spaces to check if plain scalar continues.
		saved := c^
		nl_count := 0
		for !cur_eof(c) {
			if cur_peek(c) == '\n' {
				nl_count += 1
				cur_advance(c)
				for cur_peek(c) == ' ' {
					cur_advance(c)
				}
				continue
			}
			break
		}
		if cur_eof(c) || c.col - 1 < min_indent || c.col == 1 && (is_doc_marker_at(c, 0, "---") || is_doc_marker_at(c, 0, "...")) {
			c^ = saved
			break
		}
		next_ch := cur_peek(c)
		if next_ch == '#' || (flow_level > 0 && is_flow_indicator(next_ch)) || is_plain_stop_starter(c, next_ch) {
			c^ = saved
			break
		}
		pending_newlines += nl_count
	}
	cloned, cerr := strings.clone(strings.to_string(b), c.alloc)
	if cerr != nil {
		return "", Error{kind = .Alloc_Failed, mark = start_mark, message = "out of memory"}
	}
	return cloned, {}
}

@(private = "file")
is_plain_value_sep :: proc(next_ch: u8, flow_level: int) -> bool {
	if next_ch == 0 || next_ch == ' ' || next_ch == '\t' || next_ch == '\n' {
		return true
	}
	return flow_level > 0 && is_flow_indicator(next_ch)
}

@(private = "file")
is_plain_stop_starter :: proc(c: ^Scanner_Cursor, ch: u8) -> bool {
	if ch == ':' || ch == '-' || ch == '?' {
		nx := cur_peek(c, 1)
		if nx == 0 || nx == ' ' || nx == '\t' || nx == '\n' {
			return true
		}
	}
	return false
}
