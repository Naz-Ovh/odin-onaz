// Place comparison, merging and value safety rules for the compiler.
package html_template

@(private)
place_group :: proc(p: Place) -> Place_Group {
	switch p.kind {
	case .Text:
		return .Text
	case .Tag_Open:
		return .Tag_Open
	case .Tag_Name:
		return .Tag_Name
	case .Tag_Attr:
		return .Tag_Body
	case .Tag_After_Eq:
		return .After_Equals
	case .Attr_Quoted:
		return .Attr_Quoted
	case .Attr_Unquoted:
		return .Attr_Unquoted
	case .Comment:
		return .Comment
	case .Declaration:
		return .Declaration
	case .Script:
		return .Script
	case .Style:
		return .Style
	case .Rcdata:
		return .Rcdata
	}
	return .Text
}

@(private)
same_tag :: proc(a, b: Place) -> bool {
	if a.tag_serial != b.tag_serial || a.end_tag != b.end_tag || a.tag_name_len != b.tag_name_len || a.tag_name_overflow != b.tag_name_overflow {
		return false
	}
	for i in 0 ..< int(a.tag_name_len) {
		if int(i) >= len(a.tag_name) {
			break
		}
		if a.tag_name[i] != b.tag_name[i] {
			return false
		}
	}
	return true
}

@(private)
same_attr_name :: proc(a, b: Place) -> bool {
	if a.attr_name_len != b.attr_name_len || a.attr_name_overflow != b.attr_name_overflow {
		return false
	}
	for i in 0 ..< int(a.attr_name_len) {
		if int(i) >= len(a.attr_name) {
			break
		}
		if a.attr_name[i] != b.attr_name[i] {
			return false
		}
	}
	return true
}

// place_same reports whether two places are in the same structural place.
@(private)
place_same :: proc(a, b: Place) -> bool {
	ga := place_group(a)
	if ga != place_group(b) {
		return false
	}
	switch ga {
	case .Text:
		return true
	case .Tag_Open, .Tag_Name:
		return same_tag(a, b)
	case .Tag_Body:
		return same_tag(a, b)
	case .After_Equals:
		return same_tag(a, b) && same_attr_name(a, b)
	case .Attr_Quoted:
		return same_tag(a, b) && same_attr_name(a, b) && a.quote == b.quote
	case .Attr_Unquoted:
		return same_tag(a, b) && same_attr_name(a, b)
	case .Comment:
		return true
	case .Declaration:
		return a.decl_phase == b.decl_phase
	case .Script:
		return a.raw_phase == b.raw_phase && js_state_equal(a.js, b.js)
	case .Style:
		return a.raw_phase == b.raw_phase
	case .Rcdata:
		return same_tag(a, b) && a.raw_phase == b.raw_phase
	}
	return false
}

// place_merge combines a start place and possible end places conservatively.
@(private)
merge_url_scheme :: proc(res: ^Place, ends: []Place) {
	bad := false
	open := false
	any_non_open := false
	had_value := false
	dirty := false
	have_base := false
	base_buf: [16]u8
	base_len: u8 = 0
	base_overflow := false
	same_buf := true
	for e in ends {
		if e.url_scheme_state == .Bad {
			bad = true
		}
		if e.url_scheme_state == .Open {
			open = true
		} else {
			any_non_open = true
		}
		had_value = had_value || e.url_scheme_had_value
		dirty = dirty || e.url_scheme_dirty
		if e.url_scheme_state == .Open {
			if !have_base {
				have_base = true
				base_buf = e.url_scheme_buf
				base_len = e.url_scheme_len
				base_overflow = e.url_scheme_overflow
			} else if e.url_scheme_len != base_len || e.url_scheme_overflow != base_overflow {
				same_buf = false
			} else if !base_overflow {
				for i in 0 ..< int(base_len) {
					if i >= len(e.url_scheme_buf) || i >= len(base_buf) || e.url_scheme_buf[i] != base_buf[i] {
						same_buf = false
						break
					}
				}
			}
		}
	}
	if bad {
		res.url_scheme_state = .Bad
		res.url_scheme_had_value = had_value
		res.url_scheme_dirty = dirty
		res.url_scheme_len = 0
		res.url_scheme_overflow = false
		res.url_scheme_buf = {}
		return
	}
	if open {
		res.url_scheme_state = .Open
		res.url_scheme_had_value = had_value
		if have_base && same_buf && !any_non_open {
			res.url_scheme_buf = base_buf
			res.url_scheme_len = base_len
			res.url_scheme_overflow = base_overflow
			res.url_scheme_dirty = dirty
		} else {
			res.url_scheme_buf = {}
			res.url_scheme_len = 0
			res.url_scheme_overflow = false
			res.url_scheme_dirty = true
		}
		return
	}
	res.url_scheme_state = .Relative
	res.url_scheme_had_value = had_value
	res.url_scheme_dirty = false
	res.url_scheme_len = 0
	res.url_scheme_overflow = false
	res.url_scheme_buf = {}
}

@(private)
merge_tag_body_names :: proc(res: ^Place, ends: []Place) {
	res.kind = .Tag_Attr
	res.attr_phase = .Before_Name
	res.attr_name_len = 0
	res.attr_name_overflow = false
	res.name_guard = false
	res.name_ambiguous = false
	if len(ends) == 0 {
		return
	}
	all_open := true
	any_pending := false
	same_name := true
	first_open: Place
	have_first := false
	for e in ends {
		e_open := e.kind == .Tag_Attr && e.attr_phase == .In_Name && e.attr_name_len > 0
		if e_open || e.name_ambiguous || e.name_guard {
			any_pending = true
		}
		if e_open && !e.name_ambiguous {
			if !have_first {
				first_open = e
				have_first = true
			} else if !same_attr_name(first_open, e) {
				same_name = false
			}
		} else {
			all_open = false
		}
	}
	if !any_pending {
		return
	}
	if all_open && same_name && have_first {
		res.attr_phase = .In_Name
		res.attr_name = first_open.attr_name
		res.attr_name_len = first_open.attr_name_len
		res.attr_name_overflow = first_open.attr_name_overflow
		res.name_guard = true
		res.name_ambiguous = false
	} else {
		res.name_guard = true
		res.name_ambiguous = true
	}
}

// place_merge combines a start place and possible end places conservatively.
@(private)
place_merge :: proc(start: Place, ends: []Place) -> Place {
	res := start
	group := place_group(start)
	switch group {
	case .Text:
		res.kind = .Text
	case .Tag_Open:
		res.kind = .Tag_Open
	case .Tag_Name:
		res.kind = .Tag_Name
	case .Tag_Body:
		merge_tag_body_names(&res, ends)
	case .After_Equals:
		res.kind = .Tag_After_Eq
	case .Attr_Quoted:
		res.kind = .Attr_Quoted
		at_start := false
		query := false
		slash_prefix := false
		for e in ends {
			at_start = at_start || e.url_at_start
			query = query || e.url_query
			slash_prefix = slash_prefix || e.url_slash_prefix
		}
		res.url_at_start = at_start
		res.url_query = query
		res.url_slash_prefix = slash_prefix
		merge_url_scheme(&res, ends)
	case .Attr_Unquoted:
		res.kind = .Attr_Unquoted
	case .Comment:
		res.kind = .Comment
		dashes := start.comment_dashes
		for e in ends {
			if e.comment_dashes > dashes {
				dashes = e.comment_dashes
			}
		}
		res.comment_dashes = dashes
	case .Declaration:
		res.kind = .Declaration
	case .Script:
		res.kind = .Script
	case .Style:
		res.kind = .Style
	case .Rcdata:
		res.kind = .Rcdata
	}
	for e in ends {
		res.tag_has_http_equiv = res.tag_has_http_equiv || e.tag_has_http_equiv
		res.meta_content_value = res.meta_content_value || e.meta_content_value
		res.meta_bad = res.meta_bad || e.meta_bad
		res.script_bad_comment = res.script_bad_comment || e.script_bad_comment
		if e.name_error != .None && res.name_error == .None {
			res.name_error = e.name_error
		}
	}
	return res
}

// place_value_mode picks the escape mode for a value at p.
@(private)
place_value_mode :: proc(p: Place, json: bool) -> (mode: Value_Mode, kind: Error_Kind, detail: string, ok: bool) {
	if p.kind == .Script || p.kind == .Style || p.kind == .Rcdata {
		if p.raw_phase != 0 {
			return .Text, .Unsafe_Place, "value inside a closing tag", false
		}
	}
	switch p.kind {
	case .Text:
		if json {
			return .Text, .Unsafe_Place, "json values are only allowed inside script", false
		}
		return .Text, .None, "", true
	case .Rcdata:
		if json {
			return .Text, .Unsafe_Place, "json values are only allowed inside script", false
		}
		return .Text, .None, "", true
	case .Attr_Quoted:
		if json {
			return .Text, .Unsafe_Place, "json values are only allowed inside script", false
		}
		if tag_name_eq(p, "animate") || tag_name_eq(p, "animatemotion") ||
			tag_name_eq(p, "animatetransform") || tag_name_eq(p, "set") {
			return .Text, .Unsafe_Place, "value in an SVG animation attribute", false
		}
		if tag_name_eq(p, "meta") && attr_name_eq(p, "content") && p.tag_has_http_equiv {
			return .Text, .Unsafe_Place, "value in a meta refresh content attribute", false
		}
		switch place_attr_kind(p) {
		case .Event:
			return .Text, .Unsafe_Place, "value in an event handler attribute", false
		case .Style:
			return .Text, .Unsafe_Place, "value in a style attribute", false
		case .Srcset:
			return .Text, .Unsafe_Place, "value in a srcset attribute", false
		case .Srcdoc:
			return .Text, .Unsafe_Place, "value in a srcdoc attribute", false
		case .Url:
			if p.url_scheme_state == .Bad {
				return .Text, .Unsafe_Place, "value after an unsafe URL scheme", false
			}
			if p.url_scheme_state == .Open {
				if p.url_at_start {
					return .Url_Start, .None, "", true
				}
				return .Url_Scheme_Open, .None, "", true
			}
			if p.url_query {
				return .Url_Query, .None, "", true
			}
			if p.url_slash_prefix {
				return .Url_Slash_Prefix, .None, "", true
			}
			return .Url_Path, .None, "", true
		case .Normal:
			return .Attr, .None, "", true
		}
	case .Attr_Unquoted:
		return .Text, .Unsafe_Place, "value in an unquoted attribute", false
	case .Script:
		if !json {
			return .Text, .Unsafe_Place, "value inside script needs json", false
		}
		switch p.js.mode {
		case .Code:
			if p.js.slash_pending && p.js.slash_regex {
				return .Text, .Unsafe_Place, "value inside a regular expression", false
			}
			if p.js.slash_pending && p.js.slash_uncertain {
				return .Text, .Unsafe_Place, "value directly after an ambiguous '/'", false
			}
			return .Json, .None, "", true
		case .Single, .Double:
			return .Text, .Unsafe_Place, "value inside a JavaScript string", false
		case .Template, .Template_Code:
			return .Text, .Unsafe_Place, "value inside a template literal", false
		case .Line_Comment, .Block_Comment:
			return .Text, .Unsafe_Place, "value inside a JavaScript comment", false
		case .Regex, .Regex_Class:
			return .Text, .Unsafe_Place, "value inside a regular expression", false
		case .Opaque:
			return .Text, .Unsafe_Place, "value in an unsupported script state", false
		}
	case .Style:
		return .Text, .Unsafe_Place, "value inside a style element", false
	case .Comment:
		return .Text, .Unsafe_Place, "value inside an HTML comment", false
	case .Declaration:
		return .Text, .Unsafe_Place, "value inside markup declaration", false
	case .Tag_Open, .Tag_Name, .Tag_Attr, .Tag_After_Eq:
		return .Text, .Unsafe_Place, "value in a tag or attribute name", false
	}
	return .Text, .Unsafe_Place, "value in an unsafe place", false
}
