// Inline link/reference brackets, destinations, titles, angle autolinks and HTML tags.
package markdown

Inline_Link_Target :: struct {
	end:   int,
	url:   string,
	title: string,
	ok:    bool,
}

// close_bracket tries inline/reference/shortcut links when seeing ].
@(private, require_results)
close_bracket :: proc(st: ^Inline_State) -> bool {
	s := st.s
	pos := st.pos
	bi := len(st.brackets) - 1
	for bi >= 0 && !st.brackets[bi].active {
		bi -= 1
	}
	if bi < 0 {
		if !add_text_event(st, s[pos:pos + 1]) {
			return false
		}
		st.pos = pos + 1
		return true
	}
	br := st.brackets[bi]
	target: Inline_Link_Target
	if pos + 1 < len(s) && s[pos + 1] == '(' {
		target = parse_inline_link(st, pos + 1)
	}
	if !target.ok {
		target = lookup_reference_link(st, br, pos)
	}
	if !target.ok {
		for len(st.brackets) > bi {
			pop(&st.brackets)
		}
		if !add_text_event(st, s[pos:pos + 1]) {
			return false
		}
		st.pos = pos + 1
		return true
	}
	if !process_emphasis(st, br.delim_base) {
		return false
	}
	for k in br.delim_base ..< len(st.delims) {
		st.delims[k].active = false
	}
	if !br.image {
		for k in 0 ..< bi {
			st.brackets[k].active = false
		}
	}
	url, ok := decode_inline_slice(st.ctx, target.url)
	if !ok {
		return false
	}
	title, ok2 := decode_inline_slice(st.ctx, target.title)
	if !ok2 {
		return false
	}
	tag := Tag_Kind.Image if br.image else Tag_Kind.Link
	op := &st.toks[br.tok]
	op.ev_kind = .Start
	op.tag = tag
	op.url = url
	op.title = title
	op.text = ""
	if !add_event_tok(st, Event{kind = .End, tag = tag}) {
		return false
	}
	for len(st.brackets) > bi {
		pop(&st.brackets)
	}
	st.pos = target.end
	return true
}

// lookup_reference_link resolves [text][label], [text][] and [text].
@(private, require_results)
lookup_reference_link :: proc(st: ^Inline_State, br: Inline_Bracket, close_pos: int) -> Inline_Link_Target {
	s := st.s
	if close_pos + 1 < len(s) && s[close_pos + 1] == '[' {
		q := close_pos + 2
		closed := -1
		for q < len(s) {
			if s[q] == '\\' && q + 1 < len(s) {
				q += 2
				continue
			}
			if s[q] == '[' {
				return {}
			}
			if s[q] == ']' {
				closed = q
				break
			}
			q += 1
		}
		if closed < 0 {
			return {}
		}
		raw := s[close_pos + 2:closed]
		if len(raw) == 0 {
			raw = s[br.pos_after_open:close_pos]
		}
		ref, found := find_ref(st.ctx, raw)
		if !found {
			return {}
		}
		return Inline_Link_Target{end = closed + 1, url = ref.url, title = ref.title, ok = true}
	}
	raw := s[br.pos_after_open:close_pos]
	ref, found := find_ref(st.ctx, raw)
	if !found {
		return {}
	}
	return Inline_Link_Target{end = close_pos + 1, url = ref.url, title = ref.title, ok = true}
}

// find_ref normalizes raw and searches collected definitions.
@(private, require_results)
find_ref :: proc(ctx: ^Parse_Ctx, raw: string) -> (Reference, bool) {
	label, ok := normalize_label_alloc(raw, ctx.allocator)
	if !ok {
		return {}, false
	}
	defer delete(label, ctx.allocator)
	for ref in ctx.refs {
		if ref.label == label {
			return ref, true
		}
	}
	return {}, false
}

// parse_inline_link parses (destination "title").
@(private, require_results)
parse_inline_link :: proc(st: ^Inline_State, open_pos: int) -> Inline_Link_Target {
	s := st.s
	i := skip_inline_ws(s, open_pos + 1)
	if i < len(s) && s[i] == ')' {
		return Inline_Link_Target{end = i + 1, ok = true}
	}
	if i >= len(s) {
		return {}
	}
	url := ""
	if s[i] == '<' {
		start := i + 1
		q := start
		closed := false
		for q < len(s) {
			c := s[q]
			if c == '\n' || c == '\r' || c == '<' {
				return {}
			}
			if c == '\\' && q + 1 < len(s) {
				q += 2
				continue
			}
			if c == '>' {
				url = s[start:q]
				closed = true
				q += 1
				break
			}
			q += 1
		}
		if !closed {
			return {}
		}
		i = q
	} else {
		start := i
		depth := 0
		for i < len(s) {
			c := s[i]
			if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
				break
			}
			if c == '\\' && i + 1 < len(s) {
				i += 2
				continue
			}
			if c == '(' {
				depth += 1
				if depth > 32 {
					return {}
				}
			} else if c == ')' {
				if depth == 0 {
					break
				}
				depth -= 1
			}
			i += 1
		}
		if i == start || depth != 0 {
			return {}
		}
		url = s[start:i]
	}
	i = skip_inline_ws(s, i)
	if i < len(s) && s[i] == ')' {
		return Inline_Link_Target{end = i + 1, url = url, ok = true}
	}
	if i >= len(s) {
		return {}
	}
	t, after_title, tok := parse_inline_title(s, i)
	if !tok {
		return {}
	}
	i = skip_inline_ws(s, after_title)
	if i < len(s) && s[i] == ')' {
		return Inline_Link_Target{end = i + 1, url = url, title = t, ok = true}
	}
	return {}
}

// parse_inline_title parses a quoted or parenthesized inline link title.
@(private, require_results)
parse_inline_title :: proc(s: string, pos: int) -> (string, int, bool) {
	i := pos
	open := s[i]
	close: u8 = 0
	if open == '"' || open == '\'' {
		close = open
	} else if open == '(' {
		close = ')'
	} else {
		return "", pos, false
	}
	i += 1
	start := i
	for i < len(s) {
		c := s[i]
		if c == '\\' && i + 1 < len(s) {
			i += 2
			continue
		}
		if c == close {
			return s[start:i], i + 1, true
		}
		i += 1
	}
	return "", pos, false
}

// skip_inline_ws skips spaces, tabs and line endings inside link syntax.
@(private, require_results)
skip_inline_ws :: proc(s: string, pos: int) -> int {
	p := pos
	for p < len(s) {
		c := s[p]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
			p += 1
		} else {
			break
		}
	}
	return p
}

// parse_angle handles angle autolinks and inline raw HTML.
@(private, require_results)
parse_angle :: proc(st: ^Inline_State) -> bool {
	s := st.s
	start := st.pos
	if end, url, kind, ok := scan_angle_autolink(s, start); ok {
		if kind == 2 {
			mu, mok := concat_owned(st.ctx, "mailto:", url)
			if !mok {
				return false
			}
			url = mu
		}
		if !add_event_tok(st, Event{kind = .Start, tag = .Link, url = url}) {
			return false
		}
		if !add_text_event(st, s[start + 1:end - 1]) {
			return false
		}
		if !add_event_tok(st, Event{kind = .End, tag = .Link}) {
			return false
		}
		st.pos = end
		return true
	}
	if end, ok := scan_inline_html(s, start); ok {
		if st.ctx.opts.allow_raw_html {
			if !add_event_tok(st, Event{kind = .Html, tag = .Document, text = s[start:end]}) {
				return false
			}
		}
		st.pos = end
		return true
	}
	if !add_text_event(st, s[start:start + 1]) {
		return false
	}
	st.pos = start + 1
	return true
}

// scan_angle_autolink matches <scheme:...> and <email@domain>.
@(private, require_results)
scan_angle_autolink :: proc(s: string, start: int) -> (end: int, url: string, kind: u8, ok: bool) {
	q := start + 1
	for q < len(s) {
		c := s[q]
		if c == '>' {
			break
		}
		if c == '\n' || c == '\r' || c == '<' || c == ' ' || c == '\t' {
			return 0, "", 0, false
		}
		q += 1
	}
	if q >= len(s) || q == start + 1 {
		return 0, "", 0, false
	}
	inner := s[start + 1:q]
	if is_uri_autolink(inner) {
		return q + 1, inner, 1, true
	}
	if is_email_span(inner) {
		return q + 1, inner, 2, true
	}
	return 0, "", 0, false
}

@(private, require_results)
is_uri_autolink :: proc(s: string) -> bool {
	if len(s) < 3 || !(s[0] >= 'A' && s[0] <= 'Z' || s[0] >= 'a' && s[0] <= 'z') {
		return false
	}
	i := 1
	for i < len(s) {
		c := s[i]
		if c == ':' {
			return i >= 2 && i <= 32
		}
		if !(is_alnum_byte(c) || c == '+' || c == '.' || c == '-') {
			return false
		}
		i += 1
	}
	return false
}

@(private, require_results)
is_email_span :: proc(s: string) -> bool {
	at := -1
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '@' {
			if at >= 0 {
				return false
			}
			at = i
		} else if !(is_email_local(c) || c == '.') {
			return false
		}
	}
	if at <= 0 || at >= len(s) - 1 {
		return false
	}
	domain := s[at + 1:]
	if domain[0] == '.' || domain[len(domain) - 1] == '.' {
		return false
	}
	for i in 0 ..< len(domain) {
		c := domain[i]
		if !(is_alnum_byte(c) || c == '-' || c == '.') {
			return false
		}
	}
	return contains_byte(domain, '.')
}

// scan_inline_html scans comments, declarations and simple open/close tags.
@(private, require_results)
scan_inline_html :: proc(s: string, start: int) -> (int, bool) {
	if start + 1 >= len(s) {
		return 0, false
	}
	if start + 3 < len(s) && s[start:start + 4] == "<!--" {
		scan := start + 4
		for scan + 2 < len(s) {
			if s[scan:scan + 3] == "-->" {
				return scan + 3, true
			}
			scan += 1
		}
		return 0, false
	}
	if s[start + 1] == '?' {
		scan := start + 2
		for scan + 1 < len(s) {
			if s[scan] == '?' && s[scan + 1] == '>' {
				return scan + 2, true
			}
			scan += 1
		}
		return 0, false
	}
	if start + 8 < len(s) && s[start:start + 9] == "<![CDATA[" {
		scan := start + 9
		for scan + 2 < len(s) {
			if s[scan:scan + 3] == "]]>" {
				return scan + 3, true
			}
			scan += 1
		}
		return 0, false
	}
	p := start + 1
	if p < len(s) && s[p] == '/' {
		p += 1
	}
	if p >= len(s) || !(s[p] >= 'A' && s[p] <= 'Z' || s[p] >= 'a' && s[p] <= 'z') {
		return 0, false
	}
	for p < len(s) && (is_alnum_byte(s[p]) || s[p] == '-') {
		p += 1
	}
	for p < len(s) {
		c := s[p]
		if c == '>' {
			return p + 1, true
		}
		if c == '"' || c == '\'' {
			quote := c
			p += 1
			for p < len(s) && s[p] != quote {
				p += 1
			}
			if p >= len(s) {
				return 0, false
			}
			p += 1
			continue
		}
		p += 1
	}
	return 0, false
}

