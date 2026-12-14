// Basic and literal string scanners (single-line and multiline, TOML 1.1
// \e and \xNN escapes, core:simd plain-body fast path).
package toml

import "core:unicode/utf8"

@(private, require_results)
hex_val :: proc(c: u8) -> (u32, bool) {
	if c >= '0' && c <= '9' {
		return u32(c - '0'), true
	}
	if c >= 'a' && c <= 'f' {
		return u32(c - 'a' + 10), true
	}
	if c >= 'A' && c <= 'F' {
		return u32(c - 'A' + 10), true
	}
	return 0, false
}

@(private, require_results)
parse_hex_rune :: proc(src: string, pos, count: int) -> (r: rune, next_pos: int, ok: bool) {
	if pos + count > len(src) {
		return 0, pos, false
	}
	v := u32(0)
	for i in 0 ..< count {
		d, dok := hex_val(src[pos + i])
		if !dok {
			return 0, pos + i, false
		}
		v = (v << 4) | d
	}
	if v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) {
		return 0, pos, false
	}
	return rune(v), pos + count, true
}

// skip_multiline_ws handles line-ending backslash trimming in """...""" strings.
@(private, require_results)
skip_multiline_ws :: proc(ps: ^Parser_State, start: int) -> (next_pos: int, ok: bool) {
	src := ps.src
	p := start
	for p < len(src) && is_ws(src[p]) {
		p += 1
	}
	if p >= len(src) {
		_ = ps_fail(ps, .Err_Syntax, p, "unterminated line-ending backslash")
		return p, false
	}
	if src[p] == '\n' {
		p += 1
	} else if src[p] == '\r' && p + 1 < len(src) && src[p + 1] == '\n' {
		p += 2
	} else {
		_ = ps_fail(ps, .Err_Syntax, p, "invalid line-ending backslash")
		return p, false
	}
	for p < len(src) {
		c := src[p]
		if c == ' ' || c == '\t' || c == '\n' {
			p += 1
		} else if c == '\r' && p + 1 < len(src) && src[p + 1] == '\n' {
			p += 2
		} else {
			break
		}
	}
	return p, true
}

@(private, require_results)
scan_basic_escape :: proc(
	ps: ^Parser_State,
	esc_pos: int,
	multiline: bool,
) -> (
	next_pos: int,
	cp: rune,
	emit_cp: bool,
	st: Status,
) {
	src := ps.src
	if esc_pos + 1 >= len(src) {
		return esc_pos, 0, false, ps_fail(ps, .Err_Syntax, esc_pos, "unterminated escape sequence")
	}
	c := src[esc_pos + 1]
	switch c {
	case 'b':
		return esc_pos + 2, '\b', true, .Ok
	case 't':
		return esc_pos + 2, '\t', true, .Ok
	case 'n':
		return esc_pos + 2, '\n', true, .Ok
	case 'f':
		return esc_pos + 2, '\f', true, .Ok
	case 'r':
		return esc_pos + 2, '\r', true, .Ok
	case '"':
		return esc_pos + 2, '"', true, .Ok
	case '\\':
		return esc_pos + 2, '\\', true, .Ok
	case 'e':
		return esc_pos + 2, rune(0x1B), true, .Ok
	case 'x':
		r, np, ok := parse_hex_rune(src, esc_pos + 2, 2)
		if !ok {
			return esc_pos, 0, false, ps_fail(ps, .Err_Syntax, esc_pos, "invalid \\xNN escape")
		}
		return np, r, true, .Ok
	case 'u':
		r, np, ok := parse_hex_rune(src, esc_pos + 2, 4)
		if !ok {
			return esc_pos, 0, false, ps_fail(ps, .Err_Syntax, esc_pos, "invalid \\uNNNN escape")
		}
		return np, r, true, .Ok
	case 'U':
		r, np, ok := parse_hex_rune(src, esc_pos + 2, 8)
		if !ok {
			return esc_pos, 0, false, ps_fail(ps, .Err_Syntax, esc_pos, "invalid \\UNNNNNNNN escape")
		}
		return np, r, true, .Ok
	case ' ', '\t', '\n', '\r':
		if !multiline {
			return esc_pos, 0, false, ps_fail(ps, .Err_Syntax, esc_pos, "invalid escape sequence")
		}
		np, ok := skip_multiline_ws(ps, esc_pos + 1)
		if !ok {
			return esc_pos, 0, false, .Err_Syntax
		}
		return np, 0, false, .Ok
	}
	return esc_pos, 0, false, ps_fail(ps, .Err_Syntax, esc_pos, "unknown escape sequence")
}

@(private, require_results)
scan_basic_pass :: proc(
	ps: ^Parser_State,
	body_start: int,
	multiline: bool,
	out: []u8,
) -> (
	end_pos: int,
	out_len: int,
	st: Status,
) {
	src := ps.src
	p := body_start
	w := 0
	raw := transmute([]u8)src
	for p < len(src) {
		stop := simd_str_stop(raw[p:], '"', '\\')
		if stop > 0 {
			if len(out) > 0 {
				copy(out[w : w + stop], raw[p : p + stop])
			}
			w += stop
			p += stop
		}
		if p >= len(src) {
			break
		}
		c := src[p]
		if c == '"' {
			if !multiline {
				return p + 1, w, .Ok
			}
			qcount := 1
			for p + qcount < len(src) && src[p + qcount] == '"' && qcount < 6 {
				qcount += 1
			}
			if qcount >= 6 {
				return p, 0, ps_fail(ps, .Err_Syntax, p, "too many quotes in multiline string")
			}
			extra := qcount - 3 if qcount >= 3 else qcount
			if len(out) > 0 {
				for _ in 0 ..< extra {
					out[w] = '"'
					w += 1
				}
			} else {
				w += extra
			}
			p += qcount
			if qcount >= 3 {
				return p, w, .Ok
			}
			continue
		}
		if c == '\\' {
			np, cp, emit_cp, est := scan_basic_escape(ps, p, multiline)
			if est != .Ok {
				return p, 0, est
			}
			if emit_cp {
				enc, elen := utf8.encode_rune(cp)
				if len(out) > 0 {
					copy(out[w : w + elen], enc[:elen])
				}
				w += elen
			}
			p = np
			continue
		}
		if multiline && c == '\n' {
			if len(out) > 0 {
				out[w] = '\n'
			}
			w += 1
			p += 1
			continue
		}
		if multiline && c == '\r' && p + 1 < len(src) && src[p + 1] == '\n' {
			if len(out) > 0 {
				out[w] = '\n'
			}
			w += 1
			p += 2
			continue
		}
		return p, 0, ps_fail(ps, .Err_Syntax, p, "invalid control character in string")
	}
	return p, 0, ps_fail(ps, .Err_Syntax, body_start, "unterminated basic string")
}

@(private, require_results)
scan_literal_pass :: proc(
	ps: ^Parser_State,
	body_start: int,
	multiline: bool,
	out: []u8,
) -> (
	end_pos: int,
	out_len: int,
	st: Status,
) {
	src := ps.src
	p := body_start
	w := 0
	raw := transmute([]u8)src
	for p < len(src) {
		stop := simd_str_stop(raw[p:], '\'', 0)
		if stop > 0 {
			if len(out) > 0 {
				copy(out[w : w + stop], raw[p : p + stop])
			}
			w += stop
			p += stop
		}
		if p >= len(src) {
			break
		}
		c := src[p]
		if c == '\'' {
			if !multiline {
				return p + 1, w, .Ok
			}
			qcount := 1
			for p + qcount < len(src) && src[p + qcount] == '\'' && qcount < 6 {
				qcount += 1
			}
			if qcount >= 6 {
				return p, 0, ps_fail(ps, .Err_Syntax, p, "too many quotes in multiline literal string")
			}
			extra := qcount - 3 if qcount >= 3 else qcount
			if len(out) > 0 {
				for _ in 0 ..< extra {
					out[w] = '\''
					w += 1
				}
			} else {
				w += extra
			}
			p += qcount
			if qcount >= 3 {
				return p, w, .Ok
			}
			continue
		}
		if multiline && c == '\n' {
			if len(out) > 0 {
				out[w] = '\n'
			}
			w += 1
			p += 1
			continue
		}
		if multiline && c == '\r' && p + 1 < len(src) && src[p + 1] == '\n' {
			if len(out) > 0 {
				out[w] = '\n'
			}
			w += 1
			p += 2
			continue
		}
		return p, 0, ps_fail(ps, .Err_Syntax, p, "invalid control character in literal string")
	}
	return p, 0, ps_fail(ps, .Err_Syntax, body_start, "unterminated literal string")
}

// parse_string parses basic (" or """) and literal (' or ''') TOML strings.
// Single-line strings with no escapes slice src zero-copy; escaped or multiline
// strings decode into the document arena.
@(private, require_results)
parse_string :: proc(ps: ^Parser_State, allow_multiline: bool) -> (string, Status) {
	src := ps.src
	start := ps.pos
	q := src[start]
	is_basic := q == '"'
	multiline := false
	body := start + 1
	if start + 2 < len(src) && src[start + 1] == q && src[start + 2] == q {
		if !allow_multiline {
			return "", ps_fail(ps, .Err_Syntax, start, "multiline strings are not allowed in keys")
		}
		multiline = true
		body = start + 3
		if body < len(src) && src[body] == '\n' {
			body += 1
		} else if body + 1 < len(src) && src[body] == '\r' && src[body + 1] == '\n' {
			body += 2
		}
	}

	if !multiline {
		raw := transmute([]u8)src
		esc := u8('\\') if is_basic else u8(0)
		stop := simd_str_stop(raw[body:], q, esc)
		if body + stop < len(src) && src[body + stop] == q {
			ps.pos = body + stop + 1
			return src[body : body + stop], .Ok
		}
	}

	end_pos, out_len: int
	st: Status
	if is_basic {
		end_pos, out_len, st = scan_basic_pass(ps, body, multiline, nil)
	} else {
		end_pos, out_len, st = scan_literal_pass(ps, body, multiline, nil)
	}
	if st != .Ok {
		return "", st
	}
	if out_len == 0 {
		ps.pos = end_pos
		return "", .Ok
	}
	buf, aok := arena_alloc_bytes(&ps.doc.arena, out_len)
	if !aok {
		return "", ps_fail(ps, .Err_Alloc, start, "out of memory decoding string")
	}
	st2: Status
	if is_basic {
		_, _, st2 = scan_basic_pass(ps, body, multiline, buf)
	} else {
		_, _, st2 = scan_literal_pass(ps, body, multiline, buf)
	}
	if st2 != .Ok {
		return "", st2
	}
	ps.pos = end_pos
	return string(buf), .Ok
}
