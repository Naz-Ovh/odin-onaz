// HTML entity decoding, UTF-8 encoding and link component unescaping.
package markdown

// parse_entity_token decodes an HTML entity or emits & literally.
@(private, require_results)
parse_entity_token :: proc(st: ^Inline_State) -> bool {
	s := st.s
	p := st.pos
	text, end, ok := entity_at(st.ctx, s, p)
	if !ok {
		if !add_text_event(st, s[p:p + 1]) {
			return false
		}
		st.pos = p + 1
		return true
	}
	if !add_text_event(st, text) {
		return false
	}
	st.pos = end
	return true
}

// entity_at parses a numeric or named entity starting at pos.
@(private, require_results)
entity_at :: proc(ctx: ^Parse_Ctx, s: string, pos: int) -> (string, int, bool) {
	if pos >= len(s) || s[pos] != '&' {
		return "", pos, false
	}
	if pos + 2 < len(s) && s[pos + 1] == '#' {
		q := pos + 2
		base: u32 = 10
		if q < len(s) && (s[q] == 'x' || s[q] == 'X') {
			base = 16
			q += 1
		}
		start := q
		val: u32 = 0
		for q < len(s) && q - start < 8 {
			d := hex_value(s[q])
			if d < 0 || u32(d) >= base {
				break
			}
			val = val * base + u32(d)
			q += 1
		}
		if q == start || q >= len(s) || s[q] != ';' {
			return "", pos, false
		}
		if val == 0 || val > 0x10FFFF || (val >= 0xD800 && val <= 0xDFFF) {
			val = 0xFFFD
		}
		tmp: [4]u8
		n := encode_utf8_into(val, tmp[:])
		owned, ok := own_clone(ctx, string(tmp[:n]))
		if !ok {
			return "", pos, false
		}
		return owned, q + 1, true
	}
	q := pos + 1
	for q < len(s) && is_alnum_byte(s[q]) && q - pos <= 32 {
		q += 1
	}
	if q == pos + 1 || q >= len(s) || s[q] != ';' {
		return "", pos, false
	}
	name := s[pos + 1:q]
	val, found := named_entity(name)
	if !found {
		return "", pos, false
	}
	return val, q + 1, true
}

@(private, require_results)
hex_value :: #force_inline proc "contextless" (c: u8) -> int {
	if c >= '0' && c <= '9' {
		return int(c - '0')
	}
	if c >= 'a' && c <= 'f' {
		return int(c - 'a') + 10
	}
	if c >= 'A' && c <= 'F' {
		return int(c - 'A') + 10
	}
	return -1
}

// encode_utf8_into writes one code point into dst and returns byte count.
@(private, require_results)
encode_utf8_into :: proc(cp: u32, dst: []u8) -> int {
	if cp <= 0x7F {
		dst[0] = u8(cp)
		return 1
	}
	if cp <= 0x7FF {
		dst[0] = u8(0xC0 | (cp >> 6))
		dst[1] = u8(0x80 | (cp & 0x3F))
		return 2
	}
	if cp <= 0xFFFF {
		dst[0] = u8(0xE0 | (cp >> 12))
		dst[1] = u8(0x80 | ((cp >> 6) & 0x3F))
		dst[2] = u8(0x80 | (cp & 0x3F))
		return 3
	}
	dst[0] = u8(0xF0 | (cp >> 18))
	dst[1] = u8(0x80 | ((cp >> 12) & 0x3F))
	dst[2] = u8(0x80 | ((cp >> 6) & 0x3F))
	dst[3] = u8(0x80 | (cp & 0x3F))
	return 4
}

// named_entity maps common named entities to static UTF-8 literals.
@(private, require_results)
named_entity :: proc(name: string) -> (string, bool) {
	switch name {
	case "amp": return "&", true
	case "lt": return "<", true
	case "gt": return ">", true
	case "quot": return "\"", true
	case "apos": return "'", true
	case "nbsp": return "\xc2\xa0", true
	case "copy": return "\xc2\xa9", true
	case "reg": return "\xc2\xae", true
	case "trade": return "\xe2\x84\xa2", true
	case "hellip": return "\xe2\x80\xa6", true
	case "mdash": return "\xe2\x80\x94", true
	case "ndash": return "\xe2\x80\x93", true
	case "laquo": return "\xc2\xab", true
	case "raquo": return "\xc2\xbb", true
	case "lsquo": return "\xe2\x80\x98", true
	case "rsquo": return "\xe2\x80\x99", true
	case "ldquo": return "\xe2\x80\x9c", true
	case "rdquo": return "\xe2\x80\x9d", true
	case "times": return "\xc3\x97", true
	case "divide": return "\xc3\xb7", true
	case "deg": return "\xc2\xb0", true
	case "plusmn": return "\xc2\xb1", true
	case "middot": return "\xc2\xb7", true
	case "bull": return "\xe2\x80\xa2", true
	case "euro": return "\xe2\x82\xac", true
	case "pound": return "\xc2\xa3", true
	case "yen": return "\xc2\xa5", true
	case "cent": return "\xc2\xa2", true
	case "sect": return "\xc2\xa7", true
	case "para": return "\xc2\xb6", true
	}
	return "", false
}

// decode_inline_slice unescapes backslashes and entities in a link component.
@(private, require_results)
decode_inline_slice :: proc(ctx: ^Parse_Ctx, raw: string) -> (string, bool) {
	need := false
	for i in 0 ..< len(raw) {
		if raw[i] == '\\' || raw[i] == '&' {
			need = true
			break
		}
	}
	if !need {
		return raw, true
	}
	buf: [dynamic]u8
	buf.allocator = ctx.allocator
	i := 0
	for i < len(raw) {
		c := raw[i]
		if c == '\\' && i + 1 < len(raw) && is_ascii_punct(raw[i + 1]) {
			if _, err := append(&buf, raw[i + 1]); err != nil {
				delete(buf)
				ctx_fail(ctx, .Out_Of_Memory)
		return "", false
			}
			i += 2
			continue
		}
		if c == '&' {
			text, end, ok := entity_at(ctx, raw, i)
			if ok {
				if _, err := append(&buf, ..transmute([]u8)text); err != nil {
					delete(buf)
					ctx_fail(ctx, .Out_Of_Memory)
		return "", false
				}
				i = end
				continue
			}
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

