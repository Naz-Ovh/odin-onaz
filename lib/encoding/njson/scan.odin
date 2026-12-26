// Portable low-level JSON scanning: whitespace, SIMD strings, and UTF-8.
package njson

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
// scan_string_clean_full is the full-parser 32-byte fast scan used on big docs.
// Bounds: 0 <= quote_pos < len(src); SIMD needs p+32<=n; src immutable.
@(private, require_results)
scan_string_clean_full :: #force_inline proc "contextless" (src: []u8, quote_pos: int) -> (end: int, state: u8) #no_bounds_check {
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
// scan_string_tail handles the no-32-byte-window case (near end/small input).
// Bounds: 16-byte load guards p+16<=n, SWAR guards p+8<=n, scalar guards p<n;
// Alignment: unaligned loads; Lifetime: src immutable.
@(private, require_results)
scan_string_tail :: #force_no_inline proc "contextless" (src: []u8, start: int) -> (end: int, state: u8) #no_bounds_check {
	p := start
	n := len(src)
	when simd.HAS_HARDWARE_SIMD {
		if p + 16 <= n {
			SV :: simd.i8x16
			V :: simd.u8x16
			base_ptr := uintptr(raw_data(src))
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(p)))
			stop := simd.lanes_lt(transmute(SV)v, SV(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
			bits := transmute(u16)intrinsics.simd_extract_msbs(stop)
			if bits != 0 {
				off := int(intrinsics.count_trailing_zeros(bits))
				ch := src[p + off]
				if ch == '"' { return p + off, 0 }
				if ch == '\\' { return p + off, 1 }
				return p + off, 2
			}
			p += 16
		}
	}
	HIGH :: u64(0x8080_8080_8080_8080)
	ONES :: u64(0x0101_0101_0101_0101)
	CTRL :: u64(0x2020_2020_2020_2020)
	QUOTE :: u64(0x2222_2222_2222_2222)
	BSLASH :: u64(0x5c5c_5c5c_5c5c_5c5c)
	for p + 8 <= n {
		v := u64(intrinsics.unaligned_load((^u64le)(&src[p])))
		vq := v ~ QUOTE
		vs := v ~ BSLASH
		bits := (v & HIGH) | ((v - CTRL) & ~v & HIGH) | ((vq - ONES) & ~vq & HIGH) | ((vs - ONES) & ~vs & HIGH)
		if bits != 0 {
			q := p + (int(intrinsics.count_trailing_zeros(bits)) >> 3)
			if src[q] == '"' { return q, 0 }
			if src[q] == '\\' { return q, 1 }
			return q, 2
		}
		p += 8
	}
	for p < n {
		c := src[p]
		if c == '"' { return p, 0 }
		if c == '\\' { return p, 1 }
		if c < 0x20 || c >= 0x80 { return p, 2 }
		p += 1
	}
	return n, 3
}
// scan_string_clean: state 0 clean quote, 1 backslash, 2 control/UTF-8 stop, 3 resume after 32 clean bytes.
// Bounds: 0 <= quote_pos < len(src); SIMD needs p+32<=n else tail checks; src immutable.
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
			if bits != 0 {
				off := int(intrinsics.count_trailing_zeros(bits))
				qbits := transmute(u32)intrinsics.simd_extract_msbs(eqq)
				if (qbits & (bits & (u32(0) - bits))) != 0 { return p + off, 0 }
				if src[p + off] == '\\' { return p + off, 1 }
				return p + off, 2
			}
			return p + 32, 3
		}
	}
	return scan_string_tail(src, p)
}
