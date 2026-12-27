// URL attribute tracking: scheme state, safe schemes and prefixed names.
package html_template

// attr_suffix_eq compares the part after the last ':' in attr_name.
@(private)
attr_suffix_eq :: proc(p: Place, s: string) -> bool {
	if p.attr_name_overflow {
		return false
	}
	n := int(p.attr_name_len)
	if n > len(p.attr_name) {
		return false
	}
	start := 0
	for i in 0 ..< n {
		if p.attr_name[i] == ':' {
			start = i + 1
		}
	}
	if n - start != len(s) {
		return false
	}
	for i in 0 ..< len(s) {
		if p.attr_name[start + i] != s[i] {
			return false
		}
	}
	return true
}

Attr_Kind :: enum u8 {
	Normal,
	Url,
	Event,
	Style,
	Srcset,
	Srcdoc,
}

@(private)
is_url_attr_name :: proc(p: Place) -> bool {
	return attr_suffix_eq(p, "href") ||
		attr_suffix_eq(p, "src") ||
		attr_suffix_eq(p, "action") ||
		attr_suffix_eq(p, "formaction") ||
		attr_suffix_eq(p, "poster") ||
		attr_suffix_eq(p, "cite") ||
		attr_suffix_eq(p, "data") ||
		attr_suffix_eq(p, "background") ||
		attr_suffix_eq(p, "ping") ||
		attr_suffix_eq(p, "manifest") ||
		attr_suffix_eq(p, "longdesc") ||
		attr_suffix_eq(p, "codebase") ||
		attr_suffix_eq(p, "classid") ||
		attr_suffix_eq(p, "archive") ||
		attr_suffix_eq(p, "usemap") ||
		attr_suffix_eq(p, "icon") ||
		attr_suffix_eq(p, "profile") ||
		attr_suffix_eq(p, "lowsrc") ||
		attr_suffix_eq(p, "dynsrc")
}

@(private)
place_attr_kind :: proc(p: Place) -> Attr_Kind {
	if attr_name_starts(p, "on") && p.attr_name_len > 2 {
		return .Event
	}
	if attr_suffix_eq(p, "style") {
		return .Style
	}
	if attr_suffix_eq(p, "srcset") {
		return .Srcset
	}
	if attr_suffix_eq(p, "srcdoc") {
		return .Srcdoc
	}
	if is_url_attr_name(p) {
		return .Url
	}
	return .Normal
}

@(private)
reset_url_attr :: proc(p: ^Place) {
	p.url_at_start = false
	p.url_query = false
	p.url_scheme_state = .Open
	p.url_scheme_had_value = false
	p.url_scheme_dirty = false
	p.url_scheme_overflow = false
	p.url_slash_prefix = false
	p.url_scheme_len = 0
	p.url_scheme_buf = {}
}

@(private)
finish_attr_name :: proc(p: ^Place) {
	if !tag_name_eq(p^, "meta") {
		return
	}
	if attr_name_eq(p^, "http-equiv") {
		p.tag_has_http_equiv = true
		if p.meta_content_value {
			p.meta_bad = true
		}
	}
}

@(private)
url_feed_fixed :: proc(p: ^Place, c: u8) {
	if c == '?' || c == '#' {
		if p.url_at_start {
			p.url_slash_prefix = false
		} else {
			p.url_slash_prefix = false
		}
		p.url_query = true
		p.url_at_start = false
		if p.url_scheme_state == .Open {
			p.url_scheme_state = .Relative
			p.url_scheme_len = 0
			p.url_scheme_dirty = false
			p.url_scheme_overflow = false
		}
		return
	}
	if c == '/' {
		if p.url_at_start {
			p.url_slash_prefix = true
		} else {
			p.url_slash_prefix = false
		}
		p.url_at_start = false
		if p.url_scheme_state == .Open {
			p.url_scheme_state = .Relative
			p.url_scheme_len = 0
			p.url_scheme_dirty = false
			p.url_scheme_overflow = false
		}
		return
	}
	if c <= 0x20 || c == 0x7f {
		if p.url_slash_prefix && !(c == '\t' || c == '\n' || c == '\r') {
			p.url_slash_prefix = false
		}
		if p.url_scheme_state == .Open {
			if c == '\t' || c == '\n' || c == '\r' {
				return
			}
			if p.url_scheme_len == 0 && !p.url_scheme_dirty && !p.url_scheme_had_value {
				return
			}
			p.url_scheme_dirty = true
		}
		return
	}
	if p.url_at_start {
		p.url_slash_prefix = false
	} else {
		p.url_slash_prefix = false
	}
	p.url_at_start = false
	if p.url_scheme_state != .Open {
		return
	}
	if c == '&' {
		p.url_scheme_state = .Bad
		return
	}
	if c == ':' {
		allowed := false
		if !p.url_scheme_dirty && !p.url_scheme_overflow && !p.url_scheme_had_value {
			s := string(p.url_scheme_buf[:int(p.url_scheme_len)])
			allowed = s == "http" || s == "https" || s == "mailto" || s == "tel"
		}
		p.url_scheme_state = .Allowed if allowed else .Bad
		p.url_scheme_len = 0
		return
	}
	if int(p.url_scheme_len) < len(p.url_scheme_buf) {
		p.url_scheme_buf[p.url_scheme_len] = lower_ascii(c)
	} else {
		p.url_scheme_overflow = true
	}
	p.url_scheme_len += 1
}

@(private)
place_after_url_value :: proc(p: ^Place) {
	if p.kind == .Attr_Quoted && is_url_attr_name(p^) && p.url_scheme_state == .Open {
		p.url_scheme_had_value = true
	}
}
