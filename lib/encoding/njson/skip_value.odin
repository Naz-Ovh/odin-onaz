// Iterative zero-allocation JSON value skipper shared by cursor scanning and raw reads.
package njson

import "base:intrinsics"
import "core:simd"

SKIP_STACK_WORDS :: 64
SKIP_STACK_DEPTH :: SKIP_STACK_WORDS * 64

@(private)
Skip_State :: enum u8 {
	Value,
	Array_First,
	Object_Key,
	Object_Colon,
	After_Value,
}

// all_digits8 reports whether the 8 bytes at src[i] are ASCII digits.
// Bounds: caller proves i+8<=len(src); Alignment: unaligned u64le load; Lifetime: src immutable.
@(private, require_results)
all_digits8 :: #force_inline proc "contextless" (src: []u8, i: int) -> bool #no_bounds_check {
	v := u64(intrinsics.unaligned_load((^u64le)(&src[i])))
	return (((v + 0x4646_4646_4646_4646) | (v - 0x3030_3030_3030_3030)) & 0x8080_8080_8080_8080) == 0
}

@(private, require_results)
// Bounds: quote_pos<n and src[quote_pos] is a quote; SIMD loads guard p+32<=n,
// scalar tail p<n; start is the first unchecked byte after a clean prefix.
skip_string_slow :: #force_no_inline proc "contextless" (src: []u8, quote_pos, start: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	end, term, ec, ep := scan_string_segment(src, start)
	if ec != .None { return ep, ec, ep }
	if term == '"' { return end + 1, .None, 0 }
	return validate_escaped_string(src, quote_pos)
}

@(private, require_results)
// Bounds: quote_pos<n, start is after a clean prefix; 32-byte loads guard p+32<=n,
// scalar tail checks p<n; non-ASCII/escaped bytes hand off to the full validator.
skip_string_long :: #force_no_inline proc "contextless" (src: []u8, quote_pos, start: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	p := start
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(src))
		for p + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(p)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(string_stop32_mask(v))
			if bits == 0 {
				p += 32
				continue
			}
			q := p + int(intrinsics.count_trailing_zeros(bits))
			ch := src[q]
			if ch == '"' { return q + 1, .None, 0 }
			if ch == '\\' { return validate_escaped_string(src, quote_pos) }
			if ch < 0x20 { return q, .Syntax, q }
			return skip_string_slow(src, quote_pos, q)
		}
	}
	for p < n {
		c := src[p]
		if c == '"' { return p + 1, .None, 0 }
		if c == '\\' { return validate_escaped_string(src, quote_pos) }
		if c < 0x20 { return p, .Syntax, p }
		if c >= 0x80 { return skip_string_slow(src, quote_pos, p) }
		p += 1
	}
	return n, .Eof, n
}

@(private, require_results)
// Bounds: quote_pos<n guaranteed by caller's '"' byte; scan_string_clean checks its
// own 32-byte window, long/slow helpers validate their spans; shared parser first32 fast path.
skip_string_value :: #force_inline proc "contextless" (src: []u8, quote_pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	end, state := scan_string_clean(src, quote_pos)
	if state == 0 { return end + 1, .None, 0 }
	if state == 1 { return validate_escaped_string(src, quote_pos) }
	if state == 2 { return skip_string_slow(src, quote_pos, end) }
	return skip_string_long(src, quote_pos, end)
}

@(private, require_results)
// Bounds: pos<n and src[pos]=='"'; key string validated then optional ws skipped with
// skip_ws_full; returns the first non-ws byte after ':'. Alignment: scalar/string checks.
skip_key_colon :: #force_inline proc "contextless" (src: []u8, pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	end, ec, ep := skip_string_value(src, pos)
	if ec != .None { return ep, ec, ep }
	i := end
	if i + 1 < n && src[i] == ':' && src[i + 1] > ' ' { return i + 1, .None, 0 }
	if i < n && src[i] <= ' ' { i = skip_ws_full(src, i) }
	if i >= n { return n, .Eof, n }
	if src[i] != ':' { return i, .Syntax, i }
	i += 1
	if i < n && src[i] <= ' ' { i = skip_ws_full(src, i) }
	if i >= n { return n, .Eof, n }
	return i, .None, 0
}

@(private, require_results)
// Bounds: caller ensures pos<len(src) and src[pos] is '-' or a digit; SWAR load guards
// i+8<=n, scalar loops guard i<n; fallback skip_number reports exact errors/positions.
skip_number_fast :: #force_inline proc "contextless" (src: []u8, pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	i := pos
	if src[i] == '-' {
		i += 1
		if i >= n { return skip_number(src, pos) }
	}
	c := src[i]
	if c == '0' {
		i += 1
		if i < n && is_digit(src[i]) { return skip_number(src, pos) }
	} else if c >= '1' && c <= '9' {
		i += 1
		for i + 8 <= n && all_digits8(src, i) { i += 8 }
		for i < n && is_digit(src[i]) { i += 1 }
	} else {
		return skip_number(src, pos)
	}
	if i < n && src[i] == '.' {
		i += 1
		if i >= n || !is_digit(src[i]) { return skip_number(src, pos) }
		for i + 8 <= n && all_digits8(src, i) { i += 8 }
		for i < n && is_digit(src[i]) { i += 1 }
	}
	if i < n && (src[i] == 'e' || src[i] == 'E') {
		i += 1
		if i < n && (src[i] == '+' || src[i] == '-') { i += 1 }
		if i >= n || !is_digit(src[i]) { return skip_number(src, pos) }
		for i + 8 <= n && all_digits8(src, i) { i += 8 }
		for i < n && is_digit(src[i]) { i += 1 }
	}
	if i < n && !is_value_delim(src[i]) { return skip_number(src, pos) }
	return i, .None, 0
}

@(private, require_results)
// Bounds: pos+4<=n for the u32 load; otherwise or on mismatch fallback skip_literal
// reports the exact failing byte position; Alignment: unaligned u32le load.
skip_literal_fast :: #force_inline proc "contextless" (src: []u8, pos: int, word: u32, lit: string) -> (next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	if pos + 4 <= len(src) && read_u32_le(src, pos) == word {
		end := pos + 4
		if end >= len(src) || is_value_delim(src[end]) { return end, .None, 0 }
	}
	return skip_literal(src, pos, lit)
}

@(private, require_results)
// Bounds: caller guarantees pos<n; string/number/literal helpers validate their own
// spans and return exact cold-path errors; Alignment: scalar/SIMD helper aligned loads;
// Lifetime: src immutable for the call.
skip_scalar_value_fast :: #force_inline proc "contextless" (src: []u8, pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	c := src[pos]
	if c == '"' { return skip_string_value(src, pos) }
	if c == '-' || is_digit(c) { return skip_number_fast(src, pos) }
	if c == 't' { return skip_literal_fast(src, pos, TRUE_WORD, "true") }
	if c == 'f' { return skip_literal_fast(src, pos, ALSE_WORD, "false") }
	if c == 'n' { return skip_literal_fast(src, pos, NULL_WORD, "null") }
	return pos, .Syntax, pos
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

// skip_value advances past one complete JSON value starting at src[pos].
// Bounds: src accesses guard i<n; SIMD string loads guard p+32<=n; stack words
// initialize at bit0 before any read; Alignment: unaligned loads in helpers;
// Lifetime: src immutable for the call.
@(private, require_results)
skip_value :: #force_no_inline proc "contextless" (src: []u8, pos: int, max_depth: u32) -> (next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	if pos < 0 || pos >= n { return n, .Eof, max(pos, 0) }
	stack: [SKIP_STACK_WORDS]u64 = ---
	depth: u32 = 0
	at_obj := false
	i := pos
	if i < n && src[i] <= ' ' { i = skip_ws_full(src, i) }
	if i >= n { return n, .Eof, n }
	for {
		c := src[i]
		if c == '{' || c == '[' {
			if depth >= max_depth || depth >= SKIP_STACK_DEPTH { return i, .Depth, i }
			word := depth >> 6
			bit := depth & 63
			if bit == 0 { stack[word] = 0 }
			at_obj = c == '{'
			if at_obj { stack[word] |= u64(1) << uint(bit) } else { stack[word] &= ~(u64(1) << uint(bit)) }
			depth += 1
			i += 1
			if i < n && src[i] <= ' ' { i = skip_ws_full(src, i) }
			if i >= n { return n, .Eof, n }
			if c == '{' {
				if src[i] != '}' {
					if src[i] != '"' { return i, .Syntax, i }
					ni, ec, ep := skip_key_colon(src, i)
					if ec != .None { return ep, ec, ep }
					i = ni
					continue
				}
				i += 1
			} else {
				if src[i] != ']' { continue }
				i += 1
			}
			depth -= 1
			if depth == 0 { return i, .None, 0 }
			pd := depth - 1
			at_obj = ((stack[pd >> 6] >> uint(pd & 63)) & 1) != 0
		} else {
			end, ec, ep := skip_scalar_value_fast(src, i)
			if ec != .None { return ep, ec, ep }
			i = end
			if depth == 0 { return i, .None, 0 }
		}
		for {
			if i >= n { return n, .Eof, n }
			ch := src[i]
			if ch <= ' ' {
				i = skip_ws_full(src, i)
				if i >= n { return n, .Eof, n }
				ch = src[i]
			}
			if ch == ',' {
				i += 1
				if i < n && src[i] <= ' ' { i = skip_ws_full(src, i) }
				if i >= n { return n, .Eof, n }
				if at_obj {
					if src[i] != '"' { return i, .Syntax, i }
					ni, ec, ep := skip_key_colon(src, i)
					if ec != .None { return ep, ec, ep }
					i = ni
				}
				break
			}
			if at_obj {
				if ch != '}' { return i, .Syntax, i }
			} else if ch != ']' {
				return i, .Syntax, i
			}
			i += 1
			depth -= 1
			if depth == 0 { return i, .None, 0 }
			pd := depth - 1
			at_obj = ((stack[pd >> 6] >> uint(pd & 63)) & 1) != 0
		}
	}
}

@(private, require_results)
// Bounds: skip_ws keeps pos<=len(src); scalar helpers validate every read; containers
// delegate to skip_value. Alignment: helper scalar/unaligned loads. Lifetime: src immutable.
cursor_skip_inline :: #force_inline proc (c: ^Cursor) -> Error #no_bounds_check {
	cursor_skip_ws(c)
	max_depth := cursor_max_depth(c)
	if c.depth > max_depth {
		return make_error(c.src, c.pos, .Depth, "maximum nesting depth exceeded")
	}
	pos := c.pos
	n := len(c.src)
	if pos < n {
		ch := c.src[pos]
		if ch == '"' || ch == '-' || is_digit(ch) || ch == 't' || ch == 'f' || ch == 'n' {
			next, ec, ep := skip_scalar_value_fast(c.src, pos)
			if ec != .None { return make_error(c.src, ep, ec, "invalid JSON value") }
			c.pos = next
			return Error{}
		}
	}
	return cursor_skip(c)
}

@(require_results)
cursor_skip :: proc(c: ^Cursor) -> Error {
	cursor_skip_ws(c)
	max_depth := cursor_max_depth(c)
	if c.depth > max_depth {
		return make_error(c.src, c.pos, .Depth, "maximum nesting depth exceeded")
	}
	next, ec, ep := skip_value(c.src, c.pos, max_depth - c.depth)
	if ec != .None {
		return make_error(c.src, ep, ec, "invalid JSON value")
	}
	c.pos = next
	return Error{}
}

@(require_results)
cursor_read_raw :: proc(c: ^Cursor) -> (raw: []u8, err: Error) {
	cursor_skip_ws(c)
	start := c.pos
	max_depth := cursor_max_depth(c)
	if c.depth > max_depth {
		return nil, make_error(c.src, c.pos, .Depth, "maximum nesting depth exceeded")
	}
	next, ec, ep := skip_value(c.src, start, max_depth - c.depth)
	if ec != .None {
		return nil, make_error(c.src, ep, ec, "invalid JSON value")
	}
	c.pos = next
	return c.src[start:next], Error{}
}

@(require_results)
cursor_find_field :: proc(c: ^Cursor, target_key: string, key_scratch: ^[dynamic]u8 = nil) -> (found: bool, err: Error) {
	enter_err := cursor_enter_object(c)
	if enter_err.code != .None {
		return false, enter_err
	}
	first := true
	for {
		key, has_more, ferr := cursor_next_field(c, &first, key_scratch)
		if ferr.code != .None {
			return false, ferr
		}
		if !has_more {
			return false, Error{}
		}
		if key == target_key {
			return true, Error{}
		}
		skip_err := cursor_skip_inline(c)
		if skip_err.code != .None {
			return false, skip_err
		}
	}
}

// cursor_finish_object consumes the remaining fields of the current object
// after the value of a field found with cursor_find_field (or iterated with
// cursor_next_field) has been read. It validates and skips all remaining
// fields and consumes the closing '}'.
@(require_results)
cursor_finish_object :: proc(c: ^Cursor) -> Error {
	n := len(c.src)
	for {
		cursor_skip_ws(c)
		if c.pos >= n {
			return make_error(c.src, n, .Eof, "unexpected end of object")
		}
		ch := c.src[c.pos]
		if ch == '}' {
			c.pos += 1
			if c.depth > 0 {
				c.depth -= 1
			}
			return Error{}
		}
		if ch != ',' {
			return make_error(c.src, c.pos, .Syntax, "expected ',' or '}' in object")
		}
		c.pos += 1
		cursor_skip_ws(c)
		if c.pos >= n {
			return make_error(c.src, n, .Eof, "unexpected end of object")
		}
		if c.src[c.pos] == '}' {
			return make_error(c.src, c.pos, .Syntax, "trailing comma in object")
		}
		if c.src[c.pos] != '"' {
			return make_error(c.src, c.pos, .Syntax, "expected string field name")
		}
		next, ec, ep := skip_json_string(c.src, c.pos)
		if ec != .None {
			return make_error(c.src, ep, ec, "invalid string field name")
		}
		c.pos = next
		cursor_skip_ws(c)
		if c.pos >= n {
			return make_error(c.src, n, .Eof, "unexpected end of input")
		}
		if c.src[c.pos] != ':' {
			return make_error(c.src, c.pos, .Syntax, "expected ':' after field name")
		}
		c.pos += 1
		serr := cursor_skip_inline(c)
		if serr.code != .None {
			return serr
		}
	}
}

@(require_results)
cursor_finish_trailing :: proc(c: ^Cursor) -> Error {
	cursor_skip_ws(c)
	if c.pos < len(c.src) {
		return make_error(c.src, c.pos, .Trailing, "trailing data after JSON value")
	}
	return Error{}
}
