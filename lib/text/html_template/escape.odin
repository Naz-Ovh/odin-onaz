// Fast output primitives: HTML escaping, URL checks and JSON strings.
package html_template

import "base:intrinsics"
import "base:runtime"
import "core:simd"
import "core:strconv"
import "core:unicode/utf8"

// spare_slice returns dst spare bytes for writing without a temporary buffer.
// Bounds: after reserve cap >= old+need; raw.len is unchanged until commit.
@(private, require_results)
spare_slice :: #force_inline proc(dst: ^[dynamic]u8, need: int) -> (buf: []u8, ok: bool) {
	raw := (^runtime.Raw_Dynamic_Array)(dst)
	old := raw.len
	if raw.cap - old < need {
		if rerr := runtime.non_zero_reserve(dst, old + need); rerr != nil {
			return nil, false
		}
		raw = (^runtime.Raw_Dynamic_Array)(dst)
	}
	ptr := ([^]u8)(raw.data)
	return ptr[old:old + need], true
}

// commit_spare advances dst length after writing n bytes at spare offset old.
@(private)
commit_spare :: #force_inline proc(dst: ^[dynamic]u8, old, n: int) {
	// Bounds: n was written inside a spare_slice of at least n bytes.
	raw := (^runtime.Raw_Dynamic_Array)(dst)
	raw.len = old + n
}

@(private, require_results)
out_bytes :: #force_inline proc(dst: ^[dynamic]u8, b: []u8) -> bool {
	if len(b) == 0 {
		return true
	}
	raw := (^runtime.Raw_Dynamic_Array)(dst)
	if raw.len + len(b) <= raw.cap {
		// Bounds: raw.len+len(b) <= cap, and cap>0 implies data is non-nil.
		dest := rawptr(uintptr(raw.data) + uintptr(raw.len))
		intrinsics.mem_copy(dest, raw_data(b), len(b))
		raw.len += len(b)
		return true
	}
	_, err := runtime.non_zero_append(dst, ..b)
	return err == nil
}

@(private, require_results)
out_string :: #force_inline proc(dst: ^[dynamic]u8, s: string) -> bool {
	return out_bytes(dst, transmute([]u8)s)
}

@(private, require_results)
out_byte :: #force_inline proc(dst: ^[dynamic]u8, b: u8) -> bool {
	raw := (^runtime.Raw_Dynamic_Array)(dst)
	if raw.len < raw.cap {
		// Bounds: raw.len < cap, so the slot is inside the allocation.
		ptr := ([^]u8)(raw.data)
		ptr[raw.len] = b
		raw.len += 1
		return true
	}
	_, err := runtime.non_zero_append(dst, b)
	return err == nil
}

@(private, require_results)
out_int :: proc(dst: ^[dynamic]u8, v: i64) -> bool {
	old := len(dst^)
	buf, bok := spare_slice(dst, 24)
	if !bok {
		return false
	}
	s, sok := strconv.write_int(buf, v, 10)
	if !sok {
		return false
	}
	commit_spare(dst, old, len(s))
	return true
}

@(private, require_results)
out_uint :: proc(dst: ^[dynamic]u8, v: u64) -> bool {
	old := len(dst^)
	buf, bok := spare_slice(dst, 24)
	if !bok {
		return false
	}
	s, sok := strconv.write_uint(buf, v, 10)
	if !sok {
		return false
	}
	commit_spare(dst, old, len(s))
	return true
}

@(private, require_results)
out_float :: proc(dst: ^[dynamic]u8, v: f64, bits: int) -> bool {
	old := len(dst^)
	buf, bok := spare_slice(dst, 64)
	if !bok {
		return false
	}
	s, sok := strconv.write_float(buf, v, 'g', -1, bits, {})
	if !sok {
		return false
	}
	commit_spare(dst, old, len(s))
	return true
}

@(private, require_results)
is_escape_byte5 :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == '&' || c == '<' || c == '>' || c == '"' || c == '\''
}

// find_escape5 returns the first byte needing HTML escaping at or after start.
// Bounds: vector loads require i+width <= n; scalar tail reads need i < n.
// Alignment: unaligned_load accepts any address. Lifetime: buf is immutable.
@(private, require_results)
find_escape5 :: proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	if i < 0 {
		i = 0
	}
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(html_mask32_5(v))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 32
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(html_mask16_5(v)))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
	}
	for i < n {
		if is_escape_byte5(buf[i]) {
			return i
		}
		i += 1
	}
	return n
}

when simd.HAS_HARDWARE_SIMD {
	@(private, require_results)
	html_mask32_5 :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
		V :: simd.u8x32
		return simd.lanes_eq(v, V('&')) | simd.lanes_eq(v, V('<')) |
			simd.lanes_eq(v, V('>')) | simd.lanes_eq(v, V('"')) |
			simd.lanes_eq(v, V('\''))
	}

	@(private, require_results)
	html_mask16_5 :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
		V :: simd.u8x16
		return simd.lanes_eq(v, V('&')) | simd.lanes_eq(v, V('<')) |
			simd.lanes_eq(v, V('>')) | simd.lanes_eq(v, V('"')) |
			simd.lanes_eq(v, V('\''))
	}
}

// html_escape appends text with &, <, >, " and ' escaped.
@(private, require_results)
html_escape :: proc(dst: ^[dynamic]u8, s: string) -> bool {
	b := transmute([]u8)s
	p := 0
	for p < len(b) {
		idx := find_escape5(b, p)
		if idx > p {
			if !out_bytes(dst, b[p:idx]) {
				return false
			}
		}
		if idx >= len(b) {
			break
		}
		ok := true
		switch b[idx] {
		case '&':
			ok = out_string(dst, "&amp;")
		case '<':
			ok = out_string(dst, "&lt;")
		case '>':
			ok = out_string(dst, "&gt;")
		case '"':
			ok = out_string(dst, "&quot;")
		case '\'':
			ok = out_string(dst, "&#39;")
		}
		if !ok {
			return false
		}
		p = idx + 1
	}
	return true
}

@(private)
hex_digit :: #force_inline proc(v: u8, upper: bool) -> u8 {
	if v < 10 {
		return '0' + v
	}
	return ('A' if upper else 'a') + (v - 10)
}

@(private, require_results)
out_percent_encoded :: proc(dst: ^[dynamic]u8, s: string) -> bool {
	for c in transmute([]u8)s {
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '.' || c == '_' || c == '~' {
			if !out_byte(dst, c) {
				return false
			}
		} else {
			if !out_byte(dst, '%') || !out_byte(dst, hex_digit(c >> 4, true)) ||
				!out_byte(dst, hex_digit(c & 0x0f, true)) {
				return false
			}
		}
	}
	return true
}

@(private)
entity_ascii :: proc(name: string) -> (ch: u8, ok: bool) {
	switch name {
	case "colon": return ':', true
	case "tab": return '\t', true
	case "newline": return '\n', true
	case "sol": return '/', true
	case "quest": return '?', true
	case "num": return '#', true
	case "period": return '.', true
	case "plus": return '+', true
	case "amp": return '&', true
	case "lt": return '<', true
	case "gt": return '>', true
	case "quot": return '"', true
	case "apos": return '\'', true
	case "semi": return ';', true
	case "ast": return '*', true
	case "lpar": return '(', true
	case "rpar": return ')', true
	}
	return 0, false
}

@(private)
decode_scheme_entity :: proc(s: string) -> (ch: u8, consumed: int, ok: bool) {
	if len(s) < 3 || s[0] != '&' {
		return 0, 0, false
	}
	semi := -1
	limit := min(len(s), 32)
	for i in 1 ..< limit {
		if s[i] == ';' {
			semi = i
			break
		}
	}
	if semi < 0 {
		return 0, 0, false
	}
	body := s[1:semi]
	if len(body) == 0 {
		return 0, 0, false
	}
	if body[0] == '#' {
		base: u32 = 10
		start := 1
		if len(body) > 1 && (body[1] == 'x' || body[1] == 'X') {
			base = 16
			start = 2
		}
		if start >= len(body) {
			return 0, 0, false
		}
		val: u32 = 0
		bb := transmute([]u8)body
		for c in bb[start:] {
			d: u32 = 0
			if c >= '0' && c <= '9' {
				d = u32(c - '0')
			} else if base == 16 && c >= 'a' && c <= 'f' {
				d = u32(c - 'a') + 10
			} else if base == 16 && c >= 'A' && c <= 'F' {
				d = u32(c - 'A') + 10
			} else {
				return 0, 0, false
			}
			if d >= base {
				return 0, 0, false
			}
			val = val * base + d
			if val > 0x7f {
				return 0, 0, false
			}
		}
		return u8(val), semi + 1, true
	}
	lower: [16]u8
	n := 0
	bb := transmute([]u8)body
	for c in bb {
		if n >= len(lower) {
			return 0, 0, false
		}
		lc: u8 = c
		if lc >= 'A' && lc <= 'Z' {
			lc += 32
		}
		lower[n] = lc
		n += 1
	}
	v, vok := entity_ascii(string(lower[:n]))
	if !vok {
		return 0, 0, false
	}
	return v, semi + 1, true
}

// url_start_allowed reports whether a value is a relative URL or an allowed scheme.
@(private)
url_start_allowed :: proc(v: string) -> bool {
	i := 0
	for i < len(v) && (v[i] <= 0x20 || v[i] == 0x7f) {
		i += 1
	}
	scheme: [16]u8
	n := 0
	bad := false
	for i < len(v) {
		c := v[i]
		if c == '&' {
			dec, adv, ok := decode_scheme_entity(v[i:])
			if !ok {
				bad = true
				i += 1
				continue
			}
			c = dec
			i += adv
		} else {
			i += 1
		}
		if c == ':' {
			if bad || n == 0 {
				return false
			}
			s := string(scheme[:n])
			return s == "http" || s == "https" || s == "mailto" || s == "tel"
		}
		if c == '/' || c == '?' || c == '#' {
			return true
		}
		if c == '\t' || c == '\n' || c == '\r' {
			continue
		}
		if c <= 0x20 || c == 0x7f {
			bad = true
			continue
		}
		if c >= 'A' && c <= 'Z' {
			c += 32
		}
		if n >= len(scheme) {
			bad = true
		} else {
			scheme[n] = c
			n += 1
		}
	}
	return true
}

@(private, require_results)
out_url_start :: proc(dst: ^[dynamic]u8, v: string) -> bool {
	if !url_start_allowed(v) {
		return out_string(dst, "about:invalid")
	}
	return html_escape(dst, v)
}

// out_url_slash_prefix writes a value that follows a fixed '/'. Its leading slashes and backslashes
// are percent-encoded, else the URL would name another site. So are tabs and line breaks between
// them, because browsers drop those.
@(private, require_results)
out_url_slash_prefix :: proc(dst: ^[dynamic]u8, s: string) -> bool {
	i := 0
	lead: for i < len(s) {
		code := ""
		switch s[i] {
		case '/':
			code = "%2F"
		case '\\':
			code = "%5C"
		case '\t':
			code = "%09"
		case '\n':
			code = "%0A"
		case '\r':
			code = "%0D"
		case:
			break lead
		}
		if !out_string(dst, code) {
			return false
		}
		i += 1
	}
	return html_escape(dst, s[i:])
}

// html_escape_url_scheme escapes attr text and writes ':' as %3A.
@(private, require_results)
html_escape_url_scheme :: proc(dst: ^[dynamic]u8, s: string) -> bool {
	b := transmute([]u8)s
	i := 0
	for i < len(b) {
		start := i
		for i < len(b) {
			c := b[i]
			if c == ':' || is_escape_byte5(c) {
				break
			}
			i += 1
		}
		if i > start {
			if !out_bytes(dst, b[start:i]) {
				return false
			}
		}
		if i >= len(b) {
			break
		}
		ok := true
		switch b[i] {
		case ':':
			ok = out_string(dst, "%3A")
		case '&':
			ok = out_string(dst, "&amp;")
		case '<':
			ok = out_string(dst, "&lt;")
		case '>':
			ok = out_string(dst, "&gt;")
		case '"':
			ok = out_string(dst, "&quot;")
		case '\'':
			ok = out_string(dst, "&#39;")
		}
		if !ok {
			return false
		}
		i += 1
	}
	return true
}

// out_json_string writes s as a double-quoted JSON string with script-safe escapes.
@(private, require_results)
out_json_string :: proc(dst: ^[dynamic]u8, s: string) -> bool {
	if !out_byte(dst, '"') {
		return false
	}
	b := transmute([]u8)s
	i := 0
	for i < len(b) {
		c := b[i]
		if c < 0x80 {
			ok := true
			switch c {
			case '"':
				ok = out_string(dst, "\\\"")
			case '\\':
				ok = out_string(dst, "\\\\")
			case '\b':
				ok = out_string(dst, "\\b")
			case '\f':
				ok = out_string(dst, "\\f")
			case '\n':
				ok = out_string(dst, "\\n")
			case '\r':
				ok = out_string(dst, "\\r")
			case '\t':
				ok = out_string(dst, "\\t")
			case '<':
				ok = out_string(dst, "\\u003c")
			case '>':
				ok = out_string(dst, "\\u003e")
			case '&':
				ok = out_string(dst, "\\u0026")
			case '/':
				ok = out_string(dst, "\\/")
			case:
				if c < 0x20 {
					ok = out_string(dst, "\\u00") && out_byte(dst, hex_digit(c >> 4, false)) &&
						out_byte(dst, hex_digit(c & 0x0f, false))
				} else {
					ok = out_byte(dst, c)
				}
			}
			if !ok {
				return false
			}
			i += 1
			continue
		}
		r, w := utf8.decode_rune_in_bytes(b[i:])
		if w <= 0 {
			w = 1
		}
		if w == 1 && r == utf8.RUNE_ERROR {
			if !out_string(dst, "\\ufffd") {
				return false
			}
			i += 1
			continue
		}
		if r == 0x2028 {
			if !out_string(dst, "\\u2028") {
				return false
			}
		} else if r == 0x2029 {
			if !out_string(dst, "\\u2029") {
				return false
			}
		} else {
			if !out_bytes(dst, b[i:i + w]) {
				return false
			}
		}
		i += w
	}
	return out_byte(dst, '"')
}
