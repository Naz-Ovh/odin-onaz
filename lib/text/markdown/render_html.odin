// Fast HTML renderer with SIMD-assisted escaping and safe URL filtering.
package markdown

// to_html renders Markdown to a newly allocated HTML string.
@(require_results)
to_html :: proc(
	src: string,
	opts := DEFAULT_OPTIONS,
	allocator := context.allocator,
) -> (string, Error) {
	buf: [dynamic]u8
	buf.allocator = allocator
	if len(src) > 0 {
		if rerr := non_zero_reserve(&buf, len(src) + len(src) / 2 + 64); rerr != nil {
			return "", .Out_Of_Memory
		}
	}
	err := to_html_into(&buf, src, opts, allocator)
	if err != .None {
		delete(buf)
		return "", err
	}
	if len(buf) == 0 {
		delete(buf)
		return "", .None
	}
	return string(buf[:]), .None
}

// to_html_into appends rendered HTML to dst.
to_html_into :: proc(
	dst: ^[dynamic]u8,
	src: string,
	opts := DEFAULT_OPTIONS,
	allocator := context.allocator,
) -> Error {
	if dst.allocator.procedure == nil {
		dst.allocator = allocator
	}
	return render_html_document(dst, src, opts, allocator)
}

// render_html_document parses blocks and streams inline output straight to HTML.
@(private, require_results)
render_html_document :: proc(
	dst: ^[dynamic]u8,
	src: string,
	opts: Options,
	allocator := context.allocator,
) -> Error {
	ctx := new(Parse_Ctx, allocator)
	if ctx == nil {
		return .Out_Of_Memory
	}
	defer free(ctx, allocator)
	init_ctx(ctx, src, opts, allocator)
	defer cleanup_ctx(ctx)
	lines := split_lines(ctx, src)
	if ctx.err != .None {
		delete(lines)
		return ctx.err
	}
	if rerr := non_zero_reserve(&ctx.draft, len(lines) * 3 + 16); rerr != nil {
		delete(lines)
		return .Out_Of_Memory
	}
	ok := parse_blocks(ctx, lines[:], 0, false, -1)
	delete(lines)
	if !ok || ctx.err != .None {
		return ctx.err if ctx.err != .None else .Out_Of_Memory
	}
	st: Html_Render_State
	pi := 0
	for idx in 0 ..< len(ctx.draft) {
		if pi < len(ctx.pending) && ctx.pending[pi].event_index == idx {
			pend := ctx.pending[pi]
			pi += 1
			s, sok := build_inline_source(ctx, pend)
			if !sok {
				return .Out_Of_Memory
			}
			if !parse_inline_html(ctx, s, dst, &st) {
				return .Out_Of_Memory
			}
		} else if !html_emit_event(dst, &st, ctx.draft[idx], opts) {
			return .Out_Of_Memory
		}
	}
	return .None
}

// html_out appends raw bytes to dst.
@(private, require_results)
html_out :: #force_inline proc(dst: ^[dynamic]u8, s: string) -> bool {
	if len(s) == 0 {
		return true
	}
	_, err := non_zero_append(dst, ..transmute([]u8)s)
	return err == nil
}

// html_out_byte appends one byte.
@(private, require_results)
html_out_byte :: #force_inline proc(dst: ^[dynamic]u8, b: u8) -> bool {
	_, err := non_zero_append(dst, b)
	return err == nil
}

// html_uint appends an unsigned decimal integer without formatting overhead.
@(private, require_results)
html_uint :: proc(dst: ^[dynamic]u8, v: u32) -> bool {
	if v == 0 {
		return html_out_byte(dst, '0')
	}
	tmp: [12]u8
	n := 0
	x := v
	for x > 0 {
		tmp[n] = u8('0' + x % 10)
		x /= 10
		n += 1
	}
	for n > 0 {
		n -= 1
		if !html_out_byte(dst, tmp[n]) {
			return false
		}
	}
	return true
}

// html_escaped appends text with &, <, > and " escaped using SIMD scans.
@(private, require_results)
html_escaped :: #force_inline proc(dst: ^[dynamic]u8, s: string) -> bool {
	b := transmute([]u8)s
	p := 0
	for p < len(b) {
		idx := find_html_escape(b, p)
		if idx > p {
			if _, err := non_zero_append(dst, ..b[p:idx]); err != nil {
				return false
			}
		}
		if idx >= len(b) {
			break
		}
		switch b[idx] {
		case '&':
			if !html_out(dst, "&amp;") {
				return false
			}
		case '<':
			if !html_out(dst, "&lt;") {
				return false
			}
		case '>':
			if !html_out(dst, "&gt;") {
				return false
			}
		case '"':
			if !html_out(dst, "&quot;") {
				return false
			}
		}
		p = idx + 1
	}
	return true
}

// html_safe_url returns an empty string for blocked schemes in safe mode.
@(private, require_results)
html_safe_url :: proc(url: string, allow_raw_html: bool) -> string {
	if allow_raw_html {
		return url
	}
	if url_scheme_blocked(url) {
		return ""
	}
	return url
}

// url_scheme_blocked checks for javascript/vbscript/data/file schemes.
@(private, require_results)
url_scheme_blocked :: proc(url: string) -> bool {
	i := 0
	for i < len(url) && (url[i] <= ' ' || url[i] == 0x7f) {
		i += 1
	}
	buf: [16]u8
	n := 0
	for i < len(url) {
		c := url[i]
		if c == ':' {
			if n == 10 && string(buf[:n]) == "javascript" {
				return true
			}
			if n == 8 && string(buf[:n]) == "vbscript" {
				return true
			}
			if n == 4 && string(buf[:n]) == "data" {
				return true
			}
			if n == 4 && string(buf[:n]) == "file" {
				return true
			}
			return false
		}
		if c <= ' ' || c == 0x7f {
			i += 1
			continue
		}
		if c >= 'A' && c <= 'Z' {
			c += 32
		}
		if n >= len(buf) {
			return false
		}
		buf[n] = c
		n += 1
		i += 1
	}
	return false
}

// html_attr writes an escaped attribute value.
@(private, require_results)
html_attr :: proc(dst: ^[dynamic]u8, s: string) -> bool {
	return html_escaped(dst, s)
}

Html_Render_State :: struct {
	in_code:       bool,
	in_image:      int,
	in_thead:      bool,
	cell_is_th:    bool,
	in_list_item:  int,
	item_inline:   bool,
	tbody_open:    bool,
}

// html_emit_event writes one event to dst using the renderer state.
@(private, require_results)
html_emit_event :: proc(
	dst: ^[dynamic]u8,
	st: ^Html_Render_State,
	ev: Event,
	opts: Options,
) -> bool {
	switch ev.kind {
	case .Start:
		return html_start_tag(dst, st, ev, opts)
	case .End:
		return html_end_tag(dst, st, ev)
	case .Text:
		if st.in_list_item > 0 {
			st.item_inline = true
		}
		if st.in_image > 0 {
			return html_attr(dst, ev.text)
		}
		return html_escaped(dst, ev.text)
	case .Code:
		if st.in_list_item > 0 {
			st.item_inline = true
		}
		if st.in_image > 0 {
			return html_attr(dst, ev.text)
		}
		return html_out(dst, "<code>") && html_escaped(dst, ev.text) &&
			html_out(dst, "</code>")
	case .Html:
		return !opts.allow_raw_html || html_out(dst, ev.text)
	case .Soft_Break:
		if st.in_image > 0 {
			return html_out_byte(dst, ' ')
		}
		return html_out_byte(dst, '\n')
	case .Hard_Break:
		if st.in_image > 0 {
			return html_out_byte(dst, ' ')
		}
		if st.in_code {
			return html_out_byte(dst, '\n')
		}
		return html_out(dst, "<br />\n")
	case .Rule:
		return html_out(dst, "<hr />\n")
	case .Task_Marker:
		if st.in_image > 0 {
			return true
		}
		if !html_out(dst, "<input type=\"checkbox\" disabled") {
			return false
		}
		if ev.checked && !html_out(dst, " checked") {
			return false
		}
		return html_out(dst, " /> ")
	}
	return true
}

// render_html_events walks the flat event stream and writes HTML.
@(private, require_results)
render_html_events :: proc(dst: ^[dynamic]u8, events: []Event, opts: Options) -> bool {
	st: Html_Render_State
	for ev in events {
		if !html_emit_event(dst, &st, ev, opts) {
			return false
		}
	}
	return true
}

// html_start_tag renders one Start event by tag.
@(private, require_results)
html_start_tag :: proc(
	dst: ^[dynamic]u8,
	st: ^Html_Render_State,
	ev: Event,
	opts: Options,
) -> bool {
	switch ev.tag {
	case .Document:
		return true
	case .Paragraph:
		return html_out(dst, "<p>")
	case .Heading:
		return html_out(dst, "<h") && html_uint(dst, u32(ev.level)) && html_out(dst, ">")
	case .Block_Quote:
		return html_out(dst, "<blockquote>\n")
	case .Code_Block:
		st.in_code = true
		if !html_out(dst, "<pre><code") {
			return false
		}
		if len(ev.text) > 0 {
			info := first_word(ev.text)
			if len(info) > 0 {
				if !html_out(dst, " class=\"language-") || !html_attr(dst, info) ||
					!html_out_byte(dst, '"') {
					return false
				}
			}
		}
		return html_out(dst, ">")
	case .List:
		if st.in_list_item > 0 && st.item_inline {
			if !html_out_byte(dst, '\n') {
				return false
			}
			st.item_inline = false
		}
		if ev.ordered {
			if !html_out(dst, "<ol") {
				return false
			}
			if ev.start_num != 1 {
				if !html_out(dst, " start=\"") || !html_uint(dst, ev.start_num) ||
					!html_out_byte(dst, '"') {
					return false
				}
			}
			return html_out(dst, ">\n")
		}
		return html_out(dst, "<ul>\n")
	case .List_Item:
		st.in_list_item += 1
		st.item_inline = false
		return html_out(dst, "<li>")
	case .Table:
		st.in_thead = false
		st.tbody_open = false
		return html_out(dst, "<table>\n")
	case .Table_Head:
		st.in_thead = true
		return html_out(dst, "<thead>\n")
	case .Table_Row:
		if !st.in_thead && !st.tbody_open {
			st.tbody_open = true
			if !html_out(dst, "<tbody>\n") {
				return false
			}
		}
		return html_out(dst, "<tr>\n")
	case .Table_Cell:
		st.cell_is_th = st.in_thead
		if st.in_thead {
			if !html_out(dst, "<th") {
				return false
			}
		} else {
			if !html_out(dst, "<td") {
				return false
			}
		}
		align := align_name(ev.align)
		if len(align) > 0 {
			if !html_out(dst, " align=\"") || !html_out(dst, align) ||
				!html_out_byte(dst, '"') {
				return false
			}
		}
		return html_out_byte(dst, '>')
	case .Emphasis, .Strong, .Strikethrough, .Link, .Image:
		return html_start_inline(dst, st, ev, opts)
	}
	return true
}

// html_start_inline renders emphasis, link and image Start events.
@(private, require_results)
html_start_inline :: #force_inline proc(
	dst: ^[dynamic]u8,
	st: ^Html_Render_State,
	ev: Event,
	opts: Options,
) -> bool {
	switch ev.tag {
	case .Emphasis:
		if st.in_image > 0 {
			return true
		}
		return html_out(dst, "<em>")
	case .Strong:
		if st.in_image > 0 {
			return true
		}
		return html_out(dst, "<strong>")
	case .Strikethrough:
		if st.in_image > 0 {
			return true
		}
		return html_out(dst, "<del>")
	case .Link:
		if st.in_image > 0 {
			return true
		}
		url := html_safe_url(ev.url, opts.allow_raw_html)
		if !html_out(dst, "<a href=\"") || !html_attr(dst, url) || !html_out_byte(dst, '"') {
			return false
		}
		if len(ev.title) > 0 {
			if !html_out(dst, " title=\"") || !html_attr(dst, ev.title) ||
				!html_out_byte(dst, '"') {
				return false
			}
		}
		return html_out_byte(dst, '>')
	case .Image:
		url := html_safe_url(ev.url, opts.allow_raw_html)
		if !html_out(dst, "<img src=\"") || !html_attr(dst, url) || !html_out_byte(dst, '"') {
			return false
		}
		if len(ev.title) > 0 {
			if !html_out(dst, " title=\"") || !html_attr(dst, ev.title) ||
				!html_out_byte(dst, '"') {
				return false
			}
		}
		if !html_out(dst, " alt=\"") {
			return false
		}
		st.in_image += 1
		return true
	case .Document, .Paragraph, .Heading, .Block_Quote, .Code_Block, .List,
		.List_Item, .Table, .Table_Head, .Table_Row, .Table_Cell:
		return true
	}
	return true
}

// html_end_tag renders one End event by tag.
@(private, require_results)
html_end_tag :: proc(dst: ^[dynamic]u8, st: ^Html_Render_State, ev: Event) -> bool {
	switch ev.tag {
	case .Document:
		return true
	case .Paragraph:
		return html_out(dst, "</p>\n")
	case .Heading:
		return html_out(dst, "</h") && html_uint(dst, u32(ev.level)) && html_out(dst, ">\n")
	case .Block_Quote:
		return html_out(dst, "</blockquote>\n")
	case .Code_Block:
		st.in_code = false
		return html_out(dst, "</code></pre>\n")
	case .List:
		if ev.ordered {
			return html_out(dst, "</ol>\n")
		}
		return html_out(dst, "</ul>\n")
	case .List_Item:
		if st.in_list_item > 0 {
			st.in_list_item -= 1
		}
		st.item_inline = false
		return html_out(dst, "</li>\n")
	case .Table:
		if st.tbody_open {
			st.tbody_open = false
			if !html_out(dst, "</tbody>\n") {
				return false
			}
		}
		return html_out(dst, "</table>\n")
	case .Table_Head:
		st.in_thead = false
		return html_out(dst, "</thead>\n")
	case .Table_Row:
		return html_out(dst, "</tr>\n")
	case .Table_Cell:
		if st.cell_is_th {
			return html_out(dst, "</th>\n")
		}
		return html_out(dst, "</td>\n")
	case .Emphasis:
		if st.in_image > 0 {
			return true
		}
		return html_out(dst, "</em>")
	case .Strong:
		if st.in_image > 0 {
			return true
		}
		return html_out(dst, "</strong>")
	case .Strikethrough:
		if st.in_image > 0 {
			return true
		}
		return html_out(dst, "</del>")
	case .Link:
		if st.in_image > 0 {
			return true
		}
		return html_out(dst, "</a>")
	case .Image:
		if st.in_image > 0 {
			st.in_image -= 1
		}
		return html_out(dst, "\" />")
	}
	return true
}

// align_name returns the HTML alignment attribute value.
@(private, require_results)
align_name :: proc(a: Align) -> string {
	switch a {
	case .None: return ""
	case .Left: return "left"
	case .Center: return "center"
	case .Right: return "right"
	}
	return ""
}

// first_word returns the first whitespace-delimited token of s.
@(private, require_results)
first_word :: proc(s: string) -> string {
	i := 0
	for i < len(s) && s[i] != ' ' && s[i] != '\t' && s[i] != '\n' {
		i += 1
	}
	return s[:i]
}
