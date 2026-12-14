// Scalar filtering into tree-owned chunked storage (escapes, quotes, folding, block chomping).
package yaml

@(private)
skip_one_break_raw :: proc(raw: string, p: int) -> int {
	if p < len(raw) && raw[p] == '\r' {
		if p + 1 < len(raw) && raw[p + 1] == '\n' {
			return p + 2
		}
		return p + 1
	}
	if p < len(raw) && raw[p] == '\n' {
		return p + 1
	}
	return p
}

@(private)
put_bytes_raw :: proc(dst: []u8, w: ^int, raw: string, p, n: int) {
	for i in 0 ..< n {
		if w^ < len(dst) {
			dst[w^] = raw[p + i]
		}
		w^ += 1
	}
}

@(private)
put_byte_raw :: proc(dst: []u8, w: ^int, c: u8) {
	if w^ < len(dst) {
		dst[w^] = c
	}
	w^ += 1
}

@(private)
put_rune_raw :: proc(dst: []u8, w: ^int, cp: rune) {
	buf: [4]u8
	n := utf8_encode(cp, buf[:])
	for i in 0 ..< n {
		put_byte_raw(dst, w, buf[i])
	}
}

// filter_flow_scalar decodes escapes, doubled single quotes, and line folding.
@(private, require_results)
filter_flow_scalar :: proc(p: ^Parser, raw: string, style: Scalar_Style) -> (string, bool) {
	total := u64(len(raw)) + 1
	if total > u64(max(int)) {
		p_fail(p, .Limit, "Scalar filter size overflow")
		return "", false
	}
	dst, rok := filter_reserve(p, int(total))
	if !rok {
		return "", false
	}
	w := 0
	pos := 0
	for pos < len(raw) {
		c := raw[pos]
		if style == .Single && c == '\'' && pos + 1 < len(raw) && raw[pos + 1] == '\'' {
			put_byte_raw(dst, &w, '\'')
			pos += 2
			continue
		}
		if style == .Double && c == '\\' && pos + 1 < len(raw) {
			pos += 1
			ec := raw[pos]
			if ec == '\n' || ec == '\r' {
				if ec == '\r' {
					pos += 1
					if pos < len(raw) && raw[pos] == '\n' {
						pos += 1
					}
				} else {
					pos += 1
				}
				for pos < len(raw) && is_white(raw[pos]) {
					pos += 1
				}
			} else {
				cp, consumed := parse_escape(raw[pos:])
				if consumed > 0 {
					put_rune_raw(dst, &w, cp)
					pos += consumed
				} else {
					put_byte_raw(dst, &w, ec)
					pos += 1
				}
			}
			continue
		}
		if is_white(c) {
			look := pos
			for look < len(raw) && is_white(raw[look]) {
				look += 1
			}
			if look < len(raw) && is_break(raw[look]) {
				pos = look
				continue
			}
			put_byte_raw(dst, &w, c)
			pos += 1
			continue
		}
		if is_break(c) {
			if c == '\r' {
				pos += 1
			}
			if pos < len(raw) && raw[pos] == '\n' {
				pos += 1
			}
			empty_lines := 0
			for pos < len(raw) {
				for pos < len(raw) && is_white(raw[pos]) {
					pos += 1
				}
				if pos < len(raw) && is_break(raw[pos]) {
					empty_lines += 1
					if raw[pos] == '\r' {
						pos += 1
					}
					if pos < len(raw) && raw[pos] == '\n' {
						pos += 1
					}
				} else {
					break
				}
			}
			if empty_lines > 0 {
				for _ in 0 ..< empty_lines {
					put_byte_raw(dst, &w, '\n')
				}
			} else {
				put_byte_raw(dst, &w, ' ')
			}
			continue
		}
		put_byte_raw(dst, &w, c)
		pos += 1
	}
	return string(dst[:w]), true
}

// filter_block_scalar reconstructs a literal/folded block scalar value.
@(private, require_results)
filter_block_scalar :: proc(
	p: ^Parser,
	raw: string,
	folded: bool,
	chomp: Chomp,
	indent: int,
	leading_breaks: int,
	trailing_breaks: int,
) -> (string, bool) {
	total := u64(len(raw)) + u64(leading_breaks) + u64(trailing_breaks) + 2
	if total > u64(max(int)) {
		p_fail(p, .Limit, "Scalar filter size overflow")
		return "", false
	}
	dst, rok := filter_reserve(p, int(total))
	if !rok {
		return "", false
	}
	w := 0
	for _ in 0 ..< leading_breaks {
		put_byte_raw(dst, &w, '\n')
	}
	prev_more_indented := false
	skip_indent := false
	pos := 0
	for pos < len(raw) {
		if !skip_indent {
			for i := 0; i < indent && pos < len(raw) && raw[pos] == ' '; i += 1 {
				pos += 1
			}
		}
		skip_indent = false
		more_indented := pos < len(raw) && (raw[pos] == ' ' || raw[pos] == '\t')
		line_start := w
		for pos < len(raw) && !is_break(raw[pos]) {
			put_byte_raw(dst, &w, raw[pos])
			pos += 1
		}
		line_len := w - line_start
		if pos < len(raw) && is_break(raw[pos]) {
			pos = skip_one_break_raw(raw, pos)
			if !folded {
				put_byte_raw(dst, &w, '\n')
				continue
			}
			empty_lines := 0
			look := pos
			for look < len(raw) {
				for i := 0; i < indent && look < len(raw) && raw[look] == ' '; i += 1 {
					look += 1
				}
				if look < len(raw) && is_break(raw[look]) {
					empty_lines += 1
					look = skip_one_break_raw(raw, look)
				} else {
					break
				}
			}
			next_more := look < len(raw) && (raw[look] == ' ' || raw[look] == '\t')
			if empty_lines > 0 {
				newlines := empty_lines + (1 if (more_indented || next_more) else 0)
				for _ in 0 ..< newlines {
					put_byte_raw(dst, &w, '\n')
				}
				pos = look
				skip_indent = true
				prev_more_indented = false
			} else if more_indented || next_more || prev_more_indented || line_len == 0 {
				put_byte_raw(dst, &w, '\n')
				prev_more_indented = more_indented
			} else {
				put_byte_raw(dst, &w, ' ')
				prev_more_indented = more_indented
			}
		}
	}
	if chomp == .Clip && w > 0 {
		put_byte_raw(dst, &w, '\n')
	} else if chomp == .Keep {
		for _ in 0 ..< trailing_breaks {
			put_byte_raw(dst, &w, '\n')
		}
	}
	return string(dst[:w]), true
}

