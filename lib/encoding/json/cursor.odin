// Zero-allocation on-demand JSON Cursor over borrowed []u8.
// Inspired by sonic-rs LazyValue and simdjson On-Demand: callers navigate the
// document directly, reading scalars and iterating containers without building
// a DOM. Strictly RFC 8259 compliant and backed by scan.odin/numbers.odin.
package onaz_json

import "base:intrinsics"
import "base:runtime"
import "core:strings"

// Little-endian u32 encodings for fast 4-byte literal matching.
LIT_TRUE_LE  :: u32(0x6575_7274) // "true"
LIT_NULL_LE  :: u32(0x6c6c_756e) // "null"
LIT_ALSE_LE  :: u32(0x6573_6c61) // "alse"

@(private, require_results)
cursor_max_depth :: #force_inline proc "contextless" (c: ^Cursor) -> u32 {
	return c.max_depth if c.max_depth != 0 else DEFAULT_MAX_DEPTH
}

// match_literal4 compares four expected literal bytes starting at src[pos],
// using an unaligned u32le load on the fast path. The caller guarantees the
// first byte was already inspected where appropriate. On success it also
// verifies the following byte is EOF or a JSON value delimiter.
@(private, require_results)
match_literal4 :: proc (src: []u8, pos: int, le: u32, lit: string) -> (end: int, err: Error) {
	n := len(src)
	if pos + 4 <= n {
		base := uintptr(raw_data(src))
		v := u32(intrinsics.unaligned_load((^u32le)(base + uintptr(pos))))
		if v != le {
			return pos, make_error(src, pos, .Syntax, "invalid JSON literal")
		}
		end = pos + 4
	} else {
		for k in 0 ..< 4 {
			idx := pos + k
			if idx >= n {
				return n, make_error(src, n, .Eof, "unexpected end of input in literal")
			}
			if src[idx] != lit[k] {
				return idx, make_error(src, idx, .Syntax, "invalid JSON literal")
			}
		}
		return n, make_error(src, n, .Eof, "unexpected end of input in literal")
	}
	if end < n && !is_value_delim(src[end]) {
		return end, make_error(src, end, .Syntax, "invalid character after JSON literal")
	}
	return end, Error{}
}

@(require_results)
cursor_init :: #force_inline proc "contextless" (src: []u8, max_depth: u32 = DEFAULT_MAX_DEPTH) -> Cursor {
	return Cursor{
		src       = src,
		pos       = 0,
		depth     = 0,
		max_depth = max_depth,
	}
}

@(require_results)
cursor_init_string :: #force_inline proc "contextless" (src: string, max_depth: u32 = DEFAULT_MAX_DEPTH) -> Cursor {
	return cursor_init(transmute([]u8)src, max_depth)
}

cursor_skip_ws :: #force_inline proc "contextless" (c: ^Cursor) {
	c.pos = skip_ws(c.src, c.pos)
}

@(require_results)
cursor_eof :: #force_inline proc "contextless" (c: ^Cursor) -> bool {
	c.pos = skip_ws(c.src, c.pos)
	return c.pos >= len(c.src)
}

@(require_results)
cursor_peek_kind :: proc(c: ^Cursor) -> (Kind, Error) {
	cursor_skip_ws(c)
	if c.pos >= len(c.src) {
		return .Null, make_error(c.src, len(c.src), .Eof, "unexpected end of input")
	}
	ch := c.src[c.pos]
	switch ch {
	case 'n':
		return .Null, Error{}
	case 't', 'f':
		return .Bool, Error{}
	case '"':
		return .String, Error{}
	case '[':
		return .Array, Error{}
	case '{':
		return .Object, Error{}
	case '-', '0' ..= '9':
		return .Float, Error{}
	}
	return .Null, make_error(c.src, c.pos, .Syntax, "unexpected character")
}

@(require_results)
cursor_read_null :: proc(c: ^Cursor) -> Error {
	cursor_skip_ws(c)
	n := len(c.src)
	if c.pos >= n {
		return make_error(c.src, n, .Eof, "unexpected end of input")
	}
	if c.src[c.pos] != 'n' {
		return make_error(c.src, c.pos, .Syntax, "expected null")
	}
	end, lerr := match_literal4(c.src, c.pos, LIT_NULL_LE, "null")
	if lerr.code != .None {
		return lerr
	}
	c.pos = end
	return Error{}
}

@(require_results)
cursor_read_bool :: proc(c: ^Cursor) -> (bool, Error) {
	cursor_skip_ws(c)
	n := len(c.src)
	if c.pos >= n {
		return false, make_error(c.src, n, .Eof, "unexpected end of input")
	}
	ch := c.src[c.pos]
	if ch == 't' {
		end, lerr := match_literal4(c.src, c.pos, LIT_TRUE_LE, "true")
		if lerr.code != .None {
			return false, lerr
		}
		c.pos = end
		return true, Error{}
	}
	if ch == 'f' {
		end, lerr := match_literal4(c.src, c.pos + 1, LIT_ALSE_LE, "alse")
		if lerr.code != .None {
			return false, lerr
		}
		c.pos = end
		return false, Error{}
	}
	return false, make_error(c.src, c.pos, .Syntax, "expected boolean")
}

@(require_results)
cursor_read_number :: proc(c: ^Cursor) -> (Parsed_Number, Error) {
	cursor_skip_ws(c)
	n := len(c.src)
	if c.pos >= n {
		return Parsed_Number{}, make_error(c.src, n, .Eof, "unexpected end of input")
	}
	pn := parse_number(c.src, c.pos)
	if pn.err_code != .None {
		return Parsed_Number{}, make_error(c.src, c.pos, pn.err_code, "invalid JSON number")
	}
	end := pn.next_pos
	if end < n && !is_value_delim(c.src[end]) {
		return Parsed_Number{}, make_error(c.src, end, .Number, "invalid character after number")
	}
	c.pos = end
	return pn, Error{}
}

@(require_results)
cursor_read_i64 :: proc(c: ^Cursor) -> (i64, Error) {
	pn, err := cursor_read_number(c)
	if err.code != .None {
		return 0, err
	}
	if pn.kind == .Int {
		return pn.i_val, Error{}
	}
	return 0, make_error(c.src, c.pos, .Number, "JSON number is not a signed 64-bit integer")
}

@(require_results)
cursor_read_u64 :: proc(c: ^Cursor) -> (u64, Error) {
	pn, err := cursor_read_number(c)
	if err.code != .None {
		return 0, err
	}
	if pn.kind == .Uint {
		return pn.u_val, Error{}
	}
	if pn.kind == .Int && pn.i_val >= 0 {
		return u64(pn.i_val), Error{}
	}
	return 0, make_error(c.src, c.pos, .Number, "JSON number is not an unsigned 64-bit integer")
}

@(require_results)
cursor_read_f64 :: proc(c: ^Cursor) -> (f64, Error) {
	pn, err := cursor_read_number(c)
	if err.code != .None {
		return 0, err
	}
	if pn.kind == .Int {
		return f64(pn.i_val), Error{}
	}
	if pn.kind == .Uint {
		return f64(pn.u_val), Error{}
	}
	if pn.kind == .Float {
		return pn.f_val, Error{}
	}
	return 0, make_error(c.src, c.pos, .Number, "JSON number is not a float")
}

// read_string_token parses a JSON string whose opening quote is at c.pos.
// Unescaped strings borrow zero-copy from c.src. Escaped strings are decoded
// into scratch after clearing it and returned as a view into scratch.
@(private, require_results)
read_string_token :: proc(c: ^Cursor, scratch: ^[dynamic]u8) -> (s: string, escaped: bool, err: Error) {
	r := scan_string_fast(c.src, c.pos)
	if r.err_code != .None {
		return "", false, make_error(c.src, r.err_pos, r.err_code, "invalid JSON string")
	}
	if !r.has_escape {
		raw := c.src[r.start:r.end]
		c.pos = r.next_pos
		return transmute(string)raw, false, Error{}
	}
	if scratch == nil {
		return "", false, make_error(c.src, c.pos, .No_Mem, "string scratch is nil")
	}
	clear(scratch)
	_, out_end, next_pos, ec, ep := decode_escaped_string(c.src, c.pos, scratch)
	if ec != .None {
		return "", false, make_error(c.src, ep, ec, "invalid escape sequence")
	}
	buf := scratch^[:out_end]
	c.pos = next_pos
	return transmute(string)buf, true, Error{}
}

@(require_results)
cursor_read_string :: proc(c: ^Cursor, scratch: ^[dynamic]u8) -> (s: string, escaped: bool, err: Error) {
	cursor_skip_ws(c)
	n := len(c.src)
	if c.pos >= n {
		return "", false, make_error(c.src, n, .Eof, "unexpected end of input")
	}
	if c.src[c.pos] != '"' {
		return "", false, make_error(c.src, c.pos, .Syntax, "expected string")
	}
	return read_string_token(c, scratch)
}

@(require_results)
cursor_read_string_alloc :: proc(c: ^Cursor, alloc: runtime.Allocator, copy_unescaped := false) -> (string, Error) {
	cursor_skip_ws(c)
	n := len(c.src)
	if c.pos >= n {
		return "", make_error(c.src, n, .Eof, "unexpected end of input")
	}
	if c.src[c.pos] != '"' {
		return "", make_error(c.src, c.pos, .Syntax, "expected string")
	}
	start := c.pos
	r := scan_string_fast(c.src, start)
	if r.err_code != .None {
		return "", make_error(c.src, r.err_pos, r.err_code, "invalid JSON string")
	}
	if !r.has_escape {
		raw := transmute(string)c.src[r.start:r.end]
		if !copy_unescaped {
			c.pos = r.next_pos
			return raw, Error{}
		}
		owned, aerr := strings.clone(raw, alloc)
		if aerr != nil {
			return "", make_error(c.src, start, .No_Mem, "out of memory")
		}
		c.pos = r.next_pos
		return owned, Error{}
	}
	dyn := [dynamic]u8{}
	dyn.allocator = alloc
	defer delete(dyn)
	_, out_end, next_pos, ec, ep := decode_escaped_string(c.src, start, &dyn)
	if ec != .None {
		return "", make_error(c.src, ep, ec, "invalid escape sequence")
	}
	decoded := transmute(string)dyn[:out_end]
	owned, aerr := strings.clone(decoded, alloc)
	if aerr != nil {
		return "", make_error(c.src, start, .No_Mem, "out of memory")
	}
	c.pos = next_pos
	return owned, Error{}
}

@(require_results)
cursor_enter_array :: proc(c: ^Cursor) -> Error {
	cursor_skip_ws(c)
	n := len(c.src)
	if c.pos >= n {
		return make_error(c.src, n, .Eof, "unexpected end of input")
	}
	if c.src[c.pos] != '[' {
		return make_error(c.src, c.pos, .Syntax, "expected '['")
	}
	if c.depth >= cursor_max_depth(c) {
		return make_error(c.src, c.pos, .Depth, "maximum nesting depth exceeded")
	}
	c.depth += 1
	c.pos += 1
	return Error{}
}

@(require_results)
cursor_next_elem :: proc(c: ^Cursor, first: ^bool) -> (has_more: bool, err: Error) {
	n := len(c.src)
	if first^ {
		cursor_skip_ws(c)
		if c.pos >= n {
			return false, make_error(c.src, n, .Eof, "unexpected end of array")
		}
		ch := c.src[c.pos]
		if ch == ']' {
			c.pos += 1
			if c.depth > 0 {
				c.depth -= 1
			}
			first^ = false
			return false, Error{}
		}
		if ch == ',' || ch == '}' || ch == ':' {
			return false, make_error(c.src, c.pos, .Syntax, "unexpected character in array")
		}
		first^ = false
		return true, Error{}
	}
	cursor_skip_ws(c)
	if c.pos >= n {
		return false, make_error(c.src, n, .Eof, "unexpected end of array")
	}
	ch := c.src[c.pos]
	if ch == ']' {
		c.pos += 1
		if c.depth > 0 {
			c.depth -= 1
		}
		return false, Error{}
	}
	if ch != ',' {
		return false, make_error(c.src, c.pos, .Syntax, "expected ',' or ']' in array")
	}
	c.pos += 1
	cursor_skip_ws(c)
	if c.pos >= n {
		return false, make_error(c.src, n, .Eof, "unexpected end of array")
	}
	next := c.src[c.pos]
	if next == ']' {
		return false, make_error(c.src, c.pos, .Syntax, "trailing comma in array")
	}
	if next == ',' || next == '}' || next == ':' {
		return false, make_error(c.src, c.pos, .Syntax, "unexpected character in array")
	}
	return true, Error{}
}

@(require_results)
cursor_enter_object :: proc(c: ^Cursor) -> Error {
	cursor_skip_ws(c)
	n := len(c.src)
	if c.pos >= n {
		return make_error(c.src, n, .Eof, "unexpected end of input")
	}
	if c.src[c.pos] != '{' {
		return make_error(c.src, c.pos, .Syntax, "expected '{'")
	}
	if c.depth >= cursor_max_depth(c) {
		return make_error(c.src, c.pos, .Depth, "maximum nesting depth exceeded")
	}
	c.depth += 1
	c.pos += 1
	return Error{}
}

@(require_results)
cursor_next_field :: proc(c: ^Cursor, first: ^bool, key_scratch: ^[dynamic]u8) -> (key: string, has_more: bool, err: Error) {
	n := len(c.src)
	if first^ {
		cursor_skip_ws(c)
		if c.pos >= n {
			return "", false, make_error(c.src, n, .Eof, "unexpected end of object")
		}
		if c.src[c.pos] == '}' {
			c.pos += 1
			if c.depth > 0 {
				c.depth -= 1
			}
			return "", false, Error{}
		}
	} else {
		cursor_skip_ws(c)
		if c.pos >= n {
			return "", false, make_error(c.src, n, .Eof, "unexpected end of object")
		}
		ch := c.src[c.pos]
		if ch == '}' {
			c.pos += 1
			if c.depth > 0 {
				c.depth -= 1
			}
			return "", false, Error{}
		}
		if ch != ',' {
			return "", false, make_error(c.src, c.pos, .Syntax, "expected ',' or '}' in object")
		}
		c.pos += 1
		cursor_skip_ws(c)
		if c.pos >= n {
			return "", false, make_error(c.src, n, .Eof, "unexpected end of object")
		}
		if c.src[c.pos] == '}' {
			return "", false, make_error(c.src, c.pos, .Syntax, "trailing comma in object")
		}
	}
	if c.pos >= n {
		return "", false, make_error(c.src, n, .Eof, "unexpected end of object")
	}
	if c.src[c.pos] != '"' {
		return "", false, make_error(c.src, c.pos, .Syntax, "expected string field name")
	}
	key_out, _, kerr := read_string_token(c, key_scratch)
	if kerr.code != .None {
		return "", false, kerr
	}
	cursor_skip_ws(c)
	if c.pos >= n {
		return "", false, make_error(c.src, n, .Eof, "unexpected end of input")
	}
	if c.src[c.pos] != ':' {
		return "", false, make_error(c.src, c.pos, .Syntax, "expected ':' after field name")
	}
	c.pos += 1
	cursor_skip_ws(c)
	first^ = false
	return key_out, true, Error{}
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
		skip_err := cursor_skip(c)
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
		serr := cursor_skip(c)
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
