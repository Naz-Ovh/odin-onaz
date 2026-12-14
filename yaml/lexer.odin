// libyaml-modeled indentation-stack and pending-simple-key scanner for onaz:yaml.
// Emits normalized Stream, Document, Block/Flow collection, Key/Value,
// Anchor/Alias/Tag, and Scalar tokens.
package yaml

import "base:runtime"
import "core:strings"

@(private)
Token_Kind :: enum u8 {
	Stream_Start = 0,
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
	Anchor,
	Alias,
	Tag,
	Scalar,
}

@(private)
Token :: struct {
	kind:  Token_Kind,
	mark:  Mark,
	text:  string,
	style: Scalar_Style,
}

@(private)
Ctx_Frame :: struct {
	indent:          int,
	is_map:          bool,
	same_indent_seq: bool,
}

@(private)
Simple_Key :: struct {
	possible: bool,
	required: bool,
	tok_idx:  int,
	mark:     Mark,
}

@(private)
Lexer :: struct {
	cur:               Scanner_Cursor,
	tokens:            [dynamic]Token,
	ctx_stack:         [dynamic]Ctx_Frame,
	simple_keys:       [dynamic]Simple_Key,
	flow_level:        int,
	simple_allowed:    bool,
	after_map_value:   bool,
}

@(private, require_results)
lex_tokens :: proc(src: string, allocator: runtime.Allocator) -> (tokens: []Token, err: Error) {
	norm, nerr := normalize_input(src, allocator)
	if nerr.kind != .None {
		return nil, nerr
	}
	defer delete(norm, allocator)

	l := Lexer{
		cur = Scanner_Cursor{src = norm, pos = 0, line = 1, col = 1, alloc = allocator},
		tokens = make([dynamic]Token, 0, 64, allocator),
		ctx_stack = make([dynamic]Ctx_Frame, 0, 16, context.temp_allocator),
		simple_keys = make([dynamic]Simple_Key, 1, 8, context.temp_allocator),
		simple_allowed = true,
	}
	ok := false
	defer if !ok {
		free_tokens(l.tokens[:], allocator)
	}

	append(&l.tokens, Token{kind = .Stream_Start, mark = cur_mark(&l.cur)})
	for !cur_eof(&l.cur) {
		if lerr := scan_next(&l); lerr.kind != .None {
			return nil, lerr
		}
	}
	if uerr := unwind_blocks(&l, -1, false); uerr.kind != .None {
		return nil, uerr
	}
	if ferr := flush_required_simple_key(&l); ferr.kind != .None {
		return nil, ferr
	}
	append(&l.tokens, Token{kind = .Stream_End, mark = cur_mark(&l.cur)})
	ok = true
	return l.tokens[:], {}
}

@(private)
free_tokens :: proc(tokens: []Token, alloc: runtime.Allocator) {
	for t in tokens {
		if len(t.text) > 0 {
			delete(t.text, alloc)
		}
	}
	delete(tokens, alloc)
}

@(private = "file", require_results)
normalize_input :: proc(src: string, alloc: runtime.Allocator) -> (string, Error) {
	s := src
	if len(s) >= 3 && s[0] == 0xEF && s[1] == 0xBB && s[2] == 0xBF {
		s = s[3:]
	}
	b, aerr := strings.builder_make_len_cap(0, len(s), alloc)
	if aerr != nil {
		return "", Error{kind = .Alloc_Failed, message = "out of memory"}
	}
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		if ch == '\r' {
			if i + 1 < len(s) && s[i + 1] == '\n' {
				i += 1
			}
			strings.write_byte(&b, '\n')
			continue
		}
		strings.write_byte(&b, ch)
	}
	return strings.to_string(b), {}
}

@(private = "file", require_results)
scan_next :: proc(l: ^Lexer) -> Error {
	if l.cur.col == 1 && (cur_peek(&l.cur) == '%' || cur_peek(&l.cur) == '#') {
		if cur_peek(&l.cur) == '%' && (is_doc_marker_at(&l.cur, 0, "%YAML") || is_doc_marker_at(&l.cur, 0, "%TAG")) {
			skip_to_eol(&l.cur)
			return {}
		}
	}

	if err := skip_ws_and_comments(l); err.kind != .None {
		return err
	}
	if cur_eof(&l.cur) {
		return {}
	}

	m := cur_mark(&l.cur)
	col_idx := l.cur.col - 1
	ch := cur_peek(&l.cur)

	if l.cur.col == 1 && l.flow_level == 0 && is_doc_marker_at(&l.cur, 0, "---") {
		if uerr := unwind_blocks(l, -1, false); uerr.kind != .None { return uerr }
		remove_simple_key(l)
		l.simple_allowed = false
		l.after_map_value = false
		cur_advance(&l.cur, 3)
		append(&l.tokens, Token{kind = .Doc_Start, mark = m})
		return {}
	}
	if l.cur.col == 1 && l.flow_level == 0 && is_doc_marker_at(&l.cur, 0, "...") {
		if uerr := unwind_blocks(l, -1, false); uerr.kind != .None { return uerr }
		remove_simple_key(l)
		l.simple_allowed = false
		l.after_map_value = false
		cur_advance(&l.cur, 3)
		append(&l.tokens, Token{kind = .Doc_End, mark = m})
		return {}
	}

	is_dash := ch == '-' && is_sep_after(&l.cur, 1)
	if l.flow_level == 0 {
		if uerr := unwind_blocks(l, col_idx, is_dash); uerr.kind != .None { return uerr }
	}

	if l.flow_level == 0 && is_dash {
		return fetch_block_entry(l, col_idx, m)
	}
	if ch == '[' || ch == '{' {
		return fetch_flow_start(l, ch == '{', m)
	}
	if ch == ']' || ch == '}' {
		return fetch_flow_end(l, ch == '}', m)
	}
	if ch == ',' && l.flow_level > 0 {
		remove_simple_key(l)
		l.simple_allowed = true
		cur_advance(&l.cur)
		append(&l.tokens, Token{kind = .Flow_Entry, mark = m})
		return {}
	}
	if ch == '?' && (l.flow_level > 0 || is_sep_after(&l.cur, 1)) {
		return fetch_explicit_key(l, col_idx, m)
	}
	if ch == ':' && (is_sep_after(&l.cur, 1) || (l.flow_level > 0 && is_flow_indicator(cur_peek(&l.cur, 1)))) {
		return fetch_value(l, col_idx, m)
	}
	if ch == '&' || ch == '*' {
		return fetch_anchor_or_alias(l, ch == '*', m)
	}
	if ch == '!' {
		return fetch_tag(l, m)
	}
	if l.flow_level == 0 && (ch == '|' || ch == '>') {
		parent_ind := current_indent(l)
		if parent_ind < 0 { parent_ind = 0 }
		txt, serr := scan_block_scalar(&l.cur, ch == '>', parent_ind)
		if serr.kind != .None { return serr }
		l.simple_allowed = true
		l.after_map_value = false
		st: Scalar_Style = .Folded if ch == '>' else .Literal
		append(&l.tokens, Token{kind = .Scalar, mark = m, text = txt, style = st})
		return {}
	}
	if ch == '\'' || ch == '"' {
		return fetch_quoted_scalar(l, ch == '"', m)
	}
	return fetch_plain_scalar(l, m)
}

@(private = "file", require_results)
skip_ws_and_comments :: proc(l: ^Lexer) -> Error {
	for !cur_eof(&l.cur) {
		ch := cur_peek(&l.cur)
		if ch == ' ' {
			cur_advance(&l.cur)
			continue
		}
		if ch == '\t' {
			if l.flow_level == 0 && is_only_leading_ws(l) {
				return Error{kind = .Unexpected_Tab, mark = cur_mark(&l.cur), message = "tabs are not allowed in indentation"}
			}
			cur_advance(&l.cur)
			continue
		}
		if ch == '#' && (l.cur.pos == 0 || is_ws(cur_peek(&l.cur, -1)) || cur_peek(&l.cur, -1) == '\n') {
			skip_to_eol(&l.cur)
			continue
		}
		if ch == '\n' {
			if l.flow_level == 0 {
				if ferr := flush_required_simple_key(l); ferr.kind != .None { return ferr }
				l.simple_allowed = true
			}
			cur_advance(&l.cur)
			continue
		}
		break
	}
	return {}
}

@(private = "file")
is_only_leading_ws :: proc(l: ^Lexer) -> bool {
	p := l.cur.pos - 1
	for p >= 0 && l.cur.src[p] != '\n' {
		if l.cur.src[p] != ' ' && l.cur.src[p] != '\t' {
			return false
		}
		p -= 1
	}
	return true
}

@(private = "file")
skip_to_eol :: proc(c: ^Scanner_Cursor) {
	for !cur_eof(c) && cur_peek(c) != '\n' {
		cur_advance(c)
	}
}

@(private = "file")
is_sep_after :: proc(c: ^Scanner_Cursor, ahead: int) -> bool {
	ch := cur_peek(c, ahead)
	return ch == 0 || ch == ' ' || ch == '\t' || ch == '\n'
}

@(private = "file")
current_indent :: proc(l: ^Lexer) -> int {
	if len(l.ctx_stack) == 0 {
		return -1
	}
	return l.ctx_stack[len(l.ctx_stack) - 1].indent
}

@(private = "file", require_results)
unwind_blocks :: proc(l: ^Lexer, col: int, next_is_dash: bool) -> Error {
	for len(l.ctx_stack) > 0 {
		top := l.ctx_stack[len(l.ctx_stack) - 1]
		if top.indent > col {
			pop(&l.ctx_stack)
			append(&l.tokens, Token{kind = .Block_End, mark = cur_mark(&l.cur)})
			continue
		}
		if top.indent == col && top.same_indent_seq && !next_is_dash {
			pop(&l.ctx_stack)
			append(&l.tokens, Token{kind = .Block_End, mark = cur_mark(&l.cur)})
			continue
		}
		break
	}
	return {}
}

@(private = "file")
save_simple_key :: proc(l: ^Lexer, mark: Mark, tok_idx: int) {
	if !l.simple_allowed {
		return
	}
	sk := &l.simple_keys[len(l.simple_keys) - 1]
	sk^ = Simple_Key{
		possible = true,
		required = l.flow_level == 0 && current_indent(l) == mark.col - 1,
		tok_idx = tok_idx,
		mark = mark,
	}
}

@(private = "file")
remove_simple_key :: proc(l: ^Lexer) {
	sk := &l.simple_keys[len(l.simple_keys) - 1]
	sk^ = {}
}

@(private = "file", require_results)
flush_required_simple_key :: proc(l: ^Lexer) -> Error {
	sk := &l.simple_keys[len(l.simple_keys) - 1]
	if sk.possible && sk.required {
		// In block mode on its own indent line without ':' on same line.
		sk^ = {}
	} else {
		sk^ = {}
	}
	return {}
}

@(private = "file", require_results)
fetch_block_entry :: proc(l: ^Lexer, col: int, m: Mark) -> Error {
	if !l.simple_allowed {
		return Error{kind = .Unexpected_Token, mark = m, message = "block sequence entries are not allowed here"}
	}
	top_idx := len(l.ctx_stack) - 1
	if top_idx < 0 || col > l.ctx_stack[top_idx].indent {
		append(&l.ctx_stack, Ctx_Frame{indent = col, is_map = false})
		append(&l.tokens, Token{kind = .Block_Seq_Start, mark = m})
	} else if l.ctx_stack[top_idx].indent == col && l.ctx_stack[top_idx].is_map && l.after_map_value {
		append(&l.ctx_stack, Ctx_Frame{indent = col, is_map = false, same_indent_seq = true})
		append(&l.tokens, Token{kind = .Block_Seq_Start, mark = m})
	}
	remove_simple_key(l)
	l.simple_allowed = true
	l.after_map_value = false
	cur_advance(&l.cur)
	append(&l.tokens, Token{kind = .Block_Entry, mark = m})
	return {}
}

@(private = "file", require_results)
fetch_explicit_key :: proc(l: ^Lexer, col: int, m: Mark) -> Error {
	if l.flow_level == 0 {
		if col > current_indent(l) {
			append(&l.ctx_stack, Ctx_Frame{indent = col, is_map = true})
			append(&l.tokens, Token{kind = .Block_Map_Start, mark = m})
		}
	}
	remove_simple_key(l)
	l.simple_allowed = l.flow_level == 0
	l.after_map_value = false
	cur_advance(&l.cur)
	append(&l.tokens, Token{kind = .Key, mark = m})
	return {}
}

@(private = "file", require_results)
fetch_value :: proc(l: ^Lexer, col: int, m: Mark) -> Error {
	_ = col
	sk := l.simple_keys[len(l.simple_keys) - 1]
	if sk.possible {
		if l.flow_level == 0 && (len(l.ctx_stack) == 0 || sk.mark.col - 1 > current_indent(l)) {
			inject_at(&l.tokens, sk.tok_idx, Token{kind = .Block_Map_Start, mark = sk.mark})
			inject_at(&l.tokens, sk.tok_idx + 1, Token{kind = .Key, mark = sk.mark})
			append(&l.ctx_stack, Ctx_Frame{indent = sk.mark.col - 1, is_map = true})
		} else {
			inject_at(&l.tokens, sk.tok_idx, Token{kind = .Key, mark = sk.mark})
		}
		remove_simple_key(l)
		l.simple_allowed = false
	} else {
		l.simple_allowed = l.flow_level == 0
	}
	l.after_map_value = true
	cur_advance(&l.cur)
	append(&l.tokens, Token{kind = .Value, mark = m})
	return {}
}

@(private = "file", require_results)
fetch_flow_start :: proc(l: ^Lexer, is_map: bool, m: Mark) -> Error {
	save_simple_key(l, m, len(l.tokens))
	l.flow_level += 1
	append(&l.simple_keys, Simple_Key{})
	l.simple_allowed = true
	l.after_map_value = false
	cur_advance(&l.cur)
	tok := Token_Kind.Flow_Map_Start if is_map else Token_Kind.Flow_Seq_Start
	append(&l.tokens, Token{kind = tok, mark = m})
	return {}
}

@(private = "file", require_results)
fetch_flow_end :: proc(l: ^Lexer, is_map: bool, m: Mark) -> Error {
	if l.flow_level == 0 {
		return Error{kind = .Unexpected_Token, mark = m, message = "unexpected closing bracket"}
	}
	remove_simple_key(l)
	pop(&l.simple_keys)
	l.flow_level -= 1
	l.simple_allowed = false
	l.after_map_value = false
	cur_advance(&l.cur)
	tok := Token_Kind.Flow_Map_End if is_map else Token_Kind.Flow_Seq_End
	append(&l.tokens, Token{kind = tok, mark = m})
	return {}
}

@(private = "file", require_results)
fetch_anchor_or_alias :: proc(l: ^Lexer, is_alias: bool, m: Mark) -> Error {
	save_simple_key(l, m, len(l.tokens))
	l.simple_allowed = false
	cur_advance(&l.cur)
	start := l.cur.pos
	for !cur_eof(&l.cur) {
		ch := cur_peek(&l.cur)
		if is_ws(ch) || ch == '\n' || is_flow_indicator(ch) {
			break
		}
		cur_advance(&l.cur)
	}
	name := l.cur.src[start:l.cur.pos]
	if len(name) == 0 {
		return Error{kind = .Bad_Anchor, mark = m, message = "empty anchor or alias name"}
	}
	cloned, cerr := strings.clone(name, l.cur.alloc)
	if cerr != nil {
		return Error{kind = .Alloc_Failed, mark = m, message = "out of memory"}
	}
	kind := Token_Kind.Alias if is_alias else Token_Kind.Anchor
	append(&l.tokens, Token{kind = kind, mark = m, text = cloned})
	return {}
}

@(private = "file", require_results)
fetch_tag :: proc(l: ^Lexer, m: Mark) -> Error {
	save_simple_key(l, m, len(l.tokens))
	l.simple_allowed = false
	start := l.cur.pos
	for !cur_eof(&l.cur) {
		ch := cur_peek(&l.cur)
		if is_ws(ch) || ch == '\n' || is_flow_indicator(ch) {
			break
		}
		cur_advance(&l.cur)
	}
	cloned, cerr := strings.clone(l.cur.src[start:l.cur.pos], l.cur.alloc)
	if cerr != nil {
		return Error{kind = .Alloc_Failed, mark = m, message = "out of memory"}
	}
	append(&l.tokens, Token{kind = .Tag, mark = m, text = cloned})
	return {}
}

@(private = "file", require_results)
fetch_quoted_scalar :: proc(l: ^Lexer, double: bool, m: Mark) -> Error {
	save_simple_key(l, m, len(l.tokens))
	l.simple_allowed = false
	l.after_map_value = false
	txt: string
	qerr: Error
	if double {
		txt, qerr = scan_double_quoted(&l.cur)
	} else {
		txt, qerr = scan_single_quoted(&l.cur)
	}
	if qerr.kind != .None { return qerr }
	st: Scalar_Style = .Double_Quoted if double else .Single_Quoted
	append(&l.tokens, Token{kind = .Scalar, mark = m, text = txt, style = st})
	return {}
}

@(private = "file", require_results)
fetch_plain_scalar :: proc(l: ^Lexer, m: Mark) -> Error {
	save_simple_key(l, m, len(l.tokens))
	l.simple_allowed = false
	l.after_map_value = false
	min_ind := current_indent(l) + 1
	if min_ind < 1 { min_ind = 1 }
	start_line := l.cur.line
	txt, perr := scan_plain_scalar(&l.cur, l.flow_level, min_ind, m)
	if perr.kind != .None { return perr }
	if l.cur.line > start_line {
		remove_simple_key(l)
		l.simple_allowed = l.flow_level == 0
	}
	append(&l.tokens, Token{kind = .Scalar, mark = m, text = txt, style = .Plain})
	return {}
}
