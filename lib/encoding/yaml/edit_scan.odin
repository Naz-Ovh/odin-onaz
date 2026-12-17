// Source scanning helpers for format-preserving scalar edits.
package yaml

Edit_Span :: struct {
	start:      int,
	end:        int,
	need_space: bool,
}

@(private, require_results)
edit_consume_break :: proc(src: string, p: int) -> int {
	q := p
	if q >= len(src) {
		return q
	}
	if src[q] == '\r' {
		q += 1
		if q < len(src) && src[q] == '\n' {
			q += 1
		}
		return q
	}
	if src[q] == '\n' {
		return q + 1
	}
	return q
}

@(private, require_results)
edit_is_bom_at :: proc(src: string, idx: int) -> bool {
	return idx >= 0 && idx + 2 < len(src) && src[idx] == 0xEF && src[idx + 1] == 0xBB && src[idx + 2] == 0xBF
}

@(private, require_results)
edit_line_start_offset :: proc(src: string, line: u32) -> (off: int, ok: bool) {
	if line == 0 {
		return 0, false
	}
	if line == 1 {
		return 3 if edit_is_bom_at(src, 0) else 0, true
	}
	cur: u32 = 1
	i := 0
	for i < len(src) {
		c := src[i]
		if c == '\r' || c == '\n' {
			i = edit_consume_break(src, i)
			cur += 1
			if cur == line {
				if edit_is_bom_at(src, i) {
					after := i + 3
					if after + 2 < len(src) && src[after] == '-' && src[after + 1] == '-' && src[after + 2] == '-' {
						return after, true
					}
				}
				return i, true
			}
			continue
		}
		i += 1
	}
	return 0, false
}

@(private, require_results)
edit_line_col_offset :: proc(src: string, line, col: u32) -> (off: int, ok: bool) {
	if col == 0 {
		return 0, false
	}
	ls, lok := edit_line_start_offset(src, line)
	if !lok {
		return 0, false
	}
	off = ls + int(col) - 1
	if off < 0 || off > len(src) {
		return 0, false
	}
	return off, true
}

@(private, require_results)
edit_scan_quoted_end :: proc(src: string, start: int, quote: u8) -> (end: int, ok: bool) {
	n := len(src)
	p := start + 1
	if quote == '\'' {
		for p < n {
			if src[p] == '\'' {
				if p + 1 < n && src[p + 1] == '\'' {
					p += 2
					continue
				}
				return p + 1, true
			}
			p += 1
		}
		return 0, false
	}
	for p < n {
		c := src[p]
		if c == '\\' {
			p += 1
			if p >= n {
				return 0, false
			}
			if src[p] == '\r' || src[p] == '\n' {
				p = edit_consume_break(src, p)
			} else {
				p += 1
			}
			continue
		}
		if c == '"' {
			return p + 1, true
		}
		p += 1
	}
	return 0, false
}

@(private, require_results)
edit_scan_flow_collection_end :: proc(src: string, start: int) -> (end: int, ok: bool) {
	n := len(src)
	depth := 0
	p := start
	for p < n {
		c := src[p]
		if c == '\'' || c == '"' {
			qend, qok := edit_scan_quoted_end(src, p, c)
			if !qok {
				return 0, false
			}
			p = qend
			continue
		}
		if c == '#' && p > start && (is_white(src[p - 1]) || is_break(src[p - 1])) {
			for p < n && !is_break(src[p]) {
				p += 1
			}
			continue
		}
		if c == '[' || c == '{' {
			depth += 1
			p += 1
			continue
		}
		if c == ']' || c == '}' {
			depth -= 1
			p += 1
			if depth == 0 {
				return p, true
			}
			if depth < 0 {
				return 0, false
			}
			continue
		}
		p += 1
	}
	return 0, false
}

@(private, require_results)
edit_find_plain_key_colon :: proc(src: string, start: int, flow: bool) -> (pos: int, ok: bool) {
	n := len(src)
	p := start
	for p < n {
		c := src[p]
		if is_break(c) {
			return 0, false
		}
		if c == '#' && p > start && is_white(src[p - 1]) {
			return 0, false
		}
		if c == ':' {
			nx := src[p + 1] if p + 1 < n else u8(0)
			if nx == 0 || is_blank(nx) || (flow && is_flow(nx)) {
				return p, true
			}
		}
		if flow && is_flow(c) {
			return 0, false
		}
		p += 1
	}
	return 0, false
}

@(private, require_results)
edit_find_entry_colon :: proc(tree: ^Tree, src: string, id: Node_Id, flow: bool) -> (colon: int, ok: bool) {
	line, col := node_pos(tree, id)
	ks, kok := edit_line_col_offset(src, line, col)
	if !kok || ks >= len(src) {
		return 0, false
	}
	n := len(src)
	p := ks
	if src[p] == ':' && key_text(tree, id) == "" {
		return p, true
	}
	if src[p] == '\'' || src[p] == '"' {
		qend, qok := edit_scan_quoted_end(src, p, src[p])
		if !qok {
			return 0, false
		}
		p = qend
		for p < n && is_white(src[p]) {
			p += 1
		}
		if p < n && src[p] == ':' {
			return p, true
		}
		return 0, false
	}
	if src[p] == '[' || src[p] == '{' {
		fend, fok := edit_scan_flow_collection_end(src, p)
		if !fok {
			return 0, false
		}
		p = fend
		for p < n && is_white(src[p]) {
			p += 1
		}
		if p < n && src[p] == ':' {
			return p, true
		}
		return 0, false
	}
	if src[p] == '*' {
		p += 1
		for p < n && !is_blank(src[p]) && !is_flow(src[p]) {
			p += 1
		}
		for p < n && is_white(src[p]) {
			p += 1
		}
		if p < n && src[p] == ':' {
			return p, true
		}
		return 0, false
	}
	if cpos, cok := edit_find_plain_key_colon(src, p, flow); cok {
		return cpos, true
	}
	// Explicit-key form: the ':' starts a following line.
	q := p
	for q < n {
		for q < n && !is_break(src[q]) {
			q += 1
		}
		if q >= n {
			break
		}
		q = edit_consume_break(src, q)
		r := q
		for r < n && src[r] == ' ' {
			r += 1
		}
		if r < n && src[r] == ':' && (r + 1 >= n || is_blank(src[r + 1])) {
			return r, true
		}
		if r < n && !is_break(src[r]) && src[r] != '#' {
			break
		}
	}
	return 0, false
}
