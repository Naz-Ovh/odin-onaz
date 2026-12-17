// Portable low-level JSON scanning: whitespace, SIMD strings, UTF-8, escapes, skip.
package onaz_json

import "base:intrinsics"
import "core:simd"

// Scan_String_Result holds the outcome of scanning a JSON string starting at
// the opening quote. A clean string borrows src[start:end] zero-copy and its
// UTF-8 has already been validated. next_pos is immediately after the closing
// quote (or at the escaping backslash when has_escape is set).
@(private)
Scan_String_Result :: struct {
	start:      int,
	end:        int,
	next_pos:   int,
	has_escape: bool,
	err_code:   Error_Code,
	err_pos:    int,
}

// hex_table maps ASCII hex digits to value + 1; 0 marks an invalid character.
@(private, rodata)
hex_table := [256]u8{
	'0' = 1,  '1' = 2,  '2' = 3,  '3' = 4,
	'4' = 5,  '5' = 6,  '6' = 7,  '7' = 8,
	'8' = 9,  '9' = 10,
	'A' = 11, 'B' = 12, 'C' = 13, 'D' = 14, 'E' = 15, 'F' = 16,
	'a' = 11, 'b' = 12, 'c' = 13, 'd' = 14, 'e' = 15, 'f' = 16,
}

@(private, rodata)
SIMPLE_ESCAPE := [256]u8{
	'"' = '"', '\\' = '\\', '/' = '/',
	'b' = 0x08, 'f' = 0x0C, 'n' = 0x0A, 'r' = 0x0D, 't' = 0x09,
}

@(private, require_results)
is_digit :: #force_inline proc "contextless" (c: u8) -> bool {
	return c - '0' <= 9
}

@(private, require_results)
is_value_delim :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',' || c == ']' || c == '}'
}

@(private, require_results)
ws16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_eq(v, V(' ')) | simd.lanes_eq(v, V('\t')) |
		simd.lanes_eq(v, V('\n')) | simd.lanes_eq(v, V('\r'))
}

@(private, require_results)
string_stop16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	// Signed compare: control bytes 0x00..0x1F and UTF-8 lead bytes >= 0x80
	// are both < 0x20 as i8 (negative for >= 0x80).
	SV :: simd.i8x16
	V :: simd.u8x16
	sv := transmute(SV)v
	return simd.lanes_lt(sv, SV(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
}

@(private, require_results)
string_stop32_mask :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
	SV :: simd.i8x32
	V :: simd.u8x32
	sv := transmute(SV)v
	return simd.lanes_lt(sv, SV(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
}

// skip_ws advances past RFC 8259 whitespace. Bounds: SIMD loads need pos+16 <= n; tail load starts at n-16 with earlier lanes masked.
@(private, require_results)
skip_ws :: #force_inline proc "contextless" (src: []u8, pos: int) -> int #no_bounds_check {
	n := len(src)
	i := pos
	if i < 0 { i = 0 }
	if i >= n { return n }
	if src[i] > ' ' { return i }
	if src[i] == ' ' && i + 1 < n && src[i + 1] > ' ' { return i + 1 }
	when simd.HAS_HARDWARE_SIMD {
		base_ptr := uintptr(raw_data(src))
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(i)))
			bits := ~transmute(u16)intrinsics.simd_extract_msbs(ws16_mask(v))
			if bits != 0 { return i + int(intrinsics.count_trailing_zeros(bits)) }
			i += 16
		}
		if i < n && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(base)))
			xbits := u32(~transmute(u16)intrinsics.simd_extract_msbs(ws16_mask(v))) & (u32(0xFFFF) << uint(i - base))
			if xbits != 0 { return base + int(intrinsics.count_trailing_zeros(u16(xbits))) }
			return n
		}
	}
	for i < n {
		c := src[i]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' { return i }
		i += 1
	}
	return n
}
// skip_ws_full is the out-of-line whitespace fallback for parser hot loops.
@(private, require_results)
skip_ws_full :: #force_no_inline proc "contextless" (src: []u8, pos: int) -> int {
	return skip_ws(src, pos)
}

// skip_ws_comments advances pos past whitespace and, when allow_comments is
// true, past // line comments and /* */ block comments. ok is false only when
// a block comment is unterminated.
@(private, require_results)
skip_ws_comments :: proc "contextless" (src: []u8, pos: int, allow_comments: bool) -> (new_pos: int, ok: bool) {
	n := len(src)
	i := pos
	for {
		i = skip_ws(src, i)
		if i >= n || !allow_comments || src[i] != '/' { return i, true }
		if i + 1 >= n { return i, true }
		next := src[i + 1]
		if next == '/' {
			i += 2
			for i < n && src[i] != '\n' && src[i] != '\r' { i += 1 }
			continue
		}
		if next == '*' {
			i += 2
			closed := false
			for i + 1 < n {
				if src[i] == '*' && src[i + 1] == '/' {
					i += 2
					closed = true
					break
				}
				i += 1
			}
			if !closed { return n, false }
			continue
		}
		return i, true
	}
}
// validate_utf8_char validates one multi-byte UTF-8 sequence starting at
// src[pos] (where src[pos] >= 0x80). Returns the byte length and true on a
// valid sequence, or (0, false) for overlongs, surrogates, > U+10FFFF, bad
// continuation bytes, or truncation.
@(private, require_results)
validate_utf8_char :: #force_inline proc "contextless" (src: []u8, pos: int) -> (int, bool) {
	n := len(src)
	if pos < 0 || pos >= n { return 0, false }
	b0 := src[pos]
	if b0 >= 0xC2 && b0 <= 0xDF {
		if pos + 1 >= n || (src[pos + 1] & 0xC0) != 0x80 { return 0, false }
		return 2, true
	}
	if b0 >= 0xE0 && b0 <= 0xEF {
		if pos + 2 >= n { return 0, false }
		b1 := src[pos + 1]
		if (b1 & 0xC0) != 0x80 || (src[pos + 2] & 0xC0) != 0x80 { return 0, false }
		if (b0 == 0xE0 && b1 < 0xA0) || (b0 == 0xED && b1 > 0x9F) { return 0, false }
		return 3, true
	}
	if b0 >= 0xF0 && b0 <= 0xF4 {
		if pos + 3 >= n { return 0, false }
		b1 := src[pos + 1]
		if (b1 & 0xC0) != 0x80 || (src[pos + 2] & 0xC0) != 0x80 || (src[pos + 3] & 0xC0) != 0x80 { return 0, false }
		if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 > 0x8F) { return 0, false }
		return 4, true
	}
	return 0, false
}
// utf8_seq_len validates a multi-byte sequence at pos (0 <= pos < n) and returns its length or -1.
@(private, require_results)
utf8_seq_len :: #force_inline proc "contextless" (src: []u8, pos: int, n: int) -> int #no_bounds_check {
	b0 := src[pos]
	if b0 < 0xC2 { return -1 }
	if b0 < 0xE0 {
		if pos + 1 >= n || (src[pos + 1] & 0xC0) != 0x80 { return -1 }
		return 2
	}
	if b0 < 0xF0 {
		if pos + 2 >= n { return -1 }
		b1 := src[pos + 1]
		if (b1 & 0xC0) != 0x80 || (src[pos + 2] & 0xC0) != 0x80 { return -1 }
		if (b0 == 0xE0 && b1 < 0xA0) || (b0 == 0xED && b1 > 0x9F) { return -1 }
		return 3
	}
	if b0 <= 0xF4 {
		if pos + 3 >= n { return -1 }
		b1 := src[pos + 1]
		if (b1 & 0xC0) != 0x80 || (src[pos + 2] & 0xC0) != 0x80 || (src[pos + 3] & 0xC0) != 0x80 { return -1 }
		if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 > 0x8F) { return -1 }
		return 4
	}
	return -1
}

// Bound: start <= len(src); reads guarded by pos < n.
@(private, require_results)
utf8_error_pos :: proc "contextless" (src: []u8, start: int, carry: u32) -> int #no_bounds_check {
	n := len(src)
	pos := start
	c := carry
	for c != 0 {
		if pos >= n || (src[pos] & 0xC0) != 0x80 { return min(pos, n) }
		pos += 1
		c >>= 1
	}
	for pos < n {
		b := src[pos]
		if b < 0x80 { pos += 1; continue }
		seq := utf8_seq_len(src, pos, n)
		if seq < 0 { return pos }
		pos += seq
	}
	return n
}
@(private, require_results)
utf8_fail :: #force_inline proc "contextless" (src: []u8, pos: int, carry: u32) -> (end: int, term: u8, ec: Error_Code, ep: int) {
	bad := utf8_error_pos(src, pos, carry)
	return bad, 0, .Utf8, bad
}

// Bound: SIMD loads need pos+32 <= n; scalar reads check pos < n; src immutable.
@(private, require_results)
scan_string_segment :: proc "contextless" (src: []u8, start: int) -> (end: int, term: u8, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	pos := start
	if pos < 0 { pos = 0 }
	when simd.HAS_HARDWARE_SIMD {
		V :: simd.u8x32
		SV :: simd.i8x32
		base := uintptr(raw_data(src))
		carry: u32 = 0
		for pos + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(pos)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(string_stop32_mask(v))
			if bits == 0 {
				if carry != 0 { return utf8_fail(src, pos, carry) }
				pos += 32
				continue
			}
			high_all := transmute(u32)intrinsics.simd_extract_msbs(v)
			stop := bits & ~high_all
			mask := u32(0xFFFFFFFF)
			if stop != 0 { mask = u32(0xFFFFFFFF) >> uint(31 - int(intrinsics.count_trailing_zeros(stop))) }
			hv := high_all & mask
			if hv != 0 || carry != 0 {
				vx := v ~ V(0x80)
				xsv := transmute(SV)vx
				cb := transmute(u32)intrinsics.simd_extract_msbs(simd.lanes_eq(v & V(0xC0), V(0x80))) & mask
				lead := simd.lanes_ge(xsv, SV(66)) & simd.lanes_le(xsv, SV(116))
				l234 := transmute(u32)intrinsics.simd_extract_msbs(lead) & mask
				l34 := transmute(u32)intrinsics.simd_extract_msbs(simd.lanes_ge(xsv, SV(96))) & l234
				l4 := transmute(u32)intrinsics.simd_extract_msbs(simd.lanes_ge(xsv, SV(112))) & l234
				exp := (u64(l234) << 1) | (u64(l34) << 2) | (u64(l4) << 3)
				req := u32(exp) | carry
				if (hv & ~(cb | l234)) != 0 || (req & ~mask) != 0 || cb != req { return utf8_fail(src, pos, carry) }
				nc := u32(exp >> 32)
				if stop != 0 {
					if nc != 0 { return utf8_fail(src, pos, carry) }
					carry = 0
				} else {
					carry = nc
				}
				spec := simd.lanes_eq(v, V(0xE0)) | simd.lanes_eq(v, V(0xED)) | simd.lanes_eq(v, V(0xF0)) | simd.lanes_eq(v, V(0xF4))
				sp := transmute(u32)intrinsics.simd_extract_msbs(spec) & mask
				for sp != 0 {
					p := pos + int(intrinsics.count_trailing_zeros(sp))
					if p + 1 >= n { return p, 0, .Utf8, p }
					b1 := src[p + 1]
					ok := true
					switch src[p] {
					case 0xE0: ok = b1 >= 0xA0 && b1 <= 0xBF
					case 0xED: ok = b1 >= 0x80 && b1 <= 0x9F
					case 0xF0: ok = b1 >= 0x90 && b1 <= 0xBF
					case 0xF4: ok = b1 >= 0x80 && b1 <= 0x8F
					}
					if !ok { return p, 0, .Utf8, p }
					sp &= sp - 1
				}
			}
			if stop != 0 {
				off := int(intrinsics.count_trailing_zeros(stop))
				c := src[pos + off]
				if c == '"' || c == '\\' { return pos + off, c, .None, 0 }
				return pos + off, 0, .Syntax, pos + off
			}
			pos += 32
		}
		for carry != 0 {
			if pos >= n || (src[pos] & 0xC0) != 0x80 { return min(pos, n), 0, .Utf8, min(pos, n) }
			pos += 1
			carry >>= 1
		}
	}
	for pos < n {
		c := src[pos]
		if c == '"' || c == '\\' { return pos, c, .None, 0 }
		if c < 0x20 { return pos, 0, .Syntax, pos }
		if c < 0x80 {
			pos += 1
			continue
		}
		seq := utf8_seq_len(src, pos, n)
		if seq < 0 { return pos, 0, .Utf8, pos }
		pos += seq
	}
	return n, 0, .Eof, n
}
// Bound: SIMD loads need pos+32 <= n; scalar reads check pos < n; src immutable.
@(private, require_results)
find_escaped_end :: #force_no_inline proc "contextless" (src: []u8, start: int) -> (end: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	pos := start
	if pos < 0 { pos = 0 }
	for pos < n {
		when simd.HAS_HARDWARE_SIMD {
			if pos + 32 <= n {
				base := uintptr(raw_data(src))
				v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(pos)))
				bits := transmute(u32)intrinsics.simd_extract_msbs(string_stop32_mask(v))
				high := transmute(u32)intrinsics.simd_extract_msbs(v)
				stop := bits & ~high
				if stop == 0 {
					pos += 32
					continue
				}
				idx := pos + int(intrinsics.count_trailing_zeros(stop))
				c := src[idx]
				if c == '"' { return idx, .None, 0 }
				if c == '\\' {
					if idx + 1 >= n { return n, .Eof, n }
					pos = idx + 2
					continue
				}
				return idx, .Syntax, idx
			}
		}
		c := src[pos]
		if c == '"' { return pos, .None, 0 }
		if c == '\\' {
			if pos + 1 >= n { return n, .Eof, n }
			pos += 2
			continue
		}
		if c < 0x20 { return pos, .Syntax, pos }
		pos += 1
	}
	return n, .Eof, n
}
// scan_string_fast returns zero-copy bounds and validated UTF-8; has_escape stops at backslash.
@(private, require_results)
scan_string_fast :: proc "contextless" (src: []u8, quote_pos: int) -> Scan_String_Result {
	res := Scan_String_Result{start = quote_pos + 1}
	if quote_pos < 0 || quote_pos >= len(src) {
		res.err_code = .Eof
		res.err_pos = len(src)
		res.next_pos = len(src)
		return res
	}
	end, term, ec, ep := scan_string_segment(src, quote_pos + 1)
	res.end = end
	if ec != .None {
		res.err_code = ec
		res.err_pos = ep
		res.next_pos = ep
		return res
	}
	if term == '\\' {
		res.has_escape = true
		res.next_pos = end
		return res
	}
	res.next_pos = end + 1
	return res
}
// scan_string_clean: state 0 clean quote, 1 backslash, 2 control/UTF-8 stop, 3 resume after 32 clean bytes.
// Bounds: 0 <= quote_pos < len(src); unaligned load needs p+32 <= n; src is immutable.
@(private, require_results)
scan_string_clean :: #force_inline proc "contextless" (src: []u8, quote_pos: int) -> (end: int, state: u8) #no_bounds_check {
	p := quote_pos + 1
	when simd.HAS_HARDWARE_SIMD {
		n := len(src)
		if p + 32 <= n {
			SV :: simd.i8x32
			V :: simd.u8x32
			base_ptr := uintptr(raw_data(src))
			v := intrinsics.unaligned_load((^simd.u8x32)(base_ptr + uintptr(p)))
			eqq := simd.lanes_eq(v, V('"'))
			stop := simd.lanes_lt(transmute(SV)v, SV(0x20)) | eqq | simd.lanes_eq(v, V('\\'))
			bits := transmute(u32)intrinsics.simd_extract_msbs(stop)
			qbits := transmute(u32)intrinsics.simd_extract_msbs(eqq)
			if bits != 0 {
				off := int(intrinsics.count_trailing_zeros(bits))
				if (qbits & (bits & (u32(0) - bits))) != 0 { return p + off, 0 }
				if src[p + off] == '\\' { return p + off, 1 }
				return p + off, 2
			}
			return p + 32, 3
		}
	}
	return p, 3
}
@(private, require_results)
hex4_at :: proc "contextless" (src: []u8, pos: int) -> (val: u32, bad: int, ok: bool) {
	v: u32
	for k in 0 ..< 4 {
		idx := pos + k
		h := hex_table[src[idx]]
		if h == 0 {
			return 0, idx, false
		}
		v = (v << 4) | u32(h - 1)
	}
	return v, pos, true
}

// parse_escape validates one JSON escape starting at src[p] == '\\' and
// returns the decoded code point plus the position after the escape. Surrogate
// pairs are combined; lone high/low surrogates and invalid escapes fail with
// .Escape, while truncated input fails with .Eof.
@(private, require_results)
parse_escape :: proc "contextless" (src: []u8, p: int, out_cp: ^u32) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	n := len(src)
	if p < 0 || p >= n || src[p] != '\\' { return p, .Syntax, p }
	if p + 1 >= n { return n, .Eof, n }
	esc := src[p + 1]
	if esc != 'u' {
		simple := SIMPLE_ESCAPE[esc]
		if simple == 0 { return p + 1, .Escape, p + 1 }
		out_cp^ = u32(simple)
		return p + 2, .None, 0
	}
	hpos := p + 2
	if hpos + 4 > n { return n, .Eof, n }
	cp, bad, ok := hex4_at(src, hpos)
	if !ok { return bad, .Escape, bad }
	if cp >= 0xD800 && cp <= 0xDBFF {
		p2 := p + 6
		if p2 >= n { return n, .Eof, n }
		if src[p2] != '\\' { return p, .Escape, p }
		if p2 + 1 >= n { return n, .Eof, n }
		if src[p2 + 1] != 'u' { return p2, .Escape, p2 }
		if p2 + 6 > n { return n, .Eof, n }
		lo, bad2, ok2 := hex4_at(src, p2 + 2)
		if !ok2 { return bad2, .Escape, bad2 }
		if lo < 0xDC00 || lo > 0xDFFF { return p2, .Escape, p2 }
		out_cp^ = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
		return p2 + 6, .None, 0
	}
	if cp >= 0xDC00 && cp <= 0xDFFF { return p, .Escape, p }
	out_cp^ = cp
	return p + 6, .None, 0
}
@(private)
append_utf8 :: #force_inline proc (dst: ^[dynamic]u8, cp: u32) -> bool {
	if cp <= 0x7F {
		_, err := append(dst, u8(cp))
		return err == nil
	} else if cp <= 0x7FF {
		_, err := append(dst, u8(0xC0 | (cp >> 6)), u8(0x80 | (cp & 0x3F)))
		return err == nil
	} else if cp <= 0xFFFF {
		_, err := append(dst, u8(0xE0 | (cp >> 12)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F)))
		return err == nil
	}
	_, err := append(dst, u8(0xF0 | (cp >> 18)), u8(0x80 | ((cp >> 12) & 0x3F)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F)))
	return err == nil
}
// unesc_ensure grows dst with non-zero reserve so decoding never zeroes or
// wastes capacity; need is the required total byte length.
@(private, require_results)
unesc_ensure :: #force_inline proc (dst: ^[dynamic]u8, need: int) -> (buf: [^]u8, cap_cur: int, ok: bool) {
	cap_cur = cap(dst^)
	if need <= cap_cur { return raw_data(dst^), cap_cur, true }
	new_cap := max(need, 64)
	if cap_cur <= max(int) / 2 {
		doubled := cap_cur * 2
		if doubled > new_cap { new_cap = doubled }
	}
	if err := non_zero_reserve(dst, new_cap); err != nil { return nil, cap_cur, false }
	return raw_data(dst^), cap(dst^), true
}
// decode_escaped_from decodes an escaped string (first_end >= 0 is a known backslash).
// Bounds: reads are guarded by scan/parse_escape; buf writes are capacity-checked by unesc_ensure.
@(private, require_results)
decode_escaped_from :: proc(
	src: []u8,
	quote_pos: int,
	first_end: int,
	dst: ^[dynamic]u8,
) -> (out_start: int, out_end: int, next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	out_start = len(dst^)
	pos := quote_pos + 1
	w := out_start
	buf := raw_data(dst^)
	cap_cur := cap(dst^)
	n := len(src)
	known := first_end
	for {
		end, term := known, u8('\\')
		if end < 0 {
			scan_pos := pos
			when simd.HAS_HARDWARE_SIMD {
				base := uintptr(raw_data(src))
				for scan_pos + 32 <= n {
					v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(scan_pos)))
					bits := transmute(u32)intrinsics.simd_extract_msbs(string_stop32_mask(v))
					if bits != 0 {
						idx := scan_pos + int(intrinsics.count_trailing_zeros(bits))
						c := src[idx]
						if c == '"' || c == '\\' {
							end = idx
							term = c
						}
						break
					}
					scan_pos += 32
				}
			}
			if end < 0 {
				e2, t2, ec, ep := scan_string_segment(src, scan_pos)
				if ec != .None { return out_start, out_start, ep, ec, ep }
				end, term = e2, t2
			}
		}
		known = -1
		if end > pos {
			chunk := end - pos
			if w + chunk > cap_cur {
				nb, ncap, ok := unesc_ensure(dst, w + chunk)
				if !ok { return out_start, out_start, end, .No_Mem, end }
				buf = nb
				cap_cur = ncap
			}
			intrinsics.mem_copy(&buf[w], &src[pos], chunk)
			w += chunk
		}
		if term == '"' {
			if serr := non_zero_resize(dst, w); serr != nil { return out_start, out_start, end + 1, .No_Mem, end + 1 }
			return out_start, w, end + 1, .None, 0
		}
		if end + 1 < n {
			simple := SIMPLE_ESCAPE[src[end + 1]]
			if simple != 0 {
				if w >= cap_cur {
					nb, ncap, ok := unesc_ensure(dst, w + 1)
					if !ok { return out_start, out_start, end + 2, .No_Mem, end + 2 }
					buf = nb
					cap_cur = ncap
				}
				buf[w] = simple
				w += 1
				pos = end + 2
				continue
			}
		}
		cp: u32
		next, ec2, ep2 := parse_escape(src, end, &cp)
		if ec2 != .None { return out_start, out_start, next, ec2, ep2 }
		b0, b1, b2, b3: u8
		seq_len := 1
		if cp <= 0x7F {
			b0 = u8(cp)
		} else if cp <= 0x7FF {
			seq_len, b0, b1 = 2, u8(0xC0 | (cp >> 6)), u8(0x80 | (cp & 0x3F))
		} else if cp <= 0xFFFF {
			seq_len, b0, b1, b2 = 3, u8(0xE0 | (cp >> 12)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F))
		} else {
			seq_len, b0, b1, b2, b3 = 4, u8(0xF0 | (cp >> 18)), u8(0x80 | ((cp >> 12) & 0x3F)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F))
		}
		if w + seq_len > cap_cur {
			nb, ncap, ok := unesc_ensure(dst, w + seq_len)
			if !ok { return out_start, out_start, next, .No_Mem, next }
			buf = nb
			cap_cur = ncap
		}
		buf[w] = b0
		if seq_len > 1 { buf[w + 1] = b1 }
		if seq_len > 2 { buf[w + 2] = b2 }
		if seq_len > 3 { buf[w + 3] = b3 }
		w += seq_len
		pos = next
	}
}
// decode_escaped_string decodes src[quote_pos] into dst, committing dst.len only on success.
@(private, require_results)
decode_escaped_string :: proc(
	src: []u8,
	quote_pos: int,
	dst: ^[dynamic]u8,
) -> (out_start: int, out_end: int, next_pos: int, err_code: Error_Code, err_pos: int) {
	return decode_escaped_from(src, quote_pos, -1, dst)
}

// validate_escaped_string validates an escaped JSON string without allocating.
@(private, require_results)
validate_escaped_string :: proc "contextless" (src: []u8, quote_pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	pos := quote_pos + 1
	for {
		end, term, ec, ep := scan_string_segment(src, pos)
		if ec != .None {
			return ep, ec, ep
		}
		if term == '"' {
			return end + 1, .None, 0
		}
		cp: u32
		next, ec2, ep2 := parse_escape(src, end, &cp)
		if ec2 != .None {
			return next, ec2, ep2
		}
		pos = next
	}
}

@(private, require_results)
skip_json_string :: proc "contextless" (src: []u8, quote_pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	r := scan_string_fast(src, quote_pos)
	if r.err_code != .None {
		return r.next_pos, r.err_code, r.err_pos
	}
	if !r.has_escape {
		return r.next_pos, .None, 0
	}
	return validate_escaped_string(src, quote_pos)
}

@(private, require_results)
skip_number :: proc "contextless" (src: []u8, pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	n := len(src)
	i := pos
	if src[i] == '-' {
		i += 1
		if i >= n { return n, .Number, n }
	}
	c := src[i]
	if c == '0' {
		i += 1
		if i < n && is_digit(src[i]) { return i, .Number, i }
	} else if c >= '1' && c <= '9' {
		i += 1
		for i < n && is_digit(src[i]) { i += 1 }
	} else {
		return i, .Number, i
	}
	if i < n && src[i] == '.' {
		i += 1
		if i >= n || !is_digit(src[i]) { return min(i, n), .Number, min(i, n) }
		for i < n && is_digit(src[i]) { i += 1 }
	}
	if i < n && (src[i] == 'e' || src[i] == 'E') {
		i += 1
		if i < n && (src[i] == '+' || src[i] == '-') { i += 1 }
		if i >= n || !is_digit(src[i]) { return min(i, n), .Number, min(i, n) }
		for i < n && is_digit(src[i]) { i += 1 }
	}
	if i < n && !is_value_delim(src[i]) { return i, .Number, i }
	return i, .None, 0
}
@(private, require_results)
skip_literal :: proc "contextless" (src: []u8, pos: int, lit: string) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	n := len(src)
	for k in 0 ..< len(lit) {
		idx := pos + k
		if idx >= n { return n, .Eof, n }
		if src[idx] != lit[k] { return idx, .Syntax, idx }
	}
	end := pos + len(lit)
	if end < n && !is_value_delim(src[end]) { return end, .Syntax, end }
	return end, .None, 0
}
@(private, require_results)
skip_scalar_value :: proc "contextless" (src: []u8, pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	c := src[pos]
	if c == '"' { return skip_json_string(src, pos) }
	if c == '-' || is_digit(c) { return skip_number(src, pos) }
	if c == 't' { return skip_literal(src, pos, "true") }
	if c == 'f' { return skip_literal(src, pos, "false") }
	if c == 'n' { return skip_literal(src, pos, "null") }
	return pos, .Syntax, pos
}
SKIP_STACK_WORDS :: 64
SKIP_STACK_DEPTH :: SKIP_STACK_WORDS * 64

Skip_State :: enum u8 {
	Value,
	Array_First,
	Array_Next,
	Object_Key,
	Object_Colon,
	After_Value,
}

@(private, require_results)
skip_stack_is_object :: #force_inline proc "contextless" (stack: ^[SKIP_STACK_WORDS]u64, depth: u32) -> bool {
	d := depth - 1
	return ((stack[d >> 6] >> (d & 63)) & 1) != 0
}

// skip_value advances past one complete JSON value starting at src[pos]
// (already at the first non-whitespace byte). Syntax, strings, UTF-8, numbers,
// literals, and max_depth are validated iteratively with an explicit bitstack
// and zero allocations.
@(private, require_results)
skip_value :: proc "contextless" (src: []u8, pos: int, max_depth: u32) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	n := len(src)
	if pos < 0 || pos >= n { return n, .Eof, max(pos, 0) }
	stack: [SKIP_STACK_WORDS]u64 = {}
	depth: u32 = 0
	allow_close := false
	state := Skip_State.Value
	i := pos
	for {
		i = skip_ws(src, i)
		if i >= n { return n, .Eof, n }
		c := src[i]
		switch state {
		case .Value:
			if c == '{' || c == '[' {
				if depth >= max_depth || depth >= SKIP_STACK_DEPTH { return i, .Depth, i }
				if c == '{' {
					stack[depth >> 6] |= u64(1) << (depth & 63)
					allow_close = true
				} else {
					stack[depth >> 6] &= ~(u64(1) << (depth & 63))
				}
				depth += 1
				i += 1
				state = .Object_Key if c == '{' else .Array_First
				continue
			}
			end, ec, ep := skip_scalar_value(src, i)
			if ec != .None { return ep, ec, ep }
			i = end
			if depth == 0 { return i, .None, 0 }
			state = .After_Value
		case .Array_First:
			if c == ']' {
				i += 1
				depth -= 1
				if depth == 0 { return i, .None, 0 }
				state = .After_Value
			} else {
				state = .Value
			}
		case .Array_Next:
			state = .Value
		case .Object_Key:
			if c == '"' {
				end, ec, ep := skip_json_string(src, i)
				if ec != .None { return ep, ec, ep }
				i = end
				state = .Object_Colon
			} else if allow_close && c == '}' {
				i += 1
				depth -= 1
				if depth == 0 { return i, .None, 0 }
				state = .After_Value
			} else {
				return i, .Syntax, i
			}
		case .Object_Colon:
			if c != ':' { return i, .Syntax, i }
			i += 1
			state = .Value
		case .After_Value:
			is_obj := skip_stack_is_object(&stack, depth)
			if c == ',' {
				i += 1
				allow_close = false
				state = .Object_Key if is_obj else .Array_Next
			} else if (is_obj && c == '}') || (!is_obj && c == ']') {
				i += 1
				depth -= 1
				if depth == 0 { return i, .None, 0 }
				state = .After_Value
			} else {
				return i, .Syntax, i
			}
		}
	}
}