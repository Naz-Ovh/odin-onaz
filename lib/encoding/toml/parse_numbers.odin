// TOML integer and float parser (decimal, hex, octal, binary integers,
// strict underscore/leading-zero validation, and inf/nan/IEEE-754 floats).
package toml

import "core:math"
import "core:strconv"

@(private, require_results)
is_num_delim :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '#' || c == ',' || c == ']' || c == '}'
}

@(private, require_results)
is_radix_digit :: proc(c: u8, base: u64) -> (u64, bool) {
	switch base {
	case 16:
		if c >= '0' && c <= '9' {
			return u64(c - '0'), true
		}
		if c >= 'a' && c <= 'f' {
			return u64(c - 'a' + 10), true
		}
		if c >= 'A' && c <= 'F' {
			return u64(c - 'A' + 10), true
		}
	case 8:
		if c >= '0' && c <= '7' {
			return u64(c - '0'), true
		}
	case 2:
		if c == '0' || c == '1' {
			return u64(c - '0'), true
		}
	}
	return 0, false
}

@(private, require_results)
parse_radix_int :: proc(ps: ^Parser_State, tok: string, tok_start: int) -> (i64, Status) {
	base := u64(0)
	switch tok[1] {
	case 'x':
		base = 16
	case 'o':
		base = 8
	case 'b':
		base = 2
	case:
		return 0, ps_fail(ps, .Err_Syntax, tok_start, "invalid radix prefix")
	}
	digits := tok[2:]
	if len(digits) == 0 {
		return 0, ps_fail(ps, .Err_Syntax, tok_start, "empty radix integer")
	}
	val := u64(0)
	prev_us := true
	max_u := u64(max(i64))
	for i in 0 ..< len(digits) {
		c := digits[i]
		if c == '_' {
			if prev_us || i + 1 == len(digits) {
				return 0, ps_fail(ps, .Err_Syntax, tok_start + 2 + i, "invalid underscore in integer")
			}
			prev_us = true
			continue
		}
		d, ok := is_radix_digit(c, base)
		if !ok {
			return 0, ps_fail(ps, .Err_Syntax, tok_start + 2 + i, "invalid digit in radix integer")
		}
		prev_us = false
		if val > (max_u - d) / base {
			return 0, ps_fail(ps, .Err_Semantic, tok_start, "integer overflow")
		}
		val = val * base + d
	}
	return i64(val), .Ok
}

@(private, require_results)
scan_dec_digits :: proc(tok: string, start: int, allow_leading_zero: bool) -> (next: int, ok: bool) {
	if start >= len(tok) || !is_dec(tok[start]) {
		return start, false
	}
	i := start
	if !allow_leading_zero && tok[start] == '0' {
		if start + 1 < len(tok) && (is_dec(tok[start + 1]) || tok[start + 1] == '_') {
			return start + 1, false
		}
		return start + 1, true
	}
	prev_us := false
	for i < len(tok) {
		c := tok[i]
		if is_dec(c) {
			prev_us = false
			i += 1
		} else if c == '_' {
			if prev_us || i + 1 >= len(tok) || !is_dec(tok[i + 1]) {
				return i, false
			}
			prev_us = true
			i += 1
		} else {
			break
		}
	}
	return i, true
}

@(private, require_results)
finish_decimal_int :: proc(ps: ^Parser_State, digits: string, neg: bool, tok_start: int) -> (i64, Status) {
	limit := u64(9223372036854775808) if neg else u64(max(i64))
	val := u64(0)
	for i in 0 ..< len(digits) {
		c := digits[i]
		if c == '_' {
			continue
		}
		d := u64(c - '0')
		if val > (limit - d) / 10 {
			return 0, ps_fail(ps, .Err_Semantic, tok_start, "integer overflow")
		}
		val = val * 10 + d
	}
	if neg && val == u64(9223372036854775808) {
		return min(i64), .Ok
	}
	return -i64(val) if neg else i64(val), .Ok
}

@(private, require_results)
finish_float_token :: proc(ps: ^Parser_State, tok: string, tok_start: int) -> (f64, Status) {
	has_us := false
	for i in 0 ..< len(tok) {
		if tok[i] == '_' {
			has_us = true
			break
		}
	}
	clean := tok
	heap_buf: []u8
	defer if len(heap_buf) > 0 {
		delete(heap_buf, arena_backing(&ps.doc.arena))
	}
	stack_buf: [256]u8
	if has_us {
		dst: []u8
		if len(tok) <= len(stack_buf) {
			dst = stack_buf[:]
		} else {
			hb, herr := make([]u8, len(tok), arena_backing(&ps.doc.arena))
			if herr != nil {
				return 0, ps_fail(ps, .Err_Alloc, tok_start, "out of memory")
			}
			heap_buf = hb
			dst = heap_buf
		}
		w := 0
		for i in 0 ..< len(tok) {
			if tok[i] != '_' {
				dst[w] = tok[i]
				w += 1
			}
		}
		clean = string(dst[:w])
	}
	val, fok := strconv.parse_f64(clean)
	if !fok {
		return 0, ps_fail(ps, .Err_Syntax, tok_start, "invalid float literal")
	}
	return val, .Ok
}

@(private, require_results)
make_int_node :: proc(ps: ^Parser_State, iv: i64, start, end: int) -> (^Node, Status) {
	n, aok := dom_new_node(ps.doc, .Integer)
	if !aok {
		return nil, ps_fail(ps, .Err_Alloc, start, "out of memory")
	}
	n.src_off = u32(start)
	n.i = iv
	ps.pos = end
	return n, .Ok
}

@(private, require_results)
make_float_node :: proc(ps: ^Parser_State, fv: f64, start, end: int) -> (^Node, Status) {
	n, aok := dom_new_node(ps.doc, .Float)
	if !aok {
		return nil, ps_fail(ps, .Err_Alloc, start, "out of memory")
	}
	n.src_off = u32(start)
	n.f = fv
	ps.pos = end
	return n, .Ok
}

@(private, require_results)
parse_decimal_or_float :: proc(ps: ^Parser_State, tok: string, idx: int, neg: bool, start, end: int) -> (^Node, Status) {
	next, ok_int := scan_dec_digits(tok, idx, false)
	if !ok_int {
		return nil, ps_fail(ps, .Err_Syntax, start + idx, "invalid number")
	}
	if next == len(tok) {
		iv, ist := finish_decimal_int(ps, tok[idx:next], neg, start)
		if ist != .Ok {
			return nil, ist
		}
		return make_int_node(ps, iv, start, end)
	}

	is_float := false
	if tok[next] == '.' {
		is_float = true
		fnext, ok_frac := scan_dec_digits(tok, next + 1, true)
		if !ok_frac {
			return nil, ps_fail(ps, .Err_Syntax, start + next, "invalid fractional part in float")
		}
		next = fnext
	}
	if next < len(tok) && (tok[next] == 'e' || tok[next] == 'E') {
		is_float = true
		ep := next + 1
		if ep < len(tok) && (tok[ep] == '+' || tok[ep] == '-') {
			ep += 1
		}
		enext, ok_exp := scan_dec_digits(tok, ep, true)
		if !ok_exp {
			return nil, ps_fail(ps, .Err_Syntax, start + next, "invalid exponent in float")
		}
		next = enext
	}
	if !is_float || next != len(tok) {
		return nil, ps_fail(ps, .Err_Syntax, start + next, "invalid trailing character in number")
	}
	fv, fst := finish_float_token(ps, tok, start)
	if fst != .Ok {
		return nil, fst
	}
	return make_float_node(ps, fv, start, end)
}

@(private, require_results)
parse_number :: proc(ps: ^Parser_State) -> (^Node, Status) {
	start := ps.pos
	src := ps.src
	end := start
	for end < len(src) && !is_num_delim(src[end]) {
		end += 1
	}
	tok := src[start:end]
	if len(tok) == 0 {
		return nil, ps_fail(ps, .Err_Syntax, start, "expected number")
	}

	i := 0
	has_sign := tok[0] == '+' || tok[0] == '-'
	neg := tok[0] == '-'
	if has_sign {
		i = 1
		if i >= len(tok) {
			return nil, ps_fail(ps, .Err_Syntax, start, "stray sign")
		}
	}

	body := tok[i:]
	if body == "inf" {
		return make_float_node(ps, math.inf_f64(-1 if neg else 1), start, end)
	}
	if body == "nan" {
		return make_float_node(ps, -math.nan_f64() if neg else math.nan_f64(), start, end)
	}
	if !has_sign && len(tok) >= 3 && tok[0] == '0' && (tok[1] == 'x' || tok[1] == 'o' || tok[1] == 'b') {
		iv, rst := parse_radix_int(ps, tok, start)
		if rst != .Ok {
			return nil, rst
		}
		return make_int_node(ps, iv, start, end)
	}
	return parse_decimal_or_float(ps, tok, i, neg, start, end)
}
