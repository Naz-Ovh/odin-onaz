// HTML tokenizer state used by view_make to prove every value is safe.
package html_template

Place_Kind :: enum u8 {
	Text,
	Tag_Open,
	Tag_Name,
	Tag_Attr,
	Tag_After_Eq,
	Attr_Quoted,
	Attr_Unquoted,
	Comment,
	Declaration,
	Script,
	Style,
	Rcdata,
}

Attr_Phase :: enum u8 {
	Before_Name,
	In_Name,
	After_Name,
}

Place_Group :: enum u8 {
	Text,
	Tag_Open,
	Tag_Name,
	Tag_Body,
	After_Equals,
	Attr_Quoted,
	Attr_Unquoted,
	Comment,
	Declaration,
	Script,
	Style,
	Rcdata,
}

Url_Scheme_State :: enum u8 {
	Open,
	Relative,
	Allowed,
	Bad,
}

Name_Error :: enum u8 {
	None,
	Split,
	Ambiguous,
}

Place :: struct {
	kind:                  Place_Kind,
	end_tag:               bool,
	tag_serial:            u32,
	attr_phase:            Attr_Phase,
	quote:                 u8,
	url_at_start:          bool,
	url_query:             bool,
	url_scheme_state:      Url_Scheme_State,
	url_scheme_had_value:  bool,
	url_scheme_dirty:      bool,
	url_scheme_overflow:   bool,
	url_slash_prefix:      bool,
	url_scheme_len:        u8,
	url_scheme_buf:        [16]u8,
	raw_phase:             u8,
	comment_dashes:        u8,
	decl_phase:            u8,
	tag_name:              [32]u8,
	tag_name_len:          u16,
	tag_name_overflow:     bool,
	attr_name:             [32]u8,
	attr_name_len:         u16,
	attr_name_overflow:    bool,
	tag_has_http_equiv:    bool,
	meta_content_value:    bool,
	meta_bad:              bool,
	script_comment_progress: u8,
	script_bad_comment:    bool,
	name_guard:            bool,
	name_ambiguous:        bool,
	name_error:            Name_Error,
	js:                    JS_State,
}

@(private)
lower_ascii :: #force_inline proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private)
is_ascii_alpha :: #force_inline proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

@(private)
name_append :: proc(buf: ^[32]u8, length: ^u16, overflow: ^bool, c: u8) {
	lc := lower_ascii(c)
	if int(length^) < len(buf) {
		buf[length^] = lc
	} else {
		overflow^ = true
	}
	length^ += 1
}

@(private)
name_eq :: proc(buf: [32]u8, length: u16, overflow: bool, s: string) -> bool {
	if overflow || int(length) != len(s) {
		return false
	}
	for i in 0 ..< len(s) {
		if buf[i] != s[i] {
			return false
		}
	}
	return true
}

@(private)
name_starts :: proc(buf: [32]u8, length: u16, s: string) -> bool {
	if int(length) < len(s) || len(s) > len(buf) {
		return false
	}
	for i in 0 ..< len(s) {
		if buf[i] != s[i] {
			return false
		}
	}
	return true
}

@(private)
tag_name_eq :: proc(p: Place, s: string) -> bool {
	return name_eq(p.tag_name, p.tag_name_len, p.tag_name_overflow, s)
}

@(private)
attr_name_eq :: proc(p: Place, s: string) -> bool {
	return name_eq(p.attr_name, p.attr_name_len, p.attr_name_overflow, s)
}

@(private)
attr_name_starts :: proc(p: Place, s: string) -> bool {
	return name_starts(p.attr_name, p.attr_name_len, s)
}

@(private)
raw_element_name :: proc(p: Place) -> string {
	switch p.kind {
	case .Script:
		return "script"
	case .Style:
		return "style"
	case .Rcdata:
		if tag_name_eq(p, "title") {
			return "title"
		}
		return "textarea"
	case .Text, .Tag_Open, .Tag_Name, .Tag_Attr, .Tag_After_Eq, .Attr_Quoted, .Attr_Unquoted, .Comment, .Declaration:
		return ""
	}
	return ""
}

@(private)
reset_attr :: proc(p: ^Place) {
	p.attr_name_len = 0
	p.attr_name_overflow = false
	p.attr_phase = .Before_Name
}

@(private)
name_open :: proc(p: Place) -> bool {
	if p.kind == .Tag_Open {
		return true
	}
	if p.kind == .Tag_Name && p.tag_name_len > 0 {
		return true
	}
	if p.kind == .Tag_Attr && p.attr_phase == .In_Name && p.attr_name_len > 0 {
		return true
	}
	if p.kind == .Script && p.raw_phase != 0 {
		return true
	}
	return false
}

@(private)
mark_name_boundary :: proc(p: ^Place) {
	if p.kind == .Tag_Name && p.tag_name_len > 0 {
		// The guard lets only the end of the name follow, so the tag name is complete here.
		p.kind = .Tag_Attr
		reset_attr(p)
		p.name_guard = true
	}
	if name_open(p^) || p.name_guard || p.name_ambiguous {
		p.name_guard = true
	}
}

@(private)
close_tag :: proc(p: ^Place) {
	was_end := p.end_tag
	p.end_tag = false
	reset_attr(p)
	p.attr_phase = .Before_Name
	reset_url_attr(p)
	p.tag_has_http_equiv = false
	p.meta_content_value = false
	p.name_guard = false
	p.name_ambiguous = false
	p.raw_phase = 0
	if was_end {
		p.kind = .Text
		return
	}
	if tag_name_eq(p^, "script") {
		p.kind = .Script
		p.script_comment_progress = 0
		reset_js(p)
	} else if tag_name_eq(p^, "style") {
		p.kind = .Style
	} else if tag_name_eq(p^, "textarea") || tag_name_eq(p^, "title") {
		p.kind = .Rcdata
	} else {
		p.kind = .Text
	}
}

// advance_raw_step updates raw text close-tag matching for one byte.
@(private)
advance_raw_step :: proc(p: ^Place, c: u8) {
	elem := raw_element_name(p^)
	if len(elem) == 0 {
		p.kind = .Text
		return
	}
	plen := int(2 + len(elem))
	phase := int(p.raw_phase)
	if phase == 0 {
		if c == '<' {
			p.raw_phase = 1
		}
		return
	}
	if phase < plen {
		expected: u8
		if phase == 1 {
			expected = '/'
		} else {
			expected = elem[phase - 2]
		}
		if lower_ascii(c) == expected {
			p.raw_phase = u8(phase + 1)
		} else if c == '<' {
			p.raw_phase = 1
		} else {
			p.raw_phase = 0
		}
		return
	}
	// phase == plen: matched "</element". Check the delimiter.
	if c == '>' {
		p.kind = .Text
		p.raw_phase = 0
		p.tag_serial += 1
		p.end_tag = false
		reset_attr(p)
	} else if is_space(c) || c == '/' {
		p.kind = .Tag_Attr
		p.end_tag = true
		p.raw_phase = 0
		p.tag_serial += 1
		reset_attr(p)
	} else {
		p.raw_phase = 0
		if c == '<' {
			p.raw_phase = 1
		}
	}
}

@(private)
advance_tag_open :: proc(p: ^Place, c: u8) -> bool {
	if c == '/' {
		p.end_tag = true
		return true
	}
	if c == '!' {
		p.kind = .Declaration
		p.decl_phase = 0
		return true
	}
	if c == '?' {
		p.kind = .Declaration
		p.decl_phase = 2
		return true
	}
	if is_ascii_alpha(c) {
		p.kind = .Tag_Name
		p.tag_name_len = 0
		p.tag_name_overflow = false
		name_append(&p.tag_name, &p.tag_name_len, &p.tag_name_overflow, c)
		return true
	}
	p.kind = .Text
	return false
}

@(private)
advance_tag_name :: proc(p: ^Place, c: u8) -> bool {
	if c == '>' {
		close_tag(p)
	} else if c == '/' {
		p.kind = .Tag_Attr
		reset_attr(p)
	} else if is_space(c) {
		p.kind = .Tag_Attr
		reset_attr(p)
	} else {
		name_append(&p.tag_name, &p.tag_name_len, &p.tag_name_overflow, c)
	}
	return true
}

@(private)
advance_tag_attr :: proc(p: ^Place, c: u8) -> bool {
	switch p.attr_phase {
	case .Before_Name:
		if is_space(c) || c == '/' {
			return true
		} else if c == '>' {
			close_tag(p)
		} else {
			reset_attr(p)
			name_append(&p.attr_name, &p.attr_name_len, &p.attr_name_overflow, c)
			p.attr_phase = .In_Name
		}
	case .In_Name:
		if c == '=' {
			finish_attr_name(p)
			p.kind = .Tag_After_Eq
		} else if is_space(c) {
			finish_attr_name(p)
			p.attr_phase = .After_Name
		} else if c == '>' {
			finish_attr_name(p)
			close_tag(p)
		} else if c == '/' {
			finish_attr_name(p)
			reset_attr(p)
		} else {
			name_append(&p.attr_name, &p.attr_name_len, &p.attr_name_overflow, c)
		}
	case .After_Name:
		if is_space(c) {
			return true
		} else if c == '=' {
			p.kind = .Tag_After_Eq
		} else if c == '>' {
			close_tag(p)
		} else if c == '/' {
			reset_attr(p)
		} else {
			reset_attr(p)
			name_append(&p.attr_name, &p.attr_name_len, &p.attr_name_overflow, c)
			p.attr_phase = .In_Name
		}
	}
	return true
}

@(private)
advance_after_eq :: proc(p: ^Place, c: u8) -> bool {
	if is_space(c) {
		return true
	}
	if c == '"' || c == '\'' {
		p.kind = .Attr_Quoted
		p.quote = c
		reset_url_attr(p)
		p.url_at_start = true
		return true
	}
	if c == '>' {
		close_tag(p)
		return true
	}
	p.kind = .Attr_Unquoted
	return false
}

@(private)
advance_quoted_attr :: proc(p: ^Place, c: u8) -> bool {
	if c == p.quote {
		p.kind = .Tag_Attr
		reset_attr(p)
		reset_url_attr(p)
		return true
	}
	if is_url_attr_name(p^) {
		url_feed_fixed(p, c)
	}
	return true
}

@(private)
advance_unquoted_attr :: proc(p: ^Place, c: u8) -> bool {
	if is_space(c) {
		p.kind = .Tag_Attr
		reset_attr(p)
	} else if c == '>' {
		close_tag(p)
	}
	return true
}

@(private)
advance_comment :: proc(p: ^Place, c: u8) -> bool {
	if c == '-' {
		if p.comment_dashes < 2 {
			p.comment_dashes += 1
		}
	} else if c == '>' && p.comment_dashes >= 2 {
		p.kind = .Text
		p.comment_dashes = 0
	} else {
		p.comment_dashes = 0
	}
	return true
}

@(private)
advance_declaration :: proc(p: ^Place, c: u8) -> bool {
	if p.decl_phase == 0 {
		if c == '-' {
			p.decl_phase = 1
			return true
		}
		p.decl_phase = 2
		return false
	}
	if p.decl_phase == 1 {
		if c == '-' {
			p.kind = .Comment
			p.comment_dashes = 0
			p.decl_phase = 0
			return true
		}
		p.decl_phase = 2
		return false
	}
	if c == '>' {
		p.kind = .Text
		p.decl_phase = 0
	}
	return true
}

// place_advance processes fixed template text through the HTML state machine.
@(private)
place_advance :: proc(p: ^Place, s: string) {
	i := 0
	for i < len(s) {
		c := s[i]
		if p.name_guard {
			allowed := c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' ||
				c == '/' || c == '=' || c == '>'
			if !allowed {
				if p.name_error == .None {
					p.name_error = .Split
				}
			} else if c == '=' && p.name_error == .None {
				if p.name_ambiguous {
					p.name_error = .Ambiguous
				} else if p.kind == .Tag_Attr && p.attr_phase == .Before_Name {
					p.name_error = .Split
				}
			}
			p.name_guard = false
			p.name_ambiguous = false
		}
		consumed := true
		switch p.kind {
		case .Text:
			if c == '<' {
				p.kind = .Tag_Open
				p.tag_serial += 1
				p.end_tag = false
				p.tag_name_len = 0
				p.tag_name_overflow = false
				p.tag_has_http_equiv = false
				p.meta_content_value = false
				p.name_guard = false
				p.name_ambiguous = false
				reset_attr(p)
			}
		case .Tag_Open:
			consumed = advance_tag_open(p, c)
		case .Tag_Name:
			consumed = advance_tag_name(p, c)
		case .Tag_Attr:
			consumed = advance_tag_attr(p, c)
		case .Tag_After_Eq:
			consumed = advance_after_eq(p, c)
		case .Attr_Quoted:
			consumed = advance_quoted_attr(p, c)
		case .Attr_Unquoted:
			consumed = advance_unquoted_attr(p, c)
		case .Comment:
			consumed = advance_comment(p, c)
		case .Declaration:
			consumed = advance_declaration(p, c)
		case .Script:
			script_scan_comment(p, c)
			steps := 0
			for !js_advance(p, c) {
				steps += 1
				if steps > 8 {
					p.js.mode = .Opaque
					break
				}
			}
			advance_raw_step(p, c)
		case .Style, .Rcdata:
			advance_raw_step(p, c)
		}
		if consumed {
			i += 1
		}
	}
}
