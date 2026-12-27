// Small JavaScript scanner for the fixed text of script elements.
package html_template

JS_Mode :: enum u8 {
	Code,
	Template_Code,
	Single,
	Double,
	Template,
	Line_Comment,
	Block_Comment,
	Regex,
	Regex_Class,
	Opaque,
}

JS_Frame :: struct {
	prev:       JS_Mode,
	expr_brace: u8,
}

JS_State :: struct {
	mode:          JS_Mode,
	return_mode:   JS_Mode,
	escape:          bool,
	slash_pending:   bool,
	slash_regex:     bool,
	slash_uncertain: bool,
	regex_allowed:   bool,
	regex_uncertain: bool,
	word_active:     bool,
	word_len:      u8,
	word:          [16]u8,
	tmpl_dollar:   bool,
	block_star:    bool,
	depth:         u8,
	frames:        [8]JS_Frame,
}

@(private)
reset_js :: proc(p: ^Place) {
	p.js = JS_State{regex_allowed = true}
}

@(private)
js_state_equal :: proc(a, b: JS_State) -> bool {
	if a.mode != b.mode || a.return_mode != b.return_mode || a.escape != b.escape ||
		a.slash_pending != b.slash_pending || a.slash_regex != b.slash_regex ||
		a.slash_uncertain != b.slash_uncertain || a.regex_allowed != b.regex_allowed ||
		a.regex_uncertain != b.regex_uncertain || a.word_active != b.word_active ||
		a.word_len != b.word_len || a.tmpl_dollar != b.tmpl_dollar ||
		a.block_star != b.block_star || a.depth != b.depth {
		return false
	}
	if a.word_active {
		for i in 0 ..< int(a.word_len) {
			if i >= len(a.word) || a.word[i] != b.word[i] {
				return false
			}
		}
	}
	for i in 0 ..< int(a.depth) {
		if i >= len(a.frames) || i >= len(b.frames) {
			return false
		}
		if a.frames[i].prev != b.frames[i].prev || a.frames[i].expr_brace != b.frames[i].expr_brace {
			return false
		}
	}
	return true
}

@(private)
js_ident_start :: #force_inline proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '$'
}

@(private)
js_ident_char :: #force_inline proc(c: u8) -> bool {
	return js_ident_start(c) || (c >= '0' && c <= '9')
}

@(private)
js_word_eq :: proc(st: ^JS_State, s: string) -> bool {
	if int(st.word_len) != len(s) {
		return false
	}
	for i in 0 ..< len(s) {
		if i >= len(st.word) || st.word[i] != s[i] {
			return false
		}
	}
	return true
}

@(private)
js_word_is_keyword :: proc(st: ^JS_State) -> bool {
	return js_word_eq(st, "return") || js_word_eq(st, "typeof") ||
		js_word_eq(st, "case") || js_word_eq(st, "in") || js_word_eq(st, "of") ||
		js_word_eq(st, "delete") || js_word_eq(st, "void") || js_word_eq(st, "new") ||
		js_word_eq(st, "throw") || js_word_eq(st, "else") || js_word_eq(st, "do") ||
		js_word_eq(st, "yield") || js_word_eq(st, "await") ||
		js_word_eq(st, "instanceof")
}

@(private)
js_finalize_word :: proc(st: ^JS_State) {
	st.regex_allowed = js_word_is_keyword(st)
	st.regex_uncertain = false
	st.word_active = false
	st.word_len = 0
}

@(private)
js_regex_before :: #force_inline proc(c: u8) -> bool {
	switch c {
	case '(', ',', '=', ':', '[', '!', '&', '|', '?', '{', ';', '+', '-', '*', '%', '~', '^', '<', '>':
		return true
	}
	return false
}

@(private)
js_enter_string :: proc(st: ^JS_State, parent: JS_Mode, mode: JS_Mode) {
	st.return_mode = parent
	st.mode = mode
	st.escape = false
	st.slash_pending = false
	st.slash_uncertain = false
}

@(private)
js_enter_comment :: proc(st: ^JS_State, parent: JS_Mode, block: bool) {
	st.return_mode = parent
	if block {
		st.mode = .Block_Comment
	} else {
		st.mode = .Line_Comment
	}
	st.block_star = false
	st.escape = false
}

@(private)
js_enter_template :: proc(st: ^JS_State, parent: JS_Mode) {
	if int(st.depth) >= len(st.frames) {
		st.mode = .Opaque
		return
	}
	st.frames[st.depth] = JS_Frame{prev = parent}
	st.depth += 1
	st.mode = .Template
	st.return_mode = .Template
	st.tmpl_dollar = false
	st.escape = false
	st.slash_pending = false
	st.slash_uncertain = false
	st.regex_allowed = false
	st.regex_uncertain = false
}

@(private)
js_close_template :: proc(st: ^JS_State) {
	if st.depth == 0 {
		st.mode = .Code
	} else {
		st.depth -= 1
		st.mode = st.frames[st.depth].prev
	}
	st.return_mode = st.mode
	st.regex_allowed = false
	st.regex_uncertain = false
	st.tmpl_dollar = false
	st.escape = false
	st.block_star = false
	st.slash_pending = false
	st.slash_regex = false
	st.slash_uncertain = false
	st.word_active = false
	st.word_len = 0
}

@(private)
js_step_string :: proc(st: ^JS_State, c: u8) -> bool {
	if st.escape {
		st.escape = false
		return true
	}
	if c == '\\' {
		st.escape = true
		return true
	}
	if (st.mode == .Single && c == '\'') || (st.mode == .Double && c == '"') {
		st.mode = st.return_mode
		st.return_mode = st.mode
		st.regex_allowed = false
		st.regex_uncertain = false
		st.escape = false
		st.slash_uncertain = false
	}
	return true
}

@(private)
js_step_template :: proc(st: ^JS_State, c: u8) -> bool {
	if st.escape {
		st.escape = false
		return true
	}
	if c == '\\' {
		st.escape = true
		return true
	}
	if st.tmpl_dollar {
		st.tmpl_dollar = false
		if c == '{' {
			if st.depth > 0 {
				st.frames[st.depth - 1].expr_brace = 0
			}
			st.mode = .Template_Code
			st.return_mode = .Template_Code
			st.regex_allowed = false
			st.regex_uncertain = false
			st.slash_uncertain = false
			return true
		}
		return false
	}
	if c == '`' {
		js_close_template(st)
		return true
	}
	if c == '$' {
		st.tmpl_dollar = true
	}
	return true
}

@(private)
js_step_comment :: proc(st: ^JS_State, c: u8) -> bool {
	if st.mode == .Line_Comment {
		if c == '\n' || c == '\r' {
			st.mode = st.return_mode
			st.return_mode = st.mode
		}
		return true
	}
	if st.block_star && c == '/' {
		st.block_star = false
		st.mode = st.return_mode
		st.return_mode = st.mode
	} else {
		st.block_star = c == '*'
	}
	return true
}

@(private)
js_step_regex :: proc(st: ^JS_State, c: u8) -> bool {
	if st.escape {
		st.escape = false
		return true
	}
	if c == '\\' {
		st.escape = true
		return true
	}
	if st.mode == .Regex_Class {
		if c == ']' {
			st.mode = .Regex
		}
		return true
	}
	if c == '[' {
		st.mode = .Regex_Class
		return true
	}
	if c == '/' {
		st.mode = st.return_mode
		st.return_mode = st.mode
		st.regex_allowed = false
		st.regex_uncertain = false
		st.escape = false
		st.slash_uncertain = false
	}
	return true
}

@(private)
js_step_pending_slash :: proc(st: ^JS_State, c: u8, code: JS_Mode) -> (handled: bool, consumed: bool) {
	if !st.slash_pending {
		return false, true
	}
	st.slash_pending = false
	st.slash_uncertain = false
	if c == '/' {
		js_enter_comment(st, code, false)
		return true, true
	}
	if c == '*' {
		js_enter_comment(st, code, true)
		return true, true
	}
	if st.slash_regex {
		st.mode = .Regex
		st.return_mode = code
		st.escape = false
		st.regex_allowed = false
		st.regex_uncertain = false
		return true, false
	}
	st.regex_allowed = true
	st.regex_uncertain = false
	return true, false
}

@(private)
js_step_code :: proc(st: ^JS_State, c: u8) -> bool {
	code := st.mode
	if handled, consumed := js_step_pending_slash(st, c, code); handled {
		return consumed
	}
	if st.word_active {
		if js_ident_char(c) {
			if int(st.word_len) < len(st.word) {
				st.word[st.word_len] = lower_ascii(c)
			}
			st.word_len += 1
			return true
		}
		js_finalize_word(st)
		return false
	}
	if code == .Template_Code {
		if c == '{' {
			if st.depth > 0 {
				frame := &st.frames[st.depth - 1]
				if frame.expr_brace < 255 {
					frame.expr_brace += 1
				}
			}
			st.regex_allowed = true
			st.regex_uncertain = false
			return true
		}
		if c == '}' {
			if st.depth > 0 && st.frames[st.depth - 1].expr_brace == 0 {
				st.mode = .Template
				st.return_mode = .Template
				st.tmpl_dollar = false
				st.escape = false
				st.block_star = false
				st.slash_pending = false
				st.slash_regex = false
				st.slash_uncertain = false
				st.regex_uncertain = false
				st.word_active = false
				st.word_len = 0
				return true
			}
			if st.depth > 0 && st.frames[st.depth - 1].expr_brace > 0 {
				st.frames[st.depth - 1].expr_brace -= 1
			}
			st.regex_allowed = false
			st.regex_uncertain = true
			return true
		}
	}
	if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' {
		return true
	}
	if c == '\'' {
		js_enter_string(st, code, .Single)
		return true
	}
	if c == '"' {
		js_enter_string(st, code, .Double)
		return true
	}
	if c == '`' {
		js_enter_template(st, code)
		return true
	}
	if c == '/' {
		st.slash_pending = true
		st.slash_regex = st.regex_allowed
		st.slash_uncertain = st.regex_uncertain
		return true
	}
	if js_ident_start(c) {
		st.word_active = true
		st.word_len = 1
		st.word[0] = lower_ascii(c)
		st.regex_allowed = false
		st.regex_uncertain = false
		return true
	}
	if c >= '0' && c <= '9' {
		st.regex_allowed = false
		st.regex_uncertain = false
		return true
	}
	if c == ')' || c == '}' {
		st.regex_allowed = false
		st.regex_uncertain = true
		return true
	}
	st.regex_allowed = js_regex_before(c)
	st.regex_uncertain = false
	return true
}

// js_advance consumes c in the current JavaScript state. When it returns
// false, the same byte must be processed again in the new state.
@(private)
js_advance :: proc(p: ^Place, c: u8) -> bool {
	st := &p.js
	switch st.mode {
	case .Opaque:
		return true
	case .Single, .Double:
		return js_step_string(st, c)
	case .Template:
		return js_step_template(st, c)
	case .Line_Comment, .Block_Comment:
		return js_step_comment(st, c)
	case .Regex, .Regex_Class:
		return js_step_regex(st, c)
	case .Code, .Template_Code:
		return js_step_code(st, c)
	}
	return true
}

// js_after_value records that a {{json}} value is an operand in script code.
@(private)
js_after_value :: proc(p: ^Place) {
	if p.kind != .Script {
		return
	}
	p.js.mode = .Code
	p.js.return_mode = .Code
	p.js.escape = false
	p.js.slash_pending = false
	p.js.slash_regex = false
	p.js.slash_uncertain = false
	p.js.word_active = false
	p.js.word_len = 0
	p.js.tmpl_dollar = false
	p.js.block_star = false
	p.js.depth = 0
	p.js.regex_allowed = false
	p.js.regex_uncertain = false
}

// script_scan_comment flags an HTML comment opener in script fixed text.
@(private)
script_scan_comment :: proc(p: ^Place, c: u8) {
	switch p.script_comment_progress {
	case 0:
		if c == '<' {
			p.script_comment_progress = 1
		}
	case 1:
		if c == '!' {
			p.script_comment_progress = 2
		} else if c == '<' {
			p.script_comment_progress = 1
		} else {
			p.script_comment_progress = 0
		}
	case 2:
		if c == '-' {
			p.script_comment_progress = 3
		} else if c == '<' {
			p.script_comment_progress = 1
		} else {
			p.script_comment_progress = 0
		}
	case 3:
		if c == '-' {
			p.script_bad_comment = true
			p.script_comment_progress = 0
		} else if c == '<' {
			p.script_comment_progress = 1
		} else {
			p.script_comment_progress = 0
		}
	}
}
