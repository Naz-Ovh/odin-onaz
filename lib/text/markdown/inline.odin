// Inline parser: zero-copy text runs, code spans, emphasis delimiter stack,
// links/images/references, entities, autolinks and hard/soft breaks.
package markdown

// build_inline_source materializes one contiguous inline string for a block.
@(private, require_results)
build_inline_source :: proc(ctx: ^Parse_Ctx, pend: Inline_Pending) -> (string, bool) {
	if pend.piece_count <= 0 {
		return "", true
	}
	pieces := ctx.pieces[pend.piece_start:pend.piece_start + pend.piece_count]
	if pend.piece_count == 1 {
		return pieces[0], true
	}
	return make_joined_text(ctx, pieces, 0, len(pieces), 0, false)
}

Inline_Tok_Kind :: enum u8 {
	Event,
	Delim,
}

Inline_Tok :: struct {
	kind:           Inline_Tok_Kind,
	ev_kind:        Event_Kind,
	tag:            Tag_Kind,
	text:           string,
	url:            string,
	title:          string,
	consumed_left:  int,
	consumed_right: int,
	open_first:     int,
	close_first:    int,
	close_last:     int,
}

Inline_Match :: struct {
	tag:        Tag_Kind,
	open_next:  int,
	close_next: int,
}

Inline_Delim :: struct {
	tok:      int,
	ch:       u8,
	len:      int,
	can_open: bool,
	can_close: bool,
	active:   bool,
}

Inline_Bracket :: struct {
	tok:            int,
	pos_after_open: int,
	delim_base:     int,
	image:          bool,
	active:         bool,
}

Inline_State :: struct {
	ctx:      ^Parse_Ctx,
	s:        string,
	bytes:    []u8,
	pos:      int,
	html_dst: ^[dynamic]u8,
	html_st:  ^Html_Render_State,
	toks:     [dynamic]Inline_Tok,
	delims:   [dynamic]Inline_Delim,
	brackets: [dynamic]Inline_Bracket,
	matches:  [dynamic]Inline_Match,
}

// parse_inline parses one inline block and appends resolved events.
@(private, require_results)
parse_inline :: proc(ctx: ^Parse_Ctx, s: string) -> bool {
	return parse_inline_common(ctx, s, nil, nil)
}

// parse_inline_html parses one inline block and streams events to HTML.
@(private, require_results)
parse_inline_html :: proc(
	ctx: ^Parse_Ctx,
	s: string,
	dst: ^[dynamic]u8,
	hst: ^Html_Render_State,
) -> bool {
	return parse_inline_common(ctx, s, dst, hst)
}

// inline_emit_plain emits a block with no inline triggers as one Text event.
@(private, require_results)
inline_emit_plain :: #force_inline proc(
	ctx: ^Parse_Ctx,
	s: string,
	html_dst: ^[dynamic]u8,
	html_st: ^Html_Render_State,
) -> bool {
	ev := Event{kind = .Text, tag = .Document, text = s}
	if html_dst != nil {
		return html_emit_event(html_dst, html_st, ev, ctx.opts)
	}
	if _, err := non_zero_append(&ctx.events, ev); err != nil {
		return ctx_fail(ctx, .Out_Of_Memory)
	}
	return true
}

// parse_inline_common parses one inline block into events or HTML output.
@(private, require_results)
parse_inline_common :: proc(
	ctx: ^Parse_Ctx,
	s: string,
	html_dst: ^[dynamic]u8,
	html_st: ^Html_Render_State,
) -> bool {
	if len(s) == 0 {
		return true
	}
	if find_inline_special(transmute([]u8)s, 0) >= len(s) {
		plain := true
		if ctx.opts.gfm_autolinks {
			b := transmute([]u8)s
			plain = find_autolink_anchor(b, 0, len(b)) >= len(b)
		}
		if plain {
			return inline_emit_plain(ctx, s, html_dst, html_st)
		}
	}
	st: Inline_State
	st.ctx = ctx
	st.s = s
	st.bytes = transmute([]u8)s
	st.html_dst = html_dst
	st.html_st = html_st
	clear(&ctx.ws_toks)
	clear(&ctx.ws_delims)
	clear(&ctx.ws_brackets)
	clear(&ctx.ws_matches)
	st.toks = ctx.ws_toks
	st.delims = ctx.ws_delims
	st.brackets = ctx.ws_brackets
	st.matches = ctx.ws_matches
	defer {
		ctx.ws_toks = st.toks
		ctx.ws_delims = st.delims
		ctx.ws_brackets = st.brackets
		ctx.ws_matches = st.matches
	}
	for st.pos < len(s) {
		c := s[st.pos]
		ok: bool
		switch c {
		case '\\':
			ok = parse_backslash(&st)
		case '`':
			ok = parse_code_span(&st)
		case '*', '_':
			ok = parse_delim_run(&st, c)
		case '~':
			if ctx.opts.gfm_strikethrough {
				ok = parse_delim_run(&st, c)
			} else {
				ok = parse_tilde_literal(&st)
			}
		case '[':
			ok = open_bracket(&st, false)
		case '!':
			if st.pos + 1 < len(s) && s[st.pos + 1] == '[' {
				ok = open_bracket(&st, true)
			} else {
				ok = add_text_event(&st, s[st.pos:st.pos + 1])
				st.pos += 1
			}
		case ']':
			ok = close_bracket(&st)
		case '<':
			ok = parse_angle(&st)
		case '&':
			ok = parse_entity_token(&st)
		case '\n', '\r':
			ok = parse_line_break(&st, 0)
		case:
			ok = parse_plain_run(&st)
		}
		if !ok {
			return false
		}
	}
	return finish_inline(&st)
}

// add_tok appends one token and returns its index.
@(private, require_results)
add_tok :: proc(st: ^Inline_State, tok: Inline_Tok) -> (int, bool) {
	idx := len(st.toks)
	if _, err := non_zero_append(&st.toks, tok); err != nil {
		return 0, ctx_fail(st.ctx, .Out_Of_Memory)
	}
	return idx, true
}

// add_event_tok appends a plain event token.
@(private, require_results)
add_event_tok :: proc(st: ^Inline_State, ev: Event) -> bool {
	_, ok := add_tok(st, Inline_Tok{
		kind = .Event,
		ev_kind = ev.kind,
		tag = ev.tag,
		text = ev.text,
		url = ev.url,
		title = ev.title,
		open_first = -1,
		close_first = -1,
		close_last = -1,
	})
	return ok
}

// add_text_event appends a Text event token borrowing s.
@(private, require_results)
add_text_event :: proc(st: ^Inline_State, s: string) -> bool {
	if len(s) == 0 {
		return true
	}
	return add_event_tok(st, Event{kind = .Text, tag = .Document, text = s})
}

// parse_backslash handles backslash escapes and escaped line breaks.
@(private, require_results)
parse_backslash :: proc(st: ^Inline_State) -> bool {
	s := st.s
	p := st.pos
	if p + 1 >= len(s) {
		if !add_text_event(st, s[p:p + 1]) {
			return false
		}
		st.pos = p + 1
		return true
	}
	next := s[p + 1]
	if next == '\n' || next == '\r' {
		if !add_event_tok(st, Event{kind = .Hard_Break, tag = .Document}) {
			return false
		}
		st.pos = skip_line_ending(s, p + 1)
		st.pos = skip_leading_inline_space(s, st.pos)
		return true
	}
	if is_ascii_punct(next) {
		if !add_text_event(st, s[p + 1:p + 2]) {
			return false
		}
		st.pos = p + 2
		return true
	}
	if !add_text_event(st, s[p:p + 1]) {
		return false
	}
	st.pos = p + 1
	return true
}

// is_ascii_punct reports CommonMark ASCII punctuation.
@(private, require_results)
is_ascii_punct :: #force_inline proc "contextless" (c: u8) -> bool {
	if c >= '!' && c <= '/' {
		return true
	}
	if c >= ':' && c <= '@' {
		return true
	}
	if c >= '[' && c <= '`' {
		return true
	}
	return c >= '{' && c <= '~'
}

// is_ws_byte reports ASCII whitespace used for flanking rules.
@(private, require_results)
is_ws_byte :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

// skip_line_ending advances past CR, LF or CRLF.
@(private, require_results)
skip_line_ending :: proc(s: string, pos: int) -> int {
	p := pos
	if p < len(s) && s[p] == '\r' {
		p += 1
		if p < len(s) && s[p] == '\n' {
			p += 1
		}
		return p
	}
	if p < len(s) && s[p] == '\n' {
		return p + 1
	}
	return p
}

// skip_leading_inline_space trims spaces and tabs after a line break.
@(private, require_results)
skip_leading_inline_space :: proc(s: string, pos: int) -> int {
	p := pos
	for p < len(s) && (s[p] == ' ' || s[p] == '\t') {
		p += 1
	}
	return p
}

// parse_line_break emits soft/hard breaks based on trailing spaces.
@(private, require_results)
parse_line_break :: proc(st: ^Inline_State, trailing_spaces: int) -> bool {
	if !add_event_tok(st, Event{
		kind = .Hard_Break if trailing_spaces >= 2 else .Soft_Break,
		tag = .Document,
	}) {
		return false
	}
	st.pos = skip_line_ending(st.s, st.pos)
	st.pos = skip_leading_inline_space(st.s, st.pos)
	return true
}

// parse_tilde_literal emits a run of tildes as text.
@(private, require_results)
parse_tilde_literal :: proc(st: ^Inline_State) -> bool {
	start := st.pos
	p := start
	for p < len(st.s) && st.s[p] == '~' {
		p += 1
	}
	if !add_text_event(st, st.s[start:p]) {
		return false
	}
	st.pos = p
	return true
}

// parse_plain_run scans ordinary prose with SIMD up to the next trigger.
@(private, require_results)
parse_plain_run :: proc(st: ^Inline_State) -> bool {
	start := st.pos
	q := find_inline_special(st.bytes, start)
	if q <= start {
		q = start + 1
	}
	if q < len(st.s) && (st.s[q] == '\n' || st.s[q] == '\r') {
		spaces := 0
		k := q
		for k > start && st.s[k - 1] == ' ' {
			spaces += 1
			k -= 1
		}
		if !emit_plain_run(st, start, k) {
			return false
		}
		st.pos = q
		return parse_line_break(st, spaces)
	}
	if !emit_plain_run(st, start, q) {
		return false
	}
	st.pos = q
	return true
}

// parse_code_span matches backtick runs and normalizes code content.
@(private, require_results)
parse_code_span :: proc(st: ^Inline_State) -> bool {
	s := st.s
	start := st.pos
	run_end := start
	for run_end < len(s) && s[run_end] == '`' {
		run_end += 1
	}
	n := run_end - start
	scan := run_end
	for scan < len(s) {
		idx := find_byte_simd(st.bytes, scan, '`')
		if idx >= len(s) {
			break
		}
		k := idx
		for k < len(s) && s[k] == '`' {
			k += 1
		}
		if k - idx == n {
			text, ok := normalize_code_span(st.ctx, s, run_end, idx)
			if !ok {
				return false
			}
			if !add_event_tok(st, Event{kind = .Code, tag = .Document, text = text}) {
				return false
			}
			st.pos = k
			return true
		}
		scan = k
	}
	if !add_text_event(st, s[start:run_end]) {
		return false
	}
	st.pos = run_end
	return true
}

// normalize_code_span trims one symmetric space and folds newlines to spaces.
@(private, require_results)
normalize_code_span :: proc(ctx: ^Parse_Ctx, s: string, start, end: int) -> (string, bool) {
	raw := s[start:end]
	has_nl := find_newline(transmute([]u8)raw, 0) < len(raw)
	trim := len(raw) >= 2 && raw[0] == ' ' && raw[len(raw) - 1] == ' '
	if trim {
		all_space := true
		for i in 0 ..< len(raw) {
			if raw[i] != ' ' && raw[i] != '\n' && raw[i] != '\r' {
				all_space = false
				break
			}
		}
		if all_space {
			trim = false
		}
	}
	a := start + 1 if trim else start
	b := end - 1 if trim else end
	if !has_nl {
		return s[a:b], true
	}
	buf: [dynamic]u8
	buf.allocator = ctx.allocator
	i := a
	for i < b {
		c := s[i]
		if c == '\r' {
			if i + 1 < b && s[i + 1] == '\n' {
				i += 1
			}
			if _, err := append(&buf, ' '); err != nil {
				delete(buf)
				ctx_fail(ctx, .Out_Of_Memory)
		return "", false
			}
			i += 1
			continue
		}
		if c == '\n' {
			c = ' '
		}
		if _, err := append(&buf, c); err != nil {
			delete(buf)
			ctx_fail(ctx, .Out_Of_Memory)
		return "", false
		}
		i += 1
	}
	return own_buffer(ctx, &buf)
}

// parse_delim_run records an emphasis or strikethrough delimiter run.
@(private, require_results)
parse_delim_run :: proc(st: ^Inline_State, ch: u8) -> bool {
	s := st.s
	start := st.pos
	end := start
	for end < len(s) && s[end] == ch {
		end += 1
	}
	run := end - start
	if ch == '~' && run < 2 {
		if !add_text_event(st, s[start:end]) {
			return false
		}
		st.pos = end
		return true
	}
	prev: u8 = ' '
	if start > 0 {
		prev = s[start - 1]
	}
	next: u8 = ' '
	if end < len(s) {
		next = s[end]
	}
	prev_ws := is_ws_byte(prev)
	next_ws := is_ws_byte(next)
	prev_punct := !prev_ws && is_ascii_punct(prev)
	next_punct := !next_ws && is_ascii_punct(next)
	left := !next_ws && (!next_punct || prev_ws || prev_punct)
	right := !prev_ws && (!prev_punct || next_ws || next_punct)
	can_open: bool
	can_close: bool
	if ch == '_' {
		can_open = left && (!right || prev_punct)
		can_close = right && (!left || next_punct)
	} else {
		can_open = left
		can_close = right
	}
	if !can_open && !can_close {
		if !add_text_event(st, s[start:end]) {
			return false
		}
		st.pos = end
		return true
	}
	tok_idx, ok := add_tok(st, Inline_Tok{
		kind = .Delim,
		text = s[start:end],
		open_first = -1,
		close_first = -1,
		close_last = -1,
	})
	if !ok {
		return false
	}
	if _, err := non_zero_append(&st.delims, Inline_Delim{
		tok = tok_idx,
		ch = ch,
		len = run,
		can_open = can_open,
		can_close = can_close,
		active = true,
	}); err != nil {
		return ctx_fail(st.ctx, .Out_Of_Memory)
	}
	st.pos = end
	return true
}

// process_emphasis resolves emphasis/strikethrough for delims index >= bottom.
@(private, require_results)
process_emphasis :: proc(st: ^Inline_State, bottom: int) -> bool {
	ci := bottom
	for ci < len(st.delims) {
		if !st.delims[ci].active || !st.delims[ci].can_close {
			ci += 1
			continue
		}
		cl := &st.delims[ci]
		oi := ci - 1
		found := -1
		for oi >= bottom {
			op := &st.delims[oi]
			if op.active && op.can_open && op.ch == cl.ch && op.len > 0 {
				if cl.ch == '~' {
					if op.len >= 2 && cl.len >= 2 {
						found = oi
						break
					}
				} else if rule_of_three_ok(op, cl) {
					found = oi
					break
				}
			}
			oi -= 1
		}
		if found < 0 {
			ci += 1
			continue
		}
		op := &st.delims[found]
		use := 2 if op.len >= 2 && cl.len >= 2 else 1
		tag: Tag_Kind
		if cl.ch == '~' {
			tag = .Strikethrough
		} else if use == 2 {
			tag = .Strong
		} else {
			tag = .Emphasis
		}
		if !record_match(st, op.tok, cl.tok, tag, use) {
			return false
		}
		op.len -= use
		cl.len -= use
		if op.len == 0 {
			op.active = false
		}
		if cl.len == 0 {
			cl.active = false
		}
		for k in found + 1 ..< ci {
			st.delims[k].active = false
		}
		if !cl.active {
			ci += 1
		}
	}
	return true
}

// rule_of_three_ok implements CommonMark's multiple-of-three rule.
@(private, require_results)
rule_of_three_ok :: proc(op, cl: ^Inline_Delim) -> bool {
	if !(op.can_close || cl.can_open) {
		return true
	}
	sum := op.len + cl.len
	if sum % 3 != 0 {
		return true
	}
	return op.len % 3 == 0 && cl.len % 3 == 0
}

// record_match attaches one opener/closer match to both delimiter tokens.
@(private, require_results)
record_match :: proc(st: ^Inline_State, open_tok, close_tok: int, tag: Tag_Kind, use: int) -> bool {
	mi := len(st.matches)
	if _, err := non_zero_append(&st.matches, Inline_Match{tag = tag, open_next = -1, close_next = -1}); err != nil {
		return ctx_fail(st.ctx, .Out_Of_Memory)
	}
	ot := &st.toks[open_tok]
	st.matches[mi].open_next = ot.open_first
	ot.open_first = mi
	ot.consumed_right += use
	ct := &st.toks[close_tok]
	if ct.close_first < 0 {
		ct.close_first = mi
		ct.close_last = mi
	} else {
		st.matches[ct.close_last].close_next = mi
		ct.close_last = mi
	}
	ct.consumed_left += use
	return true
}

// open_bracket pushes a bracket placeholder token and stack entry.
@(private, require_results)
open_bracket :: proc(st: ^Inline_State, image: bool) -> bool {
	text := "![" if image else "["
	tok_idx, ok := add_tok(st, Inline_Tok{
		kind = .Event,
		ev_kind = .Text,
		tag = .Document,
		text = text,
		open_first = -1,
		close_first = -1,
		close_last = -1,
	})
	if !ok {
		return false
	}
	if _, err := append(&st.brackets, Inline_Bracket{
		tok = tok_idx,
		pos_after_open = st.pos + (2 if image else 1),
		delim_base = len(st.delims),
		image = image,
		active = true,
	}); err != nil {
		return ctx_fail(st.ctx, .Out_Of_Memory)
	}
	st.pos += 2 if image else 1
	return true
}

// inline_emit appends one resolved event to the event stream or HTML output.
@(private, require_results)
inline_emit :: #force_inline proc(st: ^Inline_State, ev: Event) -> bool {
	if st.html_dst != nil {
		return html_emit_event(st.html_dst, st.html_st, ev, st.ctx.opts)
	}
	if _, err := non_zero_append(&st.ctx.events, ev); err != nil {
		return ctx_fail(st.ctx, .Out_Of_Memory)
	}
	return true
}

// finish_inline resolves remaining emphasis and emits final tokens.
@(private, require_results)
finish_inline :: proc(st: ^Inline_State) -> bool {
	if !process_emphasis(st, 0) {
		return false
	}
	for tok in st.toks {
		if tok.kind == .Event {
			if !inline_emit(st, Event{
				kind = tok.ev_kind,
				tag = tok.tag,
				text = tok.text,
				url = tok.url,
				title = tok.title,
			}) {
				return false
			}
			continue
		}
		mi := tok.close_first
		for mi >= 0 {
			if !inline_emit(st, Event{kind = .End, tag = st.matches[mi].tag}) {
				return false
			}
			mi = st.matches[mi].close_next
		}
		left := tok.consumed_left
		right := len(tok.text) - tok.consumed_right
		if left < right {
			if !inline_emit(st, Event{
				kind = .Text,
				tag = .Document,
				text = tok.text[left:right],
			}) {
				return false
			}
		}
		mi = tok.open_first
		for mi >= 0 {
			if !inline_emit(st, Event{kind = .Start, tag = st.matches[mi].tag}) {
				return false
			}
			mi = st.matches[mi].open_next
		}
	}
	return true
}
