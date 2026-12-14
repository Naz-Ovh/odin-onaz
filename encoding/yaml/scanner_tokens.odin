// Structural token fetchers and main scanner dispatch loop for onaz:encoding/yaml,
// ported from cyaml's cyaml_parser.c.
package yaml

@(private, require_results)
fetch_stream_start :: proc(s: ^Scanner) -> bool {
	if s.pos == 0 && is_bom_at(s) {
		skip_bom(s)
	}
	s.indent = -1
	s.flags += {.Simple_Key_Allowed, .Stream_Start_Produced}
	append(&s.simple_keys, Simple_Key{})
	return enqueue_token(s, Scan_Token{
		kind = .Stream_Start,
		span = Span{
			off        = u32(s.pos),
			start_line = s.line,
			start_col  = s.col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_stream_end :: proc(s: ^Scanner) -> bool {
	if s.col != 1 {
		s.col = 1
		s.line += 1
	}
	if !unroll_indent(s, -1) || !remove_simple_key(s) {
		return false
	}
	s.flags -= {.Simple_Key_Allowed}
	return enqueue_token(s, Scan_Token{
		kind = .Stream_End,
		span = Span{
			off        = u32(s.pos),
			start_line = s.line,
			start_col  = s.col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
parse_yaml_directive :: proc(s: ^Scanner) -> bool {
	if .Yaml_Directive_Seen in s.flags {
		set_synerr(s, .Dup_Yaml_Directive)
		return false
	}
	s.flags += {.Yaml_Directive_Seen}
	for !s_eof(s) && is_white(s_peek(s)) {
		s_skip(s)
	}
	major, minor: u32
	major_digits, minor_digits: int
	for !s_eof(s) && is_digit(s_peek(s)) {
		if major <= 255 {
			major = major * 10 + u32(s_peek(s) - '0')
		}
		major_digits += 1
		s_skip(s)
	}
	if s_eof(s) || s_peek(s) != '.' || major_digits == 0 {
		set_synerr(s, .Invalid_Yaml_Version)
		return false
	}
	s_skip(s)
	for !s_eof(s) && is_digit(s_peek(s)) {
		if minor <= 255 {
			minor = minor * 10 + u32(s_peek(s) - '0')
		}
		minor_digits += 1
		s_skip(s)
	}
	if minor_digits == 0 || major != 1 || minor > 255 {
		set_synerr(s, .Invalid_Yaml_Version)
		return false
	}
	if s.doc != nil {
		s.doc.version = Version_Tag{major = u8(major), minor = u8(minor)}
		s.doc.flags += {.Has_Yaml_Directive}
	}
	if !s_eof(s) && s_peek(s) == '#' {
		set_synerr(s, .Comment_Ws)
		return false
	}
	for !s_eof(s) && is_white(s_peek(s)) {
		s_skip(s)
	}
	if !skip_comment(s) {
		return false
	}
	if !s_eof(s) && !is_break(s_peek(s)) {
		set_synerr(s, .Extra_Directive_Content)
		return false
	}
	return true
}

@(private, require_results)
parse_tag_directive :: proc(s: ^Scanner) -> bool {
	for !s_eof(s) && is_white(s_peek(s)) {
		s_skip(s)
	}
	handle_start := s.pos
	for !is_blank_or_eof(s, 0) {
		c := s_peek(s)
		if is_ascii(c) {
			if !is_valid_ascii_nb(c) {
				set_synerr(s, .Invalid_Char)
				return false
			}
			s_skip(s)
		} else if !skip_utf8(s) {
			return false
		}
	}
	handle_len := s.pos - handle_start

	for !s_eof(s) && is_white(s_peek(s)) {
		s_skip(s)
	}
	prefix_start := s.pos
	for !is_blank_or_eof(s, 0) {
		c := s_peek(s)
		if is_ascii(c) {
			if !is_valid_ascii_nb(c) {
				set_synerr(s, .Invalid_Char)
				return false
			}
			s_skip(s)
		} else if !skip_utf8(s) {
			return false
		}
	}
	prefix_len := s.pos - prefix_start

	if s.doc != nil && int(s.doc.tag_count) < MAX_TAG_DIRECTIVES {
		s.doc.tags[s.doc.tag_count] = Tag_Directive{
			handle = Span{off = u32(handle_start), len = u32(handle_len)},
			prefix = Span{off = u32(prefix_start), len = u32(prefix_len)},
		}
		s.doc.tag_count += 1
	}
	for !s_eof(s) && is_white(s_peek(s)) {
		s_skip(s)
	}
	if !skip_comment(s) {
		return false
	}
	if !s_eof(s) && !is_break(s_peek(s)) {
		set_synerr(s, .Extra_Directive_Content)
		return false
	}
	return true
}

@(private, require_results)
fetch_directive :: proc(s: ^Scanner) -> bool {
	if .Content_Seen in s.flags {
		set_synerr(s, .Directive_After_Content)
		return false
	}
	if !unroll_indent(s, -1) || !remove_simple_key(s) {
		return false
	}
	s.flags -= {.Simple_Key_Allowed}
	s.flags += {.Directive_Seen}
	if s.doc != nil {
		s.doc.flags += {.Has_Directive}
	}
	s_skip(s)
	name_start := s.pos
	for !is_blank_or_eof(s, 0) {
		c := s_peek(s)
		if is_ascii(c) && !is_valid_ascii_nb(c) {
			set_synerr(s, .Invalid_Char)
			return false
		}
		s_skip(s)
	}
	name := s.src[name_start:s.pos]
	if name == "YAML" {
		if !parse_yaml_directive(s) {
			return false
		}
	} else if name == "TAG" {
		if !parse_tag_directive(s) {
			return false
		}
	}
	for !s_eof(s) && !is_break(s_peek(s)) {
		c := s_peek(s)
		if is_ascii(c) {
			if !is_valid_ascii_nb(c) {
				set_synerr(s, .Invalid_Char)
				return false
			}
			s_skip(s)
		} else if !skip_utf8(s) {
			return false
		}
	}
	if !s_eof(s) && is_break(s_peek(s)) {
		skip_line(s)
	}
	return true
}

@(private, require_results)
fetch_doc_indicator :: proc(s: ^Scanner, kind: Scan_Token_Kind) -> bool {
	if !unroll_indent(s, -1) || !remove_simple_key(s) {
		return false
	}
	s.flags -= {.Simple_Key_Allowed}
	line, col := s.line, s.col
	s_skip(s)
	s_skip(s)
	s_skip(s)

	tab_sep := kind == .Doc_Start && !s_eof(s) && s_peek(s) == '\t'
	if kind == .Doc_End {
		s.flags -= {.Content_Seen, .Yaml_Directive_Seen}
		for !s_eof(s) && is_white(s_peek(s)) {
			s_skip(s)
		}
		if !skip_comment(s) {
			return false
		}
		if !s_eof(s) && !is_break(s_peek(s)) {
			set_synerr(s, .Invalid_Doc_End)
			return false
		}
	} else {
		s.flags += {.Content_Seen}
	}
	return enqueue_token(s, Scan_Token{
		kind    = kind,
		span    = Span{
			off        = u32(s.pos - 3),
			len        = 3,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
		tab_sep = tab_sep,
	})
}

@(private, require_results)
fetch_flow_collection_start :: proc(s: ^Scanner, kind: Scan_Token_Kind) -> bool {
	if !save_simple_key(s) {
		return false
	}
	if !increase_flow_level(s) {
		return false
	}
	s.flags += {.Simple_Key_Allowed, .Content_Seen}
	line, col := s.line, s.col
	start := s.pos
	s_skip(s)
	return enqueue_token(s, Scan_Token{
		kind = kind,
		span = Span{
			off        = u32(start),
			len        = 1,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_flow_collection_end :: proc(s: ^Scanner, kind: Scan_Token_Kind) -> bool {
	if !remove_simple_key(s) {
		return false
	}
	decrease_flow_level(s)
	s.flags -= {.Simple_Key_Allowed}
	line, col := s.line, s.col
	start := s.pos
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
		kind = kind,
		span = Span{
			off        = u32(start),
			len        = 1,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_flow_entry :: proc(s: ^Scanner) -> bool {
	if !remove_simple_key(s) {
		return false
	}
	s.flags += {.Simple_Key_Allowed}
	s.flags -= {.Json_Key_Pending}
	line, col := s.line, s.col
	start := s.pos
	s_skip(s)
	if s_peek(s) == '#' {
		set_synerr(s, .Comment_Ws)
		return false
	}
	return enqueue_token(s, Scan_Token{
		kind = .Flow_Entry,
		span = Span{
			off        = u32(start),
			len        = 1,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
check_tabs_before_block :: proc(s: ^Scanner, col: int) -> bool {
	if .Tabs_In_Line in s.flags && col > s.indent {
		set_synerr(s, .Tab_Indent)
		return false
	}
	return true
}

@(private, require_results)
fetch_block_entry :: proc(s: ^Scanner) -> bool {
	if s.flow_level == 0 {
		if .Simple_Key_Allowed not_in s.flags {
			set_synerr(s, .Block_Seq_Not_Allowed)
			return false
		}
		target := int(s.col) - 1
		if !check_tabs_before_block(s, target) {
			return false
		}
		if !roll_indent(s, target, -1, .Block_Seq_Start, s.line, s.col) {
			return false
		}
	}
	if !remove_simple_key(s) {
		return false
	}
	s.flags += {.Simple_Key_Allowed, .Content_Seen}
	line, col := s.line, s.col
	start := s.pos
	s_skip(s)
	return enqueue_token(s, Scan_Token{
		kind = .Block_Entry,
		span = Span{
			off        = u32(start),
			len        = 1,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_key :: proc(s: ^Scanner) -> bool {
	if s.flow_level == 0 {
		if .Simple_Key_Allowed not_in s.flags {
			set_synerr(s, .Map_Key_Not_Allowed)
			return false
		}
		target := int(s.col) - 1
		if !check_tabs_before_block(s, target) {
			return false
		}
		if !roll_indent(s, target, -1, .Block_Map_Start, s.line, s.col) {
			return false
		}
	}
	if !remove_simple_key(s) {
		return false
	}
	if s.flow_level > 0 {
		s.flags -= {.Simple_Key_Allowed}
	} else {
		s.flags += {.Simple_Key_Allowed}
	}
	s.flags += {.Content_Seen}
	line, col := s.line, s.col
	start := s.pos
	s_skip(s)
	return enqueue_token(s, Scan_Token{
		kind = .Key,
		span = Span{
			off        = u32(start),
			len        = 1,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_value :: proc(s: ^Scanner) -> bool {
	s.flags -= {.Json_Key_Pending}
	if len(s.simple_keys) > 0 {
		sk := &s.simple_keys[len(s.simple_keys) - 1]
		if sk.possible {
			key_tok := Scan_Token{
				kind = .Key,
				span = Span{
					off        = u32(sk.mark_index),
					start_line = sk.mark_line,
					start_col  = sk.mark_col,
					end_line   = sk.mark_line,
					end_col    = sk.mark_col,
				},
			}
			if !insert_token(s, sk.token_number, key_tok) {
				return false
			}
			if s.flow_level == 0 {
				target := int(sk.mark_col) - 1
				if !check_tabs_before_block(s, target) {
					return false
				}
				if !roll_indent(s, target, sk.token_number, .Block_Map_Start, sk.mark_line, sk.mark_col) {
					return false
				}
			}
			sk.possible = false
			s.flags -= {.Simple_Key_Allowed}
			line, col := s.line, s.col
			start := s.pos
			s_skip(s)
			return enqueue_token(s, Scan_Token{
				kind = .Value,
				span = Span{
					off        = u32(start),
					len        = 1,
					start_line = line,
					start_col  = col,
					end_line   = s.line,
					end_col    = s.col,
				},
			})
		}
	}

	need_implicit_key := false
	if s.flow_level == 0 {
		if .Simple_Key_Allowed not_in s.flags {
			set_synerr(s, .Map_Value_Not_Allowed)
			return false
		}
		target := int(s.col) - 1
		if !check_tabs_before_block(s, target) {
			return false
		}
		need_implicit_key = s.indent < target
		if !roll_indent(s, target, -1, .Block_Map_Start, s.line, s.col) {
			return false
		}
		s.flags += {.Simple_Key_Allowed}
	} else if .Simple_Key_Allowed in s.flags {
		need_implicit_key = true
		s.flags -= {.Simple_Key_Allowed}
	} else {
		s.flags -= {.Simple_Key_Allowed}
	}

	line, col := s.line, s.col
	start := s.pos
	s_skip(s)
	if need_implicit_key {
		key_tok := Scan_Token{
			kind = .Key,
			span = Span{
				off        = u32(start),
				start_line = line,
				start_col  = col,
				end_line   = line,
				end_col    = col,
			},
		}
		if !enqueue_token(s, key_tok) {
			return false
		}
	}
	return enqueue_token(s, Scan_Token{
		kind = .Value,
		span = Span{
			off        = u32(start),
			len        = 1,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_anchor :: proc(s: ^Scanner, kind: Scan_Token_Kind) -> bool {
	if !save_simple_key(s) {
		return false
	}
	s.flags -= {.Simple_Key_Allowed}
	s.flags += {.Content_Seen}
	line, col := s.line, s.col
	start := s.pos + 1
	s_skip(s)
	for !is_blank_or_eof(s, 0) && !is_flow(s_peek(s)) {
		c := s_peek(s)
		if is_ascii(c) {
			if !is_valid_ascii_nb(c) {
				set_synerr(s, .Invalid_Char)
				return false
			}
			s_skip(s)
		} else if !skip_utf8(s) {
			return false
		}
	}
	if s.pos == start {
		sp := Span{
			off        = u32(start - 1),
			len        = 1,
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		}
		if kind == .Anchor {
			set_err(s, .Anchor, sp, "Empty anchor name")
		} else {
			set_err(s, .Alias, sp, "Empty alias name")
		}
		return false
	}
	return enqueue_token(s, Scan_Token{
		kind = kind,
		span = Span{
			off        = u32(start),
			len        = u32(s.pos - start),
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_tag :: proc(s: ^Scanner) -> bool {
	if !save_simple_key(s) {
		return false
	}
	s.flags -= {.Simple_Key_Allowed}
	s.flags += {.Content_Seen}
	line, col := s.line, s.col
	start := s.pos
	s_skip(s)
	if !s_eof(s) && s_peek(s) == '<' {
		s_skip(s)
		for !s_eof(s) && s_peek(s) != '>' {
			c := s_peek(s)
			if is_ascii(c) {
				if !is_valid_ascii_nb(c) || is_break(c) {
					set_synerr(s, .Invalid_Char)
					return false
				}
				s_skip(s)
			} else if !skip_utf8(s) {
				return false
			}
		}
		if !s_eof(s) && s_peek(s) == '>' {
			s_skip(s)
		} else {
			set_synerr(s, .Unterminated_Tag)
			return false
		}
	} else {
		for !is_blank_or_eof(s, 0) && !is_flow(s_peek(s)) {
			c := s_peek(s)
			if is_ascii(c) {
				if !is_valid_ascii_nb(c) {
					set_synerr(s, .Invalid_Char)
					return false
				}
				s_skip(s)
			} else if !skip_utf8(s) {
				return false
			}
		}
	}
	return enqueue_token(s, Scan_Token{
		kind = .Tag,
		span = Span{
			off        = u32(start),
			len        = u32(s.pos - start),
			start_line = line,
			start_col  = col,
			end_line   = s.line,
			end_col    = s.col,
		},
	})
}

@(private, require_results)
fetch_next_token :: proc(s: ^Scanner) -> bool {
	if .Stream_Start_Produced not_in s.flags {
		return fetch_stream_start(s)
	}
	if !scan_to_next_token(s) || !stale_simple_keys(s) || !unroll_indent(s, int(s.col) - 1) {
		return false
	}

	if s_eof(s) {
		return fetch_stream_end(s)
	}
	c := s_peek(s)
	if is_ascii(c) && !is_valid_ascii_nb(c) {
		set_synerr(s, .Invalid_Char)
		return false
	}
	if s.col == 1 && c == '%' && s.flow_level == 0 {
		return fetch_directive(s)
	}
	if is_doc_start(s) {
		return fetch_doc_indicator(s, .Doc_Start)
	}
	if is_doc_end(s) {
		return fetch_doc_indicator(s, .Doc_End)
	}
	switch c {
	case '[':
		return fetch_flow_collection_start(s, .Flow_Seq_Start)
	case '{':
		return fetch_flow_collection_start(s, .Flow_Map_Start)
	case ']':
		return fetch_flow_collection_end(s, .Flow_Seq_End)
	case '}':
		return fetch_flow_collection_end(s, .Flow_Map_End)
	case ',':
		return fetch_flow_entry(s)
	case '*':
		return fetch_anchor(s, .Alias)
	case '&':
		return fetch_anchor(s, .Anchor)
	case '!':
		return fetch_tag(s)
	case '\'':
		return fetch_flow_scalar(s, true)
	case '"':
		return fetch_flow_scalar(s, false)
	}
	if c == '-' && is_blank_or_eof(s, 1) {
		return fetch_block_entry(s)
	}
	if c == '?' && is_blank_or_eof(s, 1) {
		return fetch_key(s)
	}
	if c == ':' {
		adj := s.has_adjacent_value_mark && s.pos == s.adjacent_value_allowed_at
		if is_blank_or_eof(s, 1) ||
			(s.flow_level > 0 && (is_flow(s_peek_at(s, 1)) || adj || .Json_Key_Pending in s.flags)) {
			return fetch_value(s)
		}
	}
	if (c == '|' || c == '>') && s.flow_level == 0 {
		return fetch_block_scalar(s, c == '|')
	}
	if !is_blank(c) && !is_indicator(c) {
		return fetch_plain_scalar(s)
	}
	if (c == '-' || c == '?' || c == ':') && !is_blank_or_eof(s, 1) {
		if s.flow_level > 0 && is_flow(s_peek_at(s, 1)) {
			set_synerr(s, .Invalid_Flow_Char)
			return false
		}
		return fetch_plain_scalar(s)
	}
	set_synerr(s, .Invalid_Char)
	return false
}

@(private, require_results)
fetch_more_tokens :: proc(s: ^Scanner) -> bool {
	for {
		need_more := queue_count(s) == 0
		if !need_more {
			if !stale_simple_keys(s) {
				return false
			}
			for sk in s.simple_keys {
				if sk.possible && sk.token_number == s.tokens_parsed {
					need_more = true
					break
				}
			}
		}
		if !need_more {
			break
		}
		if !fetch_next_token(s) {
			return false
		}
	}
	s.flags += {.Token_Available}
	return true
}

@(private, require_results)
peek_token :: proc(s: ^Scanner) -> ^Scan_Token {
	if .Token_Available not_in s.flags && !fetch_more_tokens(s) {
		return nil
	}
	return queue_head(s)
}
