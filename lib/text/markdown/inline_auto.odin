// GFM bare URL, www and email autolink detection and link emission.
package markdown

// emit_plain_run emits text and, when enabled, GFM bare autolinks.
@(private, require_results)
emit_plain_run :: proc(st: ^Inline_State, start, end: int) -> bool {
	if start >= end {
		return true
	}
	if !st.ctx.opts.gfm_autolinks || len(st.brackets) > 0 {
		return add_text_event(st, st.s[start:end])
	}
	p := start
	for p < end {
		cand := find_gfm_autolink(st, p, end)
		if !cand.ok {
			return add_text_event(st, st.s[p:end])
		}
		if cand.start > p {
			if !add_text_event(st, st.s[p:cand.start]) {
				return false
			}
		}
		if !add_event_tok(st, Event{kind = .Start, tag = .Link, url = cand.url}) {
			return false
		}
		if !add_text_event(st, st.s[cand.start:cand.end]) {
			return false
		}
		if !add_event_tok(st, Event{kind = .End, tag = .Link}) {
			return false
		}
		p = cand.end
	}
	return true
}

Gfm_Autolink :: struct {
	start: int,
	end:   int,
	url:   string,
	ok:    bool,
}

// find_gfm_autolink finds the earliest bare URL/www/email candidate in a run.
@(private, require_results)
find_gfm_autolink :: proc(st: ^Inline_State, from, end: int) -> Gfm_Autolink {
	s := st.s
	i := from
	for i < end {
		hit := find_autolink_anchor(st.bytes, i, end)
		if hit >= end {
			return {}
		}
		c := s[hit]
		if c == '@' {
			ls := hit
			for ls > from && is_email_local(s[ls - 1]) {
				ls -= 1
			}
			if ls < hit {
				le := hit + 1
				for le < end && is_email_domain(s[le]) {
					le += 1
				}
				if valid_email_span(s[ls:le]) {
					url, ok := concat_owned(st.ctx, "mailto:", s[ls:le])
					if ok {
						return Gfm_Autolink{start = ls, end = le, url = url, ok = true}
					}
				}
			}
			i = hit + 1
			continue
		}
		if c == ':' {
			scheme_len := 0
			if hit >= from + 7 && s[hit - 4:hit] == "http" && hit + 3 <= end &&
				s[hit:hit + 3] == "://" {
				scheme_len = 4
			} else if hit >= from + 8 && s[hit - 5:hit] == "https" && hit + 3 <= end &&
				s[hit:hit + 3] == "://" {
				scheme_len = 5
			}
			if scheme_len > 0 {
				ls := hit - scheme_len
				if ls == from || !is_alnum_byte(s[ls - 1]) {
					le := scan_url_end(s, hit + 3, end)
					le = trim_url_trailing(s, ls, le)
					if le > hit + 3 {
						return Gfm_Autolink{start = ls, end = le, url = s[ls:le], ok = true}
					}
				}
			}
			i = hit + 1
			continue
		}
		if c == 'w' && has_prefix_at(s, hit, end, "www.") {
			if hit == from || !is_alnum_byte(s[hit - 1]) {
				le := scan_url_end(s, hit + 4, end)
				le = trim_url_trailing(s, hit, le)
				if le > hit + 4 && contains_byte(s[hit:le], '.') {
					url, ok := concat_owned(st.ctx, "http://", s[hit:le])
					if ok {
						return Gfm_Autolink{start = hit, end = le, url = url, ok = true}
					}
				}
			}
		}
		i = hit + 1
	}
	return {}
}

@(private, require_results)
has_prefix_at :: proc(s: string, pos, end: int, lit: string) -> bool {
	if pos + len(lit) > end {
		return false
	}
	return s[pos:pos + len(lit)] == lit
}

@(private, require_results)
is_alnum_byte :: #force_inline proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z'
}

@(private, require_results)
is_email_local :: #force_inline proc "contextless" (c: u8) -> bool {
	return is_alnum_byte(c) || c == '.' || c == '_' || c == '+' || c == '-' || c == '%'
}

@(private, require_results)
is_email_domain :: #force_inline proc "contextless" (c: u8) -> bool {
	return is_alnum_byte(c) || c == '.' || c == '-'
}

@(private, require_results)
valid_email_span :: proc(span: string) -> bool {
	at := -1
	for i in 0 ..< len(span) {
		if span[i] == '@' {
			if at >= 0 {
				return false
			}
			at = i
		}
	}
	if at <= 0 || at >= len(span) - 1 {
		return false
	}
	domain := span[at + 1:]
	if domain[0] == '.' || domain[len(domain) - 1] == '.' {
		return false
	}
	has_dot := false
	for i in 0 ..< len(domain) {
		if domain[i] == '.' {
			has_dot = true
		}
	}
	return has_dot
}

@(private, require_results)
scan_url_end :: proc(s: string, start, end: int) -> int {
	i := start
	for i < end {
		c := s[i]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '<' || c == '>' {
			break
		}
		i += 1
	}
	return i
}

@(private, require_results)
trim_url_trailing :: proc(s: string, start, stop: int) -> int {
	end := stop
	for end > start {
		c := s[end - 1]
		if c == '.' || c == ',' || c == ':' || c == ';' || c == '!' || c == '?' ||
			c == '"' || c == '\'' {
			end -= 1
			continue
		}
		if c == ')' {
			opens := 0
			closes := 0
			for i in start ..< end {
				if s[i] == '(' {
					opens += 1
				} else if s[i] == ')' {
					closes += 1
				}
			}
			if closes > opens {
				end -= 1
				continue
			}
		}
		break
	}
	return end
}

// concat_owned builds a prefixed owned string.
@(private, require_results)
concat_owned :: proc(ctx: ^Parse_Ctx, prefix, body: string) -> (string, bool) {
	buf: [dynamic]u8
	buf.allocator = ctx.allocator
	if _, err := append(&buf, ..transmute([]u8)prefix); err != nil {
		delete(buf)
		ctx_fail(ctx, .Out_Of_Memory)
		return "", false
	}
	if _, err := append(&buf, ..transmute([]u8)body); err != nil {
		delete(buf)
		ctx_fail(ctx, .Out_Of_Memory)
		return "", false
	}
	return own_buffer(ctx, &buf)
}

