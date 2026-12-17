// Cursor helpers: line content scanning, trailing-tail checks, and next-content lookups.
package yaml

@(private, require_results)
find_content_line :: proc(p: ^Parser, base_indent := -1) -> (indent: int, has_content: bool, ok: bool) {
	for {
		if p.off >= len(p.src) {
			return 0, false, true
		}
		if p.off == p.line_start {
			if maybe_skip_bom_at_line_start(p) {
				if p.off >= len(p.src) {
					return 0, false, true
				}
			}
			start := p.off
			if base_indent >= 0 && p.src[p.off] == '	' {
				j := p.off
				for j < len(p.src) && (p.src[j] == '	' || p.src[j] == ' ') {
					j += 1
				}
				if j < len(p.src) && !is_break(p.src[j]) {
					p_fail_at(p, .Indent, p.off, "Tab used as indentation")
					return 0, false, false
				}
			}
			saw_tab := false
			tab_off := p.off
			for p.off < len(p.src) {
				c := p.src[p.off]
				if c == ' ' {
					p.off += 1
				} else if c == '\t' {
					if !saw_tab {
						tab_off = p.off
					}
					saw_tab = true
					p.off += 1
				} else {
					break
				}
			}
			if p.off >= len(p.src) || is_break(p.src[p.off]) {
				if p.off < len(p.src) {
					p_consume_break(p)
				}
				continue
			}
			if p.src[p.off] == '#' {
				if !scan_comment(p) {
					return 0, false, false
				}
				if p.off < len(p.src) {
					p_consume_break(p)
				}
				continue
			}
			_ = saw_tab
			_ = tab_off
			ind := p.off - start
			return ind, true, true
		}
		p_skip_inline_ws(p)
		if p.off >= len(p.src) {
			return 0, false, true
		}
		c := p.src[p.off]
		if c == '#' {
			if !scan_comment(p) {
				return 0, false, false
			}
			if p.off < len(p.src) {
				p_consume_break(p)
			}
			continue
		}
		if is_break(c) {
			p_consume_break(p)
			continue
		}
		return p.off - p.line_start, true, true
	}
}

@(private, require_results)
check_line_tail :: proc(p: ^Parser) -> bool {
	p_skip_inline_ws(p)
	if p_eof(p) {
		return true
	}
	if p.src[p.off] == '#' {
		if !scan_comment(p) {
			return false
		}
	}
	if p_eof(p) {
		return true
	}
	if !is_break(p.src[p.off]) {
		return false
	}
	return true
}

// next_top_content positions p at the next top-level content token or EOF,
// skipping blank/comment lines. It returns the line indentation and whether
// a token was found.
@(private, require_results)
next_top_content :: proc(p: ^Parser, base_indent := -1) -> (indent: int, has: bool, ok: bool) {
	if p.off < len(p.src) && p.off != p.line_start {
		c := p.src[p.off]
		if !is_break(c) && c != '#' && !is_white(c) {
			return p.off - p.line_start, true, true
		}
	}
	ind, has_c, fok := find_content_line(p, base_indent)
	if !fok {
		return 0, false, false
	}
	return ind, has_c, true
}
