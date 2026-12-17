// HTML block classification, raw HTML block consumption and tag helpers.
package markdown

// HTML block classification and consumption.
@(private, require_results)
html_block_kind :: proc(line: string) -> Html_Block_Kind {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) || line[pos] != '<' {
		return .None
	}
	rest := line[pos:]
	if len(rest) >= 4 && rest[:4] == "<!--" {
		return .Comment
	}
	if len(rest) >= 2 && rest[:2] == "<?" {
		return .PI
	}
	if len(rest) >= 9 && rest[:9] == "<![CDATA[" {
		return .CDATA
	}
	if len(rest) >= 2 && rest[1] == '!' {
		return .Declaration
	}
	name_start := 1
	if len(rest) > 1 && rest[1] == '/' {
		name_start = 2
	}
	name_end := name_start
	for name_end < len(rest) && (rest[name_end] >= 'A' && rest[name_end] <= 'Z' ||
		rest[name_end] >= 'a' && rest[name_end] <= 'z' || rest[name_end] >= '0' && rest[name_end] <= '9' ||
		rest[name_end] == '-') {
		name_end += 1
	}
	if name_end == name_start {
		return .None
	}
	name := rest[name_start:name_end]
	boundary := name_end == len(rest) || rest[name_end] == ' ' || rest[name_end] == '\t' ||
		rest[name_end] == '>' || rest[name_end] == '/'
	if !boundary {
		return .None
	}
	if html_tag_is_verbatim(name) {
		if ascii_case_eq(name, "script") {
			return .Script
		}
		if ascii_case_eq(name, "style") {
			return .Style
		}
		if ascii_case_eq(name, "pre") {
			return .Pre
		}
		return .Textarea
	}
	if html_tag_is_block(name) {
		return .Block_Tag
	}
	if is_single_html_tag(rest) {
		return .Complete_Tag
	}
	return .None
}

// is_single_html_tag reports whether rest is exactly one tag plus whitespace.
@(private, require_results)
is_single_html_tag :: proc(rest: string) -> bool {
	p := 1
	if p < len(rest) && rest[p] == '/' {
		p += 1
	}
	for p < len(rest) && (is_alnum_byte(rest[p]) || rest[p] == '-') {
		p += 1
	}
	in_quote: u8 = 0
	for p < len(rest) {
		c := rest[p]
		if in_quote != 0 {
			if c == in_quote {
				in_quote = 0
			}
			p += 1
			continue
		}
		if c == '"' || c == '\'' {
			in_quote = c
			p += 1
			continue
		}
		if c == '>' {
			p += 1
			for p < len(rest) && (rest[p] == ' ' || rest[p] == '\t') {
				p += 1
			}
			return p == len(rest)
		}
		p += 1
	}
	return false
}

@(private, require_results)
html_tag_is_verbatim :: proc(name: string) -> bool {
	return ascii_case_eq(name, "script") || ascii_case_eq(name, "pre") ||
		ascii_case_eq(name, "style") || ascii_case_eq(name, "textarea")
}

@(private, require_results)
html_tag_is_block :: proc(name: string) -> bool {
	BLOCK_TAGS := [?]string{
		"address", "article", "aside", "base", "basefont", "blockquote", "body",
		"caption", "center", "col", "colgroup", "dd", "details", "dialog", "dir",
		"div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form",
		"frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header",
		"hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem",
		"nav", "noframes", "ol", "optgroup", "option", "p", "param", "section",
		"source", "summary", "table", "tbody", "td", "tfoot", "th", "thead",
		"title", "tr", "track", "ul",
	}
	for tag in BLOCK_TAGS {
		if ascii_case_eq(name, tag) {
			return true
		}
	}
	return false
}

@(private, require_results)
ascii_case_eq :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 32
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 32
		}
		if ca != cb {
			return false
		}
	}
	return true
}

// parse_html_block consumes one raw HTML block.
@(private, require_results)
parse_html_block :: proc(ctx: ^Parse_Ctx, lines: []string, start: int, kind: Html_Block_Kind) -> (int, bool) {
	j := start
	switch kind {
	case .None:
		return start + 1, true
	case .Comment:
		for j < len(lines) {
			j += 1
			if contains_substring(lines[j - 1], "-->") {
				break
			}
		}
	case .PI:
		for j < len(lines) {
			j += 1
			if contains_substring(lines[j - 1], "?>") {
				break
			}
		}
	case .CDATA:
		for j < len(lines) {
			j += 1
			if contains_substring(lines[j - 1], "]]>") {
				break
			}
		}
	case .Declaration:
		for j < len(lines) {
			j += 1
			if contains_substring(lines[j - 1], ">") {
				break
			}
		}
	case .Script:
		j = consume_until_close(lines, start, "</script")
	case .Style:
		j = consume_until_close(lines, start, "</style")
	case .Pre:
		j = consume_until_close(lines, start, "</pre")
	case .Textarea:
		j = consume_until_close(lines, start, "</textarea")
	case .Block_Tag, .Complete_Tag:
		for j < len(lines) && !is_blank_line(lines[j]) {
			j += 1
		}
	}
	if ctx.opts.allow_raw_html {
		text, ok := make_joined_text(ctx, lines, start, j, 0, true)
		if !ok {
			return 0, false
		}
		if !emit_event(ctx, Event{kind = .Html, tag = .Document, text = text}) {
			return 0, false
		}
	}
	return j, true
}

@(private, require_results)
consume_until_close :: proc(lines: []string, start: int, needle: string) -> int {
	j := start
	for j < len(lines) {
		if contains_ci(lines[j], needle) {
			return j + 1
		}
		j += 1
	}
	return j
}

@(private, require_results)
contains_substring :: proc(s, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(s) {
		return false
	}
	for i in 0 ..= len(s) - len(needle) {
		if s[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

@(private, require_results)
contains_ci :: proc(s, needle: string) -> bool {
	if len(needle) > len(s) {
		return false
	}
	for i in 0 ..= len(s) - len(needle) {
		if ascii_case_eq(s[i:i + len(needle)], needle) {
			return true
		}
	}
	return false
}


Html_Block_Kind :: enum u8 {
	None,
	Comment,
	PI,
	Declaration,
	CDATA,
	Script,
	Style,
	Pre,
	Textarea,
	Block_Tag,
	Complete_Tag,
}
