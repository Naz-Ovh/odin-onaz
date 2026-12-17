// Link reference definitions, titles and label normalization.
package markdown

import "core:mem"

// parse_ref_label scans a bracketed reference label; returns inner bounds.
@(private, require_results)
parse_ref_label :: proc(line: string, pos: int) -> (start, end: int, ok: bool) {
	if pos >= len(line) || line[pos] != '[' {
		return 0, 0, false
	}
	k := pos + 1
	start = k
	for k < len(line) {
		if line[k] == '\\' && k + 1 < len(line) {
			k += 2
			continue
		}
		if line[k] == '[' {
			return 0, 0, false
		}
		if line[k] == ']' {
			if k <= start || k - start > 999 {
				return 0, 0, false
			}
			return start, k, true
		}
		k += 1
	}
	return 0, 0, false
}

// parse_ref_destination parses a link destination after whitespace.
@(private, require_results)
parse_ref_destination :: proc(line: string, pos: int) -> (url: string, end: int, ok: bool) {
	if pos >= len(line) {
		return "", pos, false
	}
	p := pos
	if line[p] == '<' {
		q := p + 1
		for q < len(line) && line[q] != '>' {
			if line[q] == '<' || line[q] == '\n' || line[q] == '\r' {
				return "", pos, false
			}
			if line[q] == '\\' && q + 1 < len(line) {
				q += 2
				continue
			}
			q += 1
		}
		if q >= len(line) {
			return "", pos, false
		}
		return line[p + 1:q], q + 1, true
	}
	q := p
	depth := 0
	for q < len(line) {
		ch := line[q]
		if ch == ' ' || ch == '\t' {
			break
		}
		if ch == '\\' && q + 1 < len(line) {
			q += 2
			continue
		}
		if ch == '(' {
			depth += 1
		} else if ch == ')' {
			if depth == 0 {
				break
			}
			depth -= 1
		}
		q += 1
	}
	if q == p || depth != 0 {
		return "", pos, false
	}
	return line[p:q], q, true
}

// parse_ref_optional_title parses an inline or next-line reference title.
@(private, require_results)
parse_ref_optional_title :: proc(
	lines: []string,
	index: int,
	p: int,
) -> (title: string, consume_extra: int, ok: bool) {
	line := lines[index]
	q := p
	for q < len(line) && (line[q] == ' ' || line[q] == '\t') {
		q += 1
	}
	if q < len(line) {
		t, end, tok := parse_title_span(line, q)
		if !tok {
			return "", 0, false
		}
		for end < len(line) && (line[end] == ' ' || line[end] == '\t') {
			end += 1
		}
		if end != len(line) {
			return "", 0, false
		}
		return t, 0, true
	}
	if index + 1 >= len(lines) {
		return "", 0, true
	}
	next := lines[index + 1]
	nc, np := indent_info(next)
	if nc > 3 || np >= len(next) {
		return "", 0, true
	}
	t, end, tok := parse_title_span(next, np)
	if !tok {
		return "", 0, true
	}
	for end < len(next) && (next[end] == ' ' || next[end] == '\t') {
		end += 1
	}
	if end != len(next) {
		return "", 0, true
	}
	return t, 1, true
}

// parse_ref_definition parses a link reference definition at block start.
@(private, require_results)
parse_ref_definition :: proc(ctx: ^Parse_Ctx, lines: []string, index: int) -> (int, bool) {
	line := lines[index]
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) || line[pos] != '[' {
		return 0, false
	}
	label_start, label_end, lok := parse_ref_label(line, pos)
	if !lok {
		return 0, false
	}
	if label_end + 1 >= len(line) || line[label_end + 1] != ':' {
		return 0, false
	}
	p := label_end + 2
	for p < len(line) && (line[p] == ' ' || line[p] == '\t') {
		p += 1
	}
	url, after_url, dok := parse_ref_destination(line, p)
	if !dok {
		return 0, false
	}
	title, extra, tok := parse_ref_optional_title(lines, index, after_url)
	if !tok {
		return 0, false
	}
	raw_label := line[label_start:label_end]
	label, nerr := normalize_label_alloc(raw_label, ctx.allocator)
	if !nerr {
		ctx_fail(ctx, .Out_Of_Memory)
		return 0, false
	}
	for ref in ctx.refs {
		if ref.label == label {
			delete(label, ctx.allocator)
			return 1 + extra, true
		}
	}
	if _, err := append(&ctx.refs, Reference{label = label, url = url, title = title}); err != nil {
		delete(label, ctx.allocator)
		ctx_fail(ctx, .Out_Of_Memory)
		return 0, false
	}
	return 1 + extra, true
}

// parse_title_span parses a quoted or parenthesized title starting at pos.
@(private, require_results)
parse_title_span :: proc(line: string, pos: int) -> (string, int, bool) {
	if pos >= len(line) {
		return "", pos, false
	}
	open := line[pos]
	close: u8
	if open == '"' || open == '\'' {
		close = open
	} else if open == '(' {
		close = ')'
	} else {
		return "", pos, false
	}
	q := pos + 1
	start := q
	for q < len(line) {
		if line[q] == '\\' && q + 1 < len(line) {
			q += 2
			continue
		}
		if line[q] == close {
			return line[start:q], q + 1, true
		}
		q += 1
	}
	return "", pos, false
}

// normalize_label_alloc lowercases and collapses whitespace in a ref label.
@(private, require_results)
normalize_label_alloc :: proc(raw: string, allocator: mem.Allocator) -> (string, bool) {
	buf: [dynamic]u8
	buf.allocator = allocator
	pending_space := false
	has_any := false
	for i in 0 ..< len(raw) {
		c := raw[i]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
			if has_any {
				pending_space = true
			}
			continue
		}
		if pending_space {
			if _, err := append(&buf, ' '); err != nil {
				delete(buf)
				return "", false
			}
			pending_space = false
		}
		has_any = true
		if c >= 'A' && c <= 'Z' {
			c += 32
		}
		if _, err := append(&buf, c); err != nil {
			delete(buf)
			return "", false
		}
	}
	if len(buf) == 0 {
		delete(buf)
		return "", false
	}
	s := string(buf[:])
	return s, true
}

