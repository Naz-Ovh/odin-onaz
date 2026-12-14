// Block, quoted, and plain scalar token scanners for onaz:encoding/yaml,
// ported from cyaml's cyaml_parser.c.
package yaml

@(private, require_results)
parse_block_scalar_header :: proc(s: ^Scanner) -> (chomp: Chomp, explicit_indent: int, ok: bool) {
	chomp = .Clip
	seen_blank := false
	for s_peek(s) != 0 && !is_break(s_peek(s)) {
		c := s_peek(s)
		if c == '-' {
			chomp = .Strip
			s_skip(s)
		} else if c == '+' {
			chomp = .Keep
			s_skip(s)
		} else if c >= '1' && c <= '9' {
			explicit_indent = int(c - '0')
			s_skip(s)
		} else if is_white(c) {
			seen_blank = true
			s_skip(s)
		} else if c == '#' {
			if !seen_blank {
				set_synerr(s, .Comment_Ws)
				return .Clip, 0, false
			}
			skip_comment(s)
			break
		} else {
			break
		}
	}
	if !is_break(s_peek(s)) && s_peek(s) != 0 {
		set_synerr(s, .Invalid_Block_Header)
		return .Clip, 0, false
	}
	if is_break(s_peek(s)) {
		skip_line(s)
	}
	return chomp, explicit_indent, true
}

@(private, require_results)
detect_block_scalar_indent :: proc(s: ^Scanner, explicit_indent: int) -> (block_indent: int, ok: bool) {
	if explicit_indent > 0 {
		return s.indent + explicit_indent, true
	}
	block_indent = s.indent + 1
	max_empty_spaces := 0
	found_content := false
	save_pos, save_line, save_col := s.pos, s.line, s.col

	for s_peek(s) != 0 {
		spaces := 0
		for s_peek(s) == ' ' {
			s_skip(s)
			spaces += 1
		}
		if is_break(s_peek(s)) {
			if spaces > max_empty_spaces {
				max_empty_spaces = spaces
			}
			skip_line(s)
			continue
		}
		if s_peek(s) == 0 {
			break
		}
		if spaces > s.indent {
			block_indent = spaces
			found_content = true
		}
		break
	}
	s.pos, s.line, s.col = save_pos, save_line, save_col

	if found_content && max_empty_spaces > block_indent {
		set_synerr(s, .Leading_Spaces)
		return 0, false
	}
	return block_indent, true
}

@(private)
Block_Scan_State :: struct {
	block_indent:    int,
	content_start:   int,
	content_end:     int,
	first_line:      bool,
	leading_breaks:  int,
	trailing_breaks: int,
}

@(private, require_results)
scan_block_content :: proc(s: ^Scanner, block_indent: int) -> (st: Block_Scan_State, ok: bool) {
	st = Block_Scan_State{block_indent = block_indent, first_line = true}
	for s_peek(s) != 0 {
		indent_spaces := 0
		for s_peek(s) == ' ' && indent_spaces < block_indent {
			s_skip(s)
			indent_spaces += 1
		}
		if indent_spaces < block_indent {
			if is_break(s_peek(s)) || s_peek(s) == 0 {
				if st.first_line {
					st.leading_breaks += 1
				} else {
					st.trailing_breaks += 1
				}
				if is_break(s_peek(s)) {
					skip_line(s)
				}
				continue
			}
			if s_peek(s) == '\t' {
				set_synerr(s, .Tab_Indent)
				return {}, false
			}
			if indent_spaces == 0 && (is_doc_start(s) || is_doc_end(s)) {
				break
			}
			s.pos -= indent_spaces
			s.col -= u32(indent_spaces)
			break
		}
		if s.col == 1 && (is_doc_start(s) || is_doc_end(s)) {
			s.pos -= indent_spaces
			s.col -= u32(indent_spaces)
			break
		}
		if is_break(s_peek(s)) {
			if st.first_line {
				st.leading_breaks += 1
			} else {
				st.trailing_breaks += 1
			}
			skip_line(s)
			continue
		}
		if s_peek(s) == 0 {
			break
		}
		line_start := s.pos
		has_content := false
		for s_peek(s) != 0 && !is_break(s_peek(s)) {
			c := s_peek(s)
			if c != ' ' {
				has_content = true
			}
			if is_ascii(c) {
				s_skip(s)
			} else if !skip_utf8(s) {
				return {}, false
			}
		}
		if !has_content && st.first_line {
			st.leading_breaks += 1
			if is_break(s_peek(s)) {
				skip_line(s)
			}
			continue
		}
		st.trailing_breaks = 0
		if st.first_line {
			st.content_start = line_start - block_indent
			st.first_line = false
		}
		st.content_end = s.pos
		if is_break(s_peek(s)) {
			st.trailing_breaks = 1
			skip_line(s)
		} else if s_peek(s) == 0 {
			st.trailing_breaks = 1
		}
	}
	if st.first_line {
		st.trailing_breaks = st.leading_breaks
		st.leading_breaks = 0
	}
	return st, true
}

@(private, require_results)
fetch_block_scalar :: proc(s: ^Scanner, literal: bool) -> bool {
	if !remove_simple_key(s) {
		return false
	}
	s.flags += {.Simple_Key_Allowed, .Content_Seen}
	start_line, start_col := s.line, s.col
	s_skip(s)

	chomp, explicit_indent, hok := parse_block_scalar_header(s)
	if !hok {
		return false
	}
	block_indent, dok := detect_block_scalar_indent(s, explicit_indent)
	if !dok {
		return false
	}
	st, cok := scan_block_content(s, block_indent)
	if !cok {
		return false
	}
	return enqueue_token(s, Scan_Token{
		kind            = .Scalar,
		span            = Span{
			off        = u32(st.content_start),
			len        = u32(st.content_end - st.content_start),
			start_line = start_line,
			start_col  = start_col,
			end_line   = s.line,
			end_col    = s.col,
		},
		style           = .Literal if literal else .Folded,
		chomp           = chomp,
		indent          = u8(block_indent),
		leading_breaks  = u8(st.leading_breaks),
		trailing_breaks = u8(st.trailing_breaks),
	})
}

@(private, require_results)
scan_double_escape :: proc(s: ^Scanner) -> bool {
	s_skip(s)
	esc := s_peek(s)
	switch esc {
	case '0', 'a', 'b', 't', 'n', 'v', 'f', 'r', 'e', ' ', '"', '/', '\\', 'N', '_', 'L', 'P', '\t':
		s_skip(s)
		return true
	case 'x':
		s_skip(s)
		for _ in 0 ..< 2 {
			if s_peek(s) != 0 {
				s_skip(s)
			}
		}
		return true
	case 'u':
		s_skip(s)
		for _ in 0 ..< 4 {
			if s_peek(s) != 0 {
				s_skip(s)
			}
		}
		return true
	case 'U':
		s_skip(s)
		for _ in 0 ..< 8 {
			if s_peek(s) != 0 {
				s_skip(s)
			}
		}
		return true
	}
	if is_break(esc) {
		skip_line(s)
		return true
	}
	set_synerr(s, .Invalid_Escape)
	return false
}

@(private, require_results)
check_quoted_newline :: proc(s: ^Scanner, quote: u8) -> bool {
	skip_line(s)
	i := 0
	for s_peek_at(s, i) == ' ' {
		i += 1
	}
	next_col := int(s.col) - 1 + i
	next := s_peek_at(s, i)
	if next_col <= s.indent && next != 0 && !is_break(next) && next != quote {
		set_synerr(s, .Tab_Indent if next == '\t' else .Multiline_Indent)
		return false
	}
	if s.col == 1 && (is_doc_start(s) || is_doc_end(s)) {
		set_synerr(s, .Doc_Marker_In_Scalar)
		return false
	}
	return true
}

@(private, require_results)
fetch_flow_scalar :: proc(s: ^Scanner, single: bool) -> bool {
	if !save_simple_key(s) {
		return false
	}
	s.flags -= {.Simple_Key_Allowed}
	s.flags += {.Content_Seen}
	quote := u8('\'') if single else u8('"')
	line, col := s.line, s.col
	start := s.pos
	s_skip(s)

	for s_peek(s) != 0 {
		c := s_peek(s)
		if c == quote {
			if single && s_peek_at(s, 1) == '\'' {
				s_skip(s)
				s_skip(s)
				continue
			}
			break
		}
		if c == '\\' && !single {
			if !scan_double_escape(s) {
				return false
			}
		} else if is_break(c) {
			if !check_quoted_newline(s, quote) {
				return false
			}
		} else if !skip_utf8(s) {
			return false
		}
	}

	if s_peek(s) != quote {
		set_synerr(s, .Unterminated_Scalar)
		return false
	}
	s_skip(s)
	if s_peek(s) == '#' {
		set_synerr(s, .Comment_Ws)
		return false
	}
	s.adjacent_value_allowed_at = s.pos
	s.has_adjacent_value_mark = true
	if s.flow_level > 0 {
		s.flags += {.Json_Key_Pending}
	}
	return enqueue_token(s, Scan_Token{
		kind  = .Scalar,
		span  = Span{
			off        = u32(start + 1),
			len        = u32(s.pos - start - 2),
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
		style = .Single if single else .Double,
	})
}

@(private, require_results)
plain_continue_flow :: proc(s: ^Scanner, save_pos: int, save_line, save_col: u32) -> bool {
	saw_comment := false
	for s_peek(s) != 0 {
		for s_peek(s) == ' ' || s_peek(s) == '\t' {
			s_skip(s)
		}
		if s_peek(s) == '#' {
			skip_comment(s)
			saw_comment = true
		}
		if is_break(s_peek(s)) {
			skip_line(s)
			continue
		}
		break
	}
	if saw_comment {
		s.pos, s.line, s.col = save_pos, save_line, save_col
		return false
	}
	nc := s_peek(s)
	if nc == 0 || is_flow(nc) || (nc == ':' && is_blankz(s_peek_at(s, 1))) {
		s.pos, s.line, s.col = save_pos, save_line, save_col
		return false
	}
	return true
}

@(private, require_results)
fetch_plain_scalar :: proc(s: ^Scanner) -> bool {
	if !save_simple_key(s) {
		return false
	}
	s.flags -= {.Simple_Key_Allowed}
	s.flags += {.Content_Seen}
	line, col := s.line, s.col
	start := s.pos
	end := s.pos
	base_indent := s.indent

	for {
		for s_peek(s) != 0 && !is_break(s_peek(s)) {
			c := s_peek(s)
			if c == '#' && s.pos > start && is_white(s.src[s.pos - 1]) {
				break
			}
			if c == ':' && is_blankz(s_peek_at(s, 1)) {
				break
			}
			if s.flow_level > 0 && ((c == ':' && is_flow(s_peek_at(s, 1))) || is_flow(c)) {
				break
			}
			if is_ascii(c) {
				s_skip(s)
			} else if !skip_utf8(s) {
				return false
			}
			if !is_white(c) {
				end = s.pos
			}
		}
		if !is_break(s_peek(s)) {
			break
		}
		save_pos, save_line, save_col := s.pos, s.line, s.col
		skip_line(s)
		if s.flow_level > 0 {
			if !plain_continue_flow(s, save_pos, save_line, save_col) {
				break
			}
			continue
		}
		for is_break(s_peek(s)) {
			skip_line(s)
		}
		spaces := 0
		for s_peek(s) == ' ' {
			s_skip(s)
			spaces += 1
		}
		if spaces <= base_indent || s_peek(s) == 0 || is_doc_start(s) || is_doc_end(s) {
			s.pos, s.line, s.col = save_pos, save_line, save_col
			break
		}
	}

	for end > start && is_white(s.src[end - 1]) {
		end -= 1
	}
	return enqueue_token(s, Scan_Token{
		kind  = .Scalar,
		span  = Span{
			off        = u32(start),
			len        = u32(end - start),
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
		style = .Plain,
	})
}
