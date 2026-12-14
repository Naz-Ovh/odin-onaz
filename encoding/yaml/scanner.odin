// YAML 1.2 scanner state, ring-buffer token queue, simple-key tracking,
// indentation stack, and whitespace/comment scanning, ported from cyaml's
// cyaml_parser.c.
package yaml

import "base:runtime"

@(private)
Scan_Token_Kind :: enum u8 {
	None = 0,
	Stream_Start,
	Stream_End,
	Doc_Start,
	Doc_End,
	Block_Seq_Start,
	Block_Map_Start,
	Block_End,
	Flow_Seq_Start,
	Flow_Seq_End,
	Flow_Map_Start,
	Flow_Map_End,
	Block_Entry,
	Flow_Entry,
	Key,
	Value,
	Alias,
	Anchor,
	Tag,
	Scalar,
}

@(private)
Scan_Token :: struct {
	kind:            Scan_Token_Kind,
	span:            Span,
	style:           Scalar_Style,
	chomp:           Chomp,
	indent:          u8,
	leading_breaks:  u8,
	trailing_breaks: u8,
	tab_sep:         bool,
}

@(private)
Simple_Key :: struct {
	possible:     bool,
	required:     bool,
	token_number: int,
	mark_index:   int,
	mark_line:    u32,
	mark_col:     u32,
}

@(private)
Scan_Flag :: enum u16 {
	Stream_Start_Produced,
	Stream_End_Produced,
	Simple_Key_Allowed,
	Token_Available,
	Json_Key_Pending,
	Directive_Seen,
	Yaml_Directive_Seen,
	Content_Seen,
	Tabs_In_Line,
}

@(private)
Scan_Flags :: bit_set[Scan_Flag; u16]

@(private)
Syn_Err :: enum u8 {
	No_Mem,
	Tab_Indent,
	Comment_Ws,
	Expected_Colon,
	Flow_Indent,
	Directive_After_Content,
	Dup_Yaml_Directive,
	Invalid_Yaml_Version,
	Extra_Directive_Content,
	Invalid_Doc_End,
	Block_Seq_Not_Allowed,
	Map_Key_Not_Allowed,
	Map_Value_Not_Allowed,
	Unterminated_Tag,
	Invalid_Block_Header,
	Leading_Spaces,
	Invalid_Escape,
	Multiline_Indent,
	Doc_Marker_In_Scalar,
	Unterminated_Scalar,
	Invalid_Flow_Char,
	Invalid_Char,
	Invalid_Utf8,
	Expected_Stream_Start,
	Directive_Without_Doc,
	Expected_Doc_Start,
	Multiple_Anchors,
	Multiple_Tags,
	Undefined_Tag_Handle,
	Expected_Node,
	Expected_Block_Entry,
	Expected_Map_Key,
	Leading_Comma,
	Empty_Flow_Entry,
	Expected_Flow_Seq_Sep,
	Expected_Flow_Map_Sep,
	Max_Depth,
}

@(private, rodata)
SYNERR_MSG := [Syn_Err]string{
	.No_Mem                  = "Out of memory",
	.Tab_Indent              = "Tab used for indentation",
	.Comment_Ws              = "Comment must be preceded by whitespace",
	.Expected_Colon          = "Expected ':'",
	.Flow_Indent             = "Wrong indentation in flow context",
	.Directive_After_Content = "Directive after content requires '...'",
	.Dup_Yaml_Directive      = "Duplicate YAML directive",
	.Invalid_Yaml_Version    = "Invalid YAML version",
	.Extra_Directive_Content = "Extra content after directive",
	.Invalid_Doc_End         = "Invalid content after '...'",
	.Block_Seq_Not_Allowed   = "Block sequence not allowed here",
	.Map_Key_Not_Allowed     = "Mapping key not allowed here",
	.Map_Value_Not_Allowed   = "Mapping value not allowed here",
	.Unterminated_Tag        = "Unterminated verbatim tag",
	.Invalid_Block_Header    = "Invalid block scalar header",
	.Leading_Spaces          = "Leading spaces exceed content indent",
	.Invalid_Escape          = "Invalid escape sequence",
	.Multiline_Indent        = "Wrong indentation in multiline scalar",
	.Doc_Marker_In_Scalar    = "Document marker in quoted scalar",
	.Unterminated_Scalar     = "Unterminated quoted scalar",
	.Invalid_Flow_Char       = "Invalid character in flow context",
	.Invalid_Char            = "Invalid character",
	.Invalid_Utf8            = "Invalid UTF-8 sequence",
	.Expected_Stream_Start   = "Expected stream start",
	.Directive_Without_Doc   = "Directive without document",
	.Expected_Doc_Start      = "Expected document start",
	.Multiple_Anchors        = "Node cannot have multiple anchors",
	.Multiple_Tags           = "Node cannot have multiple tags",
	.Undefined_Tag_Handle    = "Undefined tag handle",
	.Expected_Node           = "Expected node content",
	.Expected_Block_Entry    = "Expected block sequence entry",
	.Expected_Map_Key        = "Expected mapping key",
	.Leading_Comma           = "Leading comma not allowed",
	.Empty_Flow_Entry        = "Empty entry not allowed",
	.Expected_Flow_Seq_Sep   = "Expected ',' or ']'",
	.Expected_Flow_Map_Sep   = "Expected ',' or '}'",
	.Max_Depth               = "Maximum nesting depth exceeded",
}

@(private, require_results)
synerr_msg :: proc(e: Syn_Err) -> string {
	tbl := SYNERR_MSG
	return tbl[e]
}

@(private)
Scanner :: struct {
	src:                       string,
	pos:                       int,
	line:                      u32,
	col:                       u32,
	tokens:                    [dynamic]Scan_Token,
	tok_head:                  int,
	tok_tail:                  int,
	tokens_parsed:             int,
	indents:                   [dynamic]int,
	indent:                    int,
	simple_keys:               [dynamic]Simple_Key,
	flow_level:                int,
	flags:                     Scan_Flags,
	adjacent_value_allowed_at: int,
	has_adjacent_value_mark:   bool,
	doc:                       ^Document,
	err:                       Error,
	max_depth:                 u32,
	last_stale_line:           u32,
	spec:                      Spec_Version,
	alloc:                     runtime.Allocator,
}

@(private, require_results)
scanner_init :: proc(src: string, opts: Parse_Opts, alloc: runtime.Allocator) -> Scanner {
	return Scanner{
		src         = src,
		line        = 1,
		col         = 1,
		tokens      = make([dynamic]Scan_Token, 16, 16, alloc),
		indents     = make([dynamic]int, 0, 16, alloc),
		indent      = -1,
		simple_keys = make([dynamic]Simple_Key, 0, 8, alloc),
		flags       = {.Simple_Key_Allowed},
		max_depth   = opts.max_depth,
		spec        = opts.spec,
		alloc       = alloc,
	}
}

@(private)
scanner_destroy :: proc(s: ^Scanner) {
	delete(s.tokens)
	delete(s.indents)
	delete(s.simple_keys)
}

@(private, require_results)
s_eof :: proc(s: ^Scanner) -> bool {
	return s.pos >= len(s.src)
}

@(private, require_results)
s_eof_at :: proc(s: ^Scanner, off: int) -> bool {
	idx := s.pos + off
	return idx < 0 || idx >= len(s.src)
}

@(private, require_results)
is_blank_or_eof :: proc(s: ^Scanner, off: int) -> bool {
	return s_eof_at(s, off) || is_blank(s_peek_at(s, off))
}

@(private, require_results)
is_bom_at :: proc(s: ^Scanner) -> bool {
	return s.pos + 2 < len(s.src) &&
		s.src[s.pos] == 0xEF &&
		s.src[s.pos + 1] == 0xBB &&
		s.src[s.pos + 2] == 0xBF
}

@(private)
skip_bom :: proc(s: ^Scanner) {
	if is_bom_at(s) {
		s.pos += 3
	}
}

@(private, require_results)
s_peek :: proc(s: ^Scanner) -> u8 {
	return s.src[s.pos] if s.pos < len(s.src) else 0
}

@(private, require_results)
s_peek_at :: proc(s: ^Scanner, off: int) -> u8 {
	idx := s.pos + off
	return s.src[idx] if (idx >= 0 && idx < len(s.src)) else 0
}

@(private)
s_skip :: proc(s: ^Scanner) {
	if s.pos < len(s.src) {
		s.pos += 1
		s.col += 1
	}
}

@(private)
skip_line :: proc(s: ^Scanner) {
	if s_peek(s) == '\r' {
		s.pos += 1
		if s_peek(s) == '\n' {
			s.pos += 1
		}
	} else if s_peek(s) == '\n' {
		s.pos += 1
	}
	s.line += 1
	s.col = 1
}

@(private, require_results)
skip_comment :: proc(s: ^Scanner) -> bool {
	if s_eof(s) || s_peek(s) != '#' {
		return true
	}
	start := s.pos
	line, col := s.line, s.col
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
	if s.doc != nil && s.doc.comments.allocator.procedure != nil {
		append(&s.doc.comments, Span{
			off        = u32(start),
			len        = u32(s.pos - start),
			start_line = line,
			start_col  = col,
			end_line   = line,
			end_col    = s.col,
		})
	}
	return true
}

@(private)
set_err :: proc(s: ^Scanner, code: Error_Code, span: Span, msg: string) {
	if s.err.code == .None {
		s.err = Error{
			code = code,
			span = span,
			msg  = msg,
		}
	}
}

@(private)
set_synerr :: proc(s: ^Scanner, err: Syn_Err) {
	if s.err.code == .None {
		code := Error_Code.Syntax
		switch err {
		case .No_Mem:
			code = .No_Mem
		case .Invalid_Escape:
			code = .Escape
		case .Max_Depth:
			code = .Limit
		case .Tab_Indent, .Comment_Ws, .Expected_Colon, .Flow_Indent,
			.Directive_After_Content, .Dup_Yaml_Directive, .Invalid_Yaml_Version,
			.Extra_Directive_Content, .Invalid_Doc_End, .Block_Seq_Not_Allowed,
			.Map_Key_Not_Allowed, .Map_Value_Not_Allowed, .Unterminated_Tag,
			.Invalid_Block_Header, .Leading_Spaces, .Multiline_Indent,
			.Doc_Marker_In_Scalar, .Unterminated_Scalar, .Invalid_Flow_Char,
			.Invalid_Char, .Invalid_Utf8, .Expected_Stream_Start,
			.Directive_Without_Doc, .Expected_Doc_Start, .Multiple_Anchors,
			.Multiple_Tags, .Undefined_Tag_Handle, .Expected_Node,
			.Expected_Block_Entry, .Expected_Map_Key, .Leading_Comma,
			.Empty_Flow_Entry, .Expected_Flow_Seq_Sep, .Expected_Flow_Map_Sep:
		}
		s.err = Error{
			code = code,
			span = Span{off = u32(s.pos), start_line = s.line, start_col = s.col},
			msg  = synerr_msg(err),
		}
	}
}

@(private, require_results)
skip_utf8 :: proc(s: ^Scanner) -> bool {
	cp, consumed := utf8_decode(s.src[s.pos:])
	if consumed <= 0 || cp == CP_INVALID {
		set_synerr(s, .Invalid_Utf8)
		return false
	}
	if !is_printable(cp) {
		set_synerr(s, .Invalid_Char)
		return false
	}
	s.pos += consumed
	s.col += u32(consumed)
	return true
}

@(private, require_results)
queue_count :: proc(s: ^Scanner) -> int {
	cap_n := len(s.tokens)
	if cap_n == 0 {
		return 0
	}
	if s.tok_tail >= s.tok_head {
		return s.tok_tail - s.tok_head
	}
	return cap_n - s.tok_head + s.tok_tail
}

@(private, require_results)
grow_tokens :: proc(s: ^Scanner) -> bool {
	old_cap := len(s.tokens)
	new_cap := old_cap * 2 if old_cap > 0 else 16
	new_buf, err := make([dynamic]Scan_Token, new_cap, new_cap, s.alloc)
	if err != nil {
		set_synerr(s, .No_Mem)
		return false
	}
	cnt := queue_count(s)
	for i in 0 ..< cnt {
		new_buf[i] = s.tokens[(s.tok_head + i) % old_cap]
	}
	delete(s.tokens)
	s.tokens = new_buf
	s.tok_head = 0
	s.tok_tail = cnt
	return true
}

@(private, require_results)
enqueue_token :: proc(s: ^Scanner, tok: Scan_Token) -> bool {
	cnt := queue_count(s)
	if len(s.tokens) == 0 || cnt >= len(s.tokens) - 1 {
		if !grow_tokens(s) {
			return false
		}
	}
	cap_n := len(s.tokens)
	s.tokens[s.tok_tail] = tok
	s.tok_tail = (s.tok_tail + 1) % cap_n
	return true
}

@(private, require_results)
insert_token :: proc(s: ^Scanner, token_number: int, tok: Scan_Token) -> bool {
	cnt := queue_count(s)
	if len(s.tokens) == 0 || cnt >= len(s.tokens) - 1 {
		if !grow_tokens(s) {
			return false
		}
	}
	insert_idx := token_number - s.tokens_parsed
	if insert_idx >= cnt {
		return enqueue_token(s, tok)
	}
	cap_n := len(s.tokens)
	s.tok_tail = (s.tok_tail + 1) % cap_n
	for i := cnt; i > insert_idx; i -= 1 {
		dst := (s.tok_head + i) % cap_n
		src_i := (s.tok_head + i - 1) % cap_n
		s.tokens[dst] = s.tokens[src_i]
	}
	pos := (s.tok_head + insert_idx) % cap_n
	s.tokens[pos] = tok
	return true
}

@(private, require_results)
queue_head :: proc(s: ^Scanner) -> ^Scan_Token {
	if queue_count(s) == 0 {
		return nil
	}
	return &s.tokens[s.tok_head]
}

@(private)
skip_token :: proc(s: ^Scanner) {
	if queue_count(s) == 0 {
		return
	}
	tok := &s.tokens[s.tok_head]
	if tok.kind == .Stream_End {
		s.flags += {.Stream_End_Produced}
	}
	s.tok_head = (s.tok_head + 1) % len(s.tokens)
	s.tokens_parsed += 1
	s.flags -= {.Token_Available}
}

@(private, require_results)
stale_simple_keys :: proc(s: ^Scanner) -> bool {
	if s.line == s.last_stale_line {
		return true
	}
	for &sk in s.simple_keys {
		if sk.possible && sk.mark_line < s.line {
			if sk.required {
				set_synerr(s, .Expected_Colon)
				return false
			}
			sk.possible = false
		}
	}
	s.last_stale_line = s.line
	return true
}

@(private, require_results)
save_simple_key :: proc(s: ^Scanner) -> bool {
	required := s.flow_level == 0 && s.indent == int(s.col) - 1
	if .Simple_Key_Allowed not_in s.flags {
		return true
	}
	sk := Simple_Key{
		possible     = true,
		required     = required,
		token_number = s.tokens_parsed + queue_count(s),
		mark_index   = s.pos,
		mark_line    = s.line,
		mark_col     = s.col,
	}
	if len(s.simple_keys) > 0 {
		old := &s.simple_keys[len(s.simple_keys) - 1]
		if old.possible && old.required {
			set_synerr(s, .Expected_Colon)
			return false
		}
		old^ = sk
	}
	return true
}

@(private, require_results)
remove_simple_key :: proc(s: ^Scanner) -> bool {
	if len(s.simple_keys) > 0 {
		sk := &s.simple_keys[len(s.simple_keys) - 1]
		if sk.possible && sk.required {
			set_synerr(s, .Expected_Colon)
			return false
		}
		sk.possible = false
	}
	return true
}

@(private, require_results)
increase_flow_level :: proc(s: ^Scanner) -> bool {
	if s.max_depth > 0 && u32(s.flow_level + len(s.indents) + 1) > s.max_depth {
		set_synerr(s, .Max_Depth)
		return false
	}
	append(&s.simple_keys, Simple_Key{})
	s.flow_level += 1
	return true
}

@(private)
decrease_flow_level :: proc(s: ^Scanner) {
	if s.flow_level > 0 {
		s.flow_level -= 1
		if len(s.simple_keys) > 0 {
			pop(&s.simple_keys)
		}
	}
}

@(private, require_results)
roll_indent :: proc(
	s: ^Scanner,
	column: int,
	number: int,
	kind: Scan_Token_Kind,
	line, col: u32,
) -> bool {
	if s.flow_level > 0 {
		return true
	}
	if s.indent < column {
		if s.max_depth > 0 && u32(s.flow_level + len(s.indents) + 1) > s.max_depth {
			set_synerr(s, .Max_Depth)
			return false
		}
		append(&s.indents, s.indent)
		s.indent = column
		tok := Scan_Token{
			kind = kind,
			span = Span{
				off        = u32(s.pos),
				start_line = line,
				start_col  = col,
				end_line   = line,
				end_col    = col,
			},
		}
		if number < 0 {
			return enqueue_token(s, tok)
		}
		return insert_token(s, number, tok)
	}
	return true
}

@(private, require_results)
unroll_indent :: proc(s: ^Scanner, column: int) -> bool {
	if s.flow_level > 0 {
		return true
	}
	for s.indent > column {
		tok := Scan_Token{
			kind = .Block_End,
			span = Span{
				off        = u32(s.pos),
				start_line = s.line,
				start_col  = s.col,
				end_line   = s.line,
				end_col    = s.col,
			},
		}
		if !enqueue_token(s, tok) {
			return false
		}
		if len(s.indents) > 0 {
			s.indent = pop(&s.indents)
		} else {
			s.indent = -1
		}
	}
	return true
}

@(private, require_results)
check_tab_indent :: proc(s: ^Scanner) -> bool {
	if !s_eof(s) && s_peek(s) == '\t' && s.indent >= 0 {
		j := 0
		for !s_eof_at(s, j) && (s_peek_at(s, j) == '\t' || s_peek_at(s, j) == ' ') {
			j += 1
		}
		if !s_eof_at(s, j) && !is_break(s_peek_at(s, j)) {
			set_synerr(s, .Tab_Indent)
			return false
		}
	}
	return true
}

@(private, require_results)
is_doc_start_after_bom :: proc(s: ^Scanner) -> bool {
	return s.pos + 5 < len(s.src) &&
		s.src[s.pos + 3] == '-' &&
		s.src[s.pos + 4] == '-' &&
		s.src[s.pos + 5] == '-' &&
		is_blank_or_eof(s, 6)
}

@(private, require_results)
scan_to_next_token :: proc(s: ^Scanner) -> bool {
	for {
		if s.col == 1 && s.flow_level == 0 && is_bom_at(s) && (.Content_Seen not_in s.flags || is_doc_start_after_bom(s)) {
			skip_bom(s)
			continue
		}
		for !s_eof(s) && is_white(s_peek(s)) {
			if s_peek(s) == '\t' {
				s.flags += {.Tabs_In_Line}
			}
			s_skip(s)
		}
		if !skip_comment(s) {
			return false
		}
		if !s_eof(s) && is_break(s_peek(s)) {
			skip_line(s)
			if s.flow_level == 0 {
				s.flags += {.Simple_Key_Allowed}
			}
			s.flags -= {.Tabs_In_Line}
			if !check_tab_indent(s) {
				return false
			}
			if s.flow_level > 0 {
				for !s_eof(s) && is_white(s_peek(s)) {
					s_skip(s)
				}
				if !s_eof(s) && !is_break(s_peek(s)) && int(s.col) - 1 <= s.indent {
					set_synerr(s, .Flow_Indent)
					return false
				}
			}
		} else {
			break
		}
	}
	return true
}

@(private, require_results)
is_doc_start :: proc(s: ^Scanner) -> bool {
	return s.col == 1 &&
		s.pos + 2 < len(s.src) &&
		s.src[s.pos] == '-' &&
		s.src[s.pos + 1] == '-' &&
		s.src[s.pos + 2] == '-' &&
		is_blank_or_eof(s, 3)
}

@(private, require_results)
is_doc_end :: proc(s: ^Scanner) -> bool {
	return s.col == 1 &&
		s.pos + 2 < len(s.src) &&
		s.src[s.pos] == '.' &&
		s.src[s.pos + 1] == '.' &&
		s.src[s.pos + 2] == '.' &&
		is_blank_or_eof(s, 3)
}
