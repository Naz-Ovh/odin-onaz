// Portable low-level JSON byte scanning: whitespace/comments, SIMD string
// boundaries, UTF-8 validation, escape decoding, and zero-allocation value
// skipping. All routines are RFC 8259 compliant and WASM-safe.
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

@(private, require_results)
is_digit :: #force_inline proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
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

// skip_ws advances pos past RFC 8259 whitespace and returns the new position.
// Bounds: pos is clamped to len(src) up front. Main SIMD loads require
// pos+16 <= len(src); the tail load starts at len(src)-16 which is valid for
// len(src) >= 16 and lanes before pos are masked off. The source is immutable
// for the call and unaligned loads are supported.
@(private, require_results)
skip_ws :: #force_inline proc "contextless" (src: []u8, pos: int) -> int #no_bounds_check {
	n := len(src)
	i := pos
	if i < 0 {
		i = 0
	}
	if i >= n {
		return n
	}
	if src[i] > ' ' {
		return i
	}
	if src[i] == ' ' && i + 1 < n && src[i + 1] > ' ' {
		return i + 1
	}
	when simd.HAS_HARDWARE_SIMD {
		base_ptr := uintptr(raw_data(src))
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(i)))
			bits := ~transmute(u16)intrinsics.simd_extract_msbs(ws16_mask(v))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 16
		}
		if i < n && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(base)))
			xbits := u32(~transmute(u16)intrinsics.simd_extract_msbs(ws16_mask(v)))
			xbits &= u32(0xFFFF) << uint(i - base)
			bits := u16(xbits)
			if bits != 0 {
				return base + int(intrinsics.count_trailing_zeros(bits))
			}
			return n
		}
	}
	for i < n {
		c := src[i]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			return i
		}
		i += 1
	}
	return n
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
		if i >= n || !allow_comments || src[i] != '/' {
			return i, true
		}
		if i + 1 >= n {
			return i, true
		}
		next := src[i + 1]
		if next == '/' {
			i += 2
			for i < n && src[i] != '\n' && src[i] != '\r' {
				i += 1
			}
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
			if !closed {
				return n, false
			}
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
	if pos < 0 || pos >= n {
		return 0, false
	}
	b0 := src[pos]
	if b0 >= 0xC2 && b0 <= 0xDF {
		if pos + 1 >= n || (src[pos + 1] & 0xC0) != 0x80 {
			return 0, false
		}
		return 2, true
	}
	if b0 >= 0xE0 && b0 <= 0xEF {
		if pos + 2 >= n {
			return 0, false
		}
		b1 := src[pos + 1]
		b2 := src[pos + 2]
		if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
			return 0, false
		}
		if (b0 == 0xE0 && b1 < 0xA0) || (b0 == 0xED && b1 > 0x9F) {
			return 0, false
		}
		return 3, true
	}
	if b0 >= 0xF0 && b0 <= 0xF4 {
		if pos + 3 >= n {
			return 0, false
		}
		b1 := src[pos + 1]
		b2 := src[pos + 2]
		b3 := src[pos + 3]
		if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
			return 0, false
		}
		if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 > 0x8F) {
			return 0, false
		}
		return 4, true
	}
	return 0, false
}

// scan_string_segment scans a clean run of string bytes starting at start
// until the next quote, backslash, raw control byte, invalid UTF-8, or EOF.
// Valid UTF-8 sequences are skipped in place without copying.
// Bounds: main SIMD loads require pos+16 <= n; the tail load starts at n-16
// (valid for n >= 16) with earlier lanes masked off. Scalar accesses check
// pos < n, and validate_utf8_char checks its own bounds. Immutable input.
@(private, require_results)
scan_string_segment :: proc "contextless" (src: []u8, start: int) -> (end: int, term: u8, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	pos := start
	if pos < 0 {
		pos = 0
	}
	for {
		if pos >= n {
			return n, 0, .Eof, n
		}
		cand := -1
		when simd.HAS_HARDWARE_SIMD {
			base_ptr := uintptr(raw_data(src))
			for pos + 16 <= n {
				v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(pos)))
				bits := transmute(u16)intrinsics.simd_extract_msbs(string_stop16_mask(v))
				if bits != 0 {
					cand = pos + int(intrinsics.count_trailing_zeros(bits))
					break
				}
				pos += 16
			}
			if cand < 0 && pos < n && n >= 16 {
				base := n - 16
				v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(base)))
				xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(string_stop16_mask(v)))
				xbits &= u32(0xFFFF) << uint(pos - base)
				bits := u16(xbits)
				if bits != 0 {
					cand = base + int(intrinsics.count_trailing_zeros(bits))
				} else {
					return n, 0, .Eof, n
				}
			}
		}
		if cand < 0 {
			for pos < n {
				c := src[pos]
				if c == '"' || c == '\\' || c < 0x20 || c >= 0x80 {
					cand = pos
					break
				}
				pos += 1
			}
			if cand < 0 {
				return n, 0, .Eof, n
			}
		}
		c := src[cand]
		if c == '"' || c == '\\' {
			return cand, c, .None, 0
		}
		if c < 0x20 {
			return cand, 0, .Syntax, cand
		}
		seq, ok := validate_utf8_char(src, cand)
		if !ok {
			return cand, 0, .Utf8, cand
		}
		pos = cand + seq
	}
}

// scan_string_fast scans a JSON string starting at src[quote_pos] == '"'.
// Clean strings return zero-copy bounds and validated UTF-8. When a backslash
// is found the scan stops early with has_escape set; callers must then call
// decode_escaped_string (or validate_escaped_string) from quote_pos.
@(private, require_results)
scan_string_fast :: proc "contextless" (src: []u8, quote_pos: int) -> Scan_String_Result {
	res := Scan_String_Result{
		start = quote_pos + 1,
	}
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
	if p < 0 || p >= n || src[p] != '\\' {
		return p, .Syntax, p
	}
	if p + 1 >= n {
		return n, .Eof, n
	}
	switch src[p + 1] {
	case '"':
		out_cp^ = '"'
		return p + 2, .None, 0
	case '\\':
		out_cp^ = '\\'
		return p + 2, .None, 0
	case '/':
		out_cp^ = '/'
		return p + 2, .None, 0
	case 'b':
		out_cp^ = 0x08
		return p + 2, .None, 0
	case 'f':
		out_cp^ = 0x0C
		return p + 2, .None, 0
	case 'n':
		out_cp^ = 0x0A
		return p + 2, .None, 0
	case 'r':
		out_cp^ = 0x0D
		return p + 2, .None, 0
	case 't':
		out_cp^ = 0x09
		return p + 2, .None, 0
	case 'u':
		hpos := p + 2
		if hpos + 4 > n {
			return n, .Eof, n
		}
		cp, bad, ok := hex4_at(src, hpos)
		if !ok {
			return bad, .Escape, bad
		}
		if cp >= 0xD800 && cp <= 0xDBFF {
			p2 := p + 6
			if p2 >= n {
				return n, .Eof, n
			}
			if src[p2] != '\\' {
				return p, .Escape, p
			}
			if p2 + 1 >= n {
				return n, .Eof, n
			}
			if src[p2 + 1] != 'u' {
				return p2, .Escape, p2
			}
			if p2 + 6 > n {
				return n, .Eof, n
			}
			lo, bad2, ok2 := hex4_at(src, p2 + 2)
			if !ok2 {
				return bad2, .Escape, bad2
			}
			if lo < 0xDC00 || lo > 0xDFFF {
				return p2, .Escape, p2
			}
			out_cp^ = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
			return p2 + 6, .None, 0
		}
		if cp >= 0xDC00 && cp <= 0xDFFF {
			return p, .Escape, p
		}
		out_cp^ = cp
		return p + 6, .None, 0
	}
	return p + 1, .Escape, p + 1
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
	_, err := append(dst,
		u8(0xF0 | (cp >> 18)),
		u8(0x80 | ((cp >> 12) & 0x3F)),
		u8(0x80 | ((cp >> 6) & 0x3F)),
		u8(0x80 | (cp & 0x3F)))
	return err == nil
}

// decode_escaped_string decodes the JSON string at src[quote_pos] == '"' by
// bulk-appending clean SIMD-validated chunks and decoding escapes. Returns the
// byte range appended to dst and the position after the closing quote. On
// error dst is resized back to out_start.
@(private, require_results)
decode_escaped_string :: proc(
	src: []u8,
	quote_pos: int,
	dst: ^[dynamic]u8,
) -> (out_start: int, out_end: int, next_pos: int, err_code: Error_Code, err_pos: int) {
	out_start = len(dst^)
	pos := quote_pos + 1
	for {
		end, term, ec, ep := scan_string_segment(src, pos)
		if ec != .None {
			resize(dst, out_start)
			return out_start, out_start, ep, ec, ep
		}
		if end > pos {
			if _, aerr := append(dst, ..src[pos:end]); aerr != nil {
				resize(dst, out_start)
				return out_start, out_start, end, .No_Mem, end
			}
		}
		if term == '"' {
			return out_start, len(dst^), end + 1, .None, 0
		}
		cp: u32
		next, ec2, ep2 := parse_escape(src, end, &cp)
		if ec2 != .None {
			resize(dst, out_start)
			return out_start, out_start, next, ec2, ep2
		}
		if !append_utf8(dst, cp) {
			resize(dst, out_start)
			return out_start, out_start, next, .No_Mem, next
		}
		pos = next
	}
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
		if i >= n {
			return n, .Number, n
		}
	}
	c := src[i]
	if c == '0' {
		i += 1
		if i < n && is_digit(src[i]) {
			return i, .Number, i
		}
	} else if c >= '1' && c <= '9' {
		i += 1
		for i < n && is_digit(src[i]) {
			i += 1
		}
	} else {
		return i, .Number, i
	}
	if i < n && src[i] == '.' {
		i += 1
		if i >= n || !is_digit(src[i]) {
			return min(i, n), .Number, min(i, n)
		}
		for i < n && is_digit(src[i]) {
			i += 1
		}
	}
	if i < n && (src[i] == 'e' || src[i] == 'E') {
		i += 1
		if i < n && (src[i] == '+' || src[i] == '-') {
			i += 1
		}
		if i >= n || !is_digit(src[i]) {
			return min(i, n), .Number, min(i, n)
		}
		for i < n && is_digit(src[i]) {
			i += 1
		}
	}
	if i < n && !is_value_delim(src[i]) {
		return i, .Number, i
	}
	return i, .None, 0
}

@(private, require_results)
skip_literal :: proc "contextless" (src: []u8, pos: int, lit: string) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	n := len(src)
	for k in 0 ..< len(lit) {
		idx := pos + k
		if idx >= n {
			return n, .Eof, n
		}
		if src[idx] != lit[k] {
			return idx, .Syntax, idx
		}
	}
	end := pos + len(lit)
	if end < n && !is_value_delim(src[end]) {
		return end, .Syntax, end
	}
	return end, .None, 0
}

@(private, require_results)
skip_scalar_value :: proc "contextless" (src: []u8, pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	c := src[pos]
	if c == '"' {
		return skip_json_string(src, pos)
	}
	if c == '-' || is_digit(c) {
		return skip_number(src, pos)
	}
	if c == 't' {
		return skip_literal(src, pos, "true")
	}
	if c == 'f' {
		return skip_literal(src, pos, "false")
	}
	if c == 'n' {
		return skip_literal(src, pos, "null")
	}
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
	if pos < 0 || pos >= n {
		return n, .Eof, max(pos, 0)
	}
	stack: [SKIP_STACK_WORDS]u64 = {}
	depth: u32 = 0
	allow_close := false
	state := Skip_State.Value
	i := pos
	for {
		i = skip_ws(src, i)
		if i >= n {
			return n, .Eof, n
		}
		c := src[i]
		switch state {
		case .Value:
			if c == '{' || c == '[' {
				if depth >= max_depth || depth >= SKIP_STACK_DEPTH {
					return i, .Depth, i
				}
				is_obj := c == '{'
				if is_obj {
					stack[depth >> 6] |= u64(1) << (depth & 63)
					allow_close = true
				} else {
					stack[depth >> 6] &= ~(u64(1) << (depth & 63))
				}
				depth += 1
				i += 1
				state = .Object_Key if is_obj else .Array_First
				continue
			}
			end, ec, ep := skip_scalar_value(src, i)
			if ec != .None {
				return ep, ec, ep
			}
			i = end
			if depth == 0 {
				return i, .None, 0
			}
			state = .After_Value
		case .Array_First:
			if c == ']' {
				i += 1
				depth -= 1
				if depth == 0 {
					return i, .None, 0
				}
				state = .After_Value
			} else {
				state = .Value
			}
		case .Array_Next:
			state = .Value
		case .Object_Key:
			if c == '"' {
				end, ec, ep := skip_json_string(src, i)
				if ec != .None {
					return ep, ec, ep
				}
				i = end
				state = .Object_Colon
			} else if allow_close && c == '}' {
				i += 1
				depth -= 1
				if depth == 0 {
					return i, .None, 0
				}
				state = .After_Value
			} else {
				return i, .Syntax, i
			}
		case .Object_Colon:
			if c != ':' {
				return i, .Syntax, i
			}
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
				if depth == 0 {
					return i, .None, 0
				}
				state = .After_Value
			} else {
				return i, .Syntax, i
			}
		}
	}
}
