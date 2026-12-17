// Zero-copy SIMD RESP2/RESP3 parser into a flat arena-indexed node tape.
package redis

import "base:intrinsics"
import "base:runtime"
import "core:simd"

@(private)
Parse_Ctx :: struct {
	buf:   []u8,
	nodes: ^[dynamic]Node,
	lim:   Limits,
}

@(private, require_results)
_ascii_ieq :: proc "contextless" (s: []u8, lit: string) -> bool {
	if len(s) != len(lit) { return false }
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 'A' && c <= 'Z' { c += 'a' - 'A' }
		if c != lit[i] { return false }
	}
	return true
}

// _parse_i64 parses a fast inline decimal integer without allocation.
// Bounds: indices run i < n after the n == 0 check and s is an immutable slice.
@(private, require_results)
_parse_i64 :: #force_inline proc "contextless" (s: []u8) -> (v: i64, ok: bool) #no_bounds_check {
	n := len(s)
	if n == 0 { return 0, false }
	i := 0
	neg := false
	if s[0] == '-' {
		neg = true
		i = 1
	} else if s[0] == '+' {
		i = 1
	}
	if i >= n { return 0, false }
	limit := u64(max(i64))
	if neg { limit = u64(max(i64)) + 1 }
	mag: u64 = 0
	for ; i < n; i += 1 {
		d := u64(s[i] - '0')
		if d > 9 { return 0, false }
		if mag > (limit - d) / 10 { return 0, false }
		mag = mag * 10 + d
	}
	if neg {
		if mag == u64(max(i64)) + 1 { return min(i64), true }
		return -i64(mag), true
	}
	return i64(mag), true
}

@(private, require_results)
_valid_big_int :: proc "contextless" (s: []u8) -> bool {
	if len(s) == 0 { return false }
	i := 0
	if s[0] == '-' || s[0] == '+' { i = 1 }
	if i >= len(s) { return false }
	for ; i < len(s); i += 1 {
		if s[i] < '0' || s[i] > '9' { return false }
	}
	return true
}

@(private, require_results)
_scale_pow10 :: proc "contextless" (v: f64, scale: int) -> f64 {
	if v == 0 { return 0 }
	x := v
	s := scale
	if s > 400 {
		s = 400
	} else if s < -400 {
		s = -400
	}
	if s > 0 {
		for _ in 0 ..< s { x *= 10 }
		return x
	}
	for _ in 0 ..< -s { x /= 10 }
	return x
}

@(private, require_results)
_parse_f64 :: proc "contextless" (s: []u8) -> (v: f64, ok: bool) {
	n := len(s)
	if n == 0 { return 0, false }
	i := 0
	neg := false
	if s[i] == '-' {
		neg = true
		i += 1
	} else if s[i] == '+' {
		i += 1
	}
	if i >= n { return 0, false }
	rest := s[i:]
	if _ascii_ieq(rest, "inf") || _ascii_ieq(rest, "infinity") {
		bits := u64(0x7FF0000000000000)
		if neg { bits |= u64(0x8000000000000000) }
		return transmute(f64)bits, true
	}
	if _ascii_ieq(rest, "nan") { return transmute(f64)u64(0x7FF8000000000000), true }
	mag: f64 = 0
	digits := 0
	frac_digits := 0
	seen_dot := false
	for i < n {
		c := s[i]
		if c >= '0' && c <= '9' {
			digits += 1
			if seen_dot { frac_digits += 1 }
			mag = mag * 10 + f64(c - '0')
			i += 1
		} else if c == '.' && !seen_dot {
			seen_dot = true
			i += 1
		} else {
			break
		}
	}
	if digits == 0 { return 0, false }
	exp := 0
	if i < n && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		exp_neg := false
		if i < n && (s[i] == '+' || s[i] == '-') {
			exp_neg = s[i] == '-'
			i += 1
		}
		if i >= n { return 0, false }
		edigits := 0
		for i < n {
			c := s[i]
			if c < '0' || c > '9' { return 0, false }
			if exp < 100_000 { exp = exp * 10 + int(c - '0') }
			edigits += 1
			i += 1
		}
		if edigits == 0 { return 0, false }
		if exp_neg { exp = -exp }
	}
	if i != n { return 0, false }
	mag = _scale_pow10(mag, exp - frac_digits)
	if neg { mag = -mag }
	return mag, true
}

// Bounds: SIMD loads require the stated full vector inside buf; scalar reads
// stay below n; unaligned_load accepts any byte alignment; buf lives through call.
@(private, require_results)
_find_cr :: #force_inline proc "contextless" (buf: []u8, start: int) -> (cr: int, err: Error) #no_bounds_check {
	n := len(buf)
	pos := start
	if pos < 0 { pos = 0 }
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for pos + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(pos)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(simd.lanes_eq(v, simd.u8x32('\r')))
			if bits != 0 {
				idx := pos + int(intrinsics.count_trailing_zeros(bits))
				return _cr_line_end(buf, idx)
			}
			pos += 32
		}
		if pos + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(pos)))
			bits := transmute(u16)intrinsics.simd_extract_msbs(simd.lanes_eq(v, simd.u8x16('\r')))
			if bits != 0 {
				idx := pos + int(intrinsics.count_trailing_zeros(bits))
				return _cr_line_end(buf, idx)
			}
			pos += 16
		}
	}
	for pos < n {
		if buf[pos] == '\r' { return _cr_line_end(buf, pos) }
		pos += 1
	}
	return n, .Need_More
}

// Bounds: cr came from _find_cr so 0 <= cr < len(buf); cr + 1 checked before use.
@(private, require_results)
_cr_line_end :: #force_inline proc "contextless" (buf: []u8, cr: int) -> (int, Error) #no_bounds_check {
	if cr + 1 >= len(buf) { return cr, .Need_More }
	if buf[cr + 1] != '\n' { return cr, .Protocol_Error }
	return cr, .None
}

@(private, require_results)
_read_line :: #force_inline proc "contextless" (buf: []u8, start: int) -> (line: []u8, next: int, err: Error) {
	cr, ferr := _find_cr(buf, start)
	if ferr != .None { return nil, start, ferr }
	return buf[start:cr], cr + 2, .None
}

@(private, require_results)
_read_i64_line :: #force_inline proc "contextless" (buf: []u8, start: int) -> (v: i64, next: int, err: Error) {
	line, nxt, lerr := _read_line(buf, start)
	if lerr != .None { return 0, nxt, lerr }
	val, ok := _parse_i64(line)
	if !ok { return 0, nxt, .Protocol_Error }
	return val, nxt, .None
}

@(private, require_results)
_read_bulk :: #force_inline proc "contextless" (
	buf: []u8,
	start: int,
	kind: Value_Kind,
	allow_null: bool,
	lim: Limits,
) -> (node: Node, next: int, err: Error) {
	count, p, cerr := _read_i64_line(buf, start)
	if cerr != .None {
		return {}, start, cerr
	}
	if count == -1 {
		if allow_null {
			return Node{kind = .Nil}, p, .None
		}
		return {}, start, .Protocol_Error
	}
	if count < 0 {
		return {}, start, .Protocol_Error
	}
	if count > i64(lim.max_bulk_len) || count > i64(max(int)) {
		return {}, start, .Limit_Exceeded
	}
	n := int(count)
	if p > len(buf) || n > len(buf) - p || len(buf) - p - n < 2 {
		return {}, start, .Need_More
	}
	if buf[p + n] != '\r' || buf[p + n + 1] != '\n' {
		return {}, start, .Protocol_Error
	}
	return Node{kind = kind, str_val = transmute(string)buf[p:p + n]}, p + n + 2, .None
}

@(private, require_results)
_parse_aggregate :: proc(
	ctx: ^Parse_Ctx,
	start: int,
	slot: int,
	depth: int,
	tag: u8,
) -> (int, Error) {
	count, p, cerr := _read_i64_line(ctx.buf, start)
	if cerr != .None { return start, cerr }
	if count == -1 {
		if tag == '*' {
			ctx.nodes[slot] = Node{kind = .Nil}
			return p, .None
		}
		return start, .Protocol_Error
	}
	if count < 0 { return start, .Protocol_Error }
	kind: Value_Kind
	mult := 1
	switch tag {
	case '*':
		kind = .Array
	case '%':
		kind = .Map
		mult = 2
	case '~':
		kind = .Set
	case '|':
		kind = .Attribute
		mult = 2
	case '>':
		kind = .Push
	case:
		return start, .Protocol_Error
	}
	limit := ctx.lim.max_agg_len
	if mult == 2 { limit /= 2 }
	if count > i64(limit) { return start, .Limit_Exceeded }
	children := int(count) * mult
	child_start := len(ctx.nodes^)
	total := u64(child_start) + u64(children)
	if total > u64(ctx.lim.max_nodes) || total > u64(max(u32)) { return start, .Limit_Exceeded }
	if rerr := non_zero_resize(ctx.nodes, child_start + children); rerr != nil { return start, .Out_Of_Memory }
	for i in 0 ..< children {
		next, err := _parse_into(ctx, p, child_start + i, depth + 1)
		if err != .None { return start, err }
		p = next
	}
	ctx.nodes[slot] = Node{
		kind        = kind,
		child_start = u32(child_start),
		child_count = u32(children),
	}
	return p, .None
}

@(private, require_results)
_parse_misc :: proc(ctx: ^Parse_Ctx, pos, slot, start: int, tag: u8) -> (int, Error) {
	line, next, lerr := _read_line(ctx.buf, pos)
	if lerr != .None { return start, lerr }
	if tag == ',' {
		fv, ok := _parse_f64(line)
		if !ok { return start, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Double, float_val = fv}
	} else {
		if !_valid_big_int(line) { return start, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Big_Number, str_val = transmute(string)line}
	}
	return next, .None
}

@(private)
_parse_scalar :: #force_inline proc(ctx: ^Parse_Ctx, start, pos, slot: int, tag: u8) -> (int, Error) {
	buf := ctx.buf
	switch tag {
	case '+', '-':
		line, next, lerr := _read_line(buf, pos)
		if lerr != .None { return start, lerr }
		kind := Value_Kind.Simple_String if tag == '+' else .Simple_Error
		ctx.nodes[slot] = Node{kind = kind, str_val = transmute(string)line}
		return next, .None
	case ':':
		line, next, lerr := _read_line(buf, pos)
		if lerr != .None { return start, lerr }
		v, ok := _parse_i64(line)
		if !ok { return start, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Integer, int_val = v}
		return next, .None
	case '$', '!', '=':
		kind := Value_Kind.Bulk_String
		allow_null := true
		if tag == '!' {
			kind = .Bulk_Error
			allow_null = false
		} else if tag == '=' {
			kind = .Verbatim_String
			allow_null = false
		}
		node, next, err := _read_bulk(buf, pos, kind, allow_null, ctx.lim)
		if err != .None { return start, err }
		ctx.nodes[slot] = node
		return next, .None
	case '_':
		if pos >= len(buf) { return start, .Need_More }
		if buf[pos] != '\r' { return start, .Protocol_Error }
		if pos + 1 >= len(buf) { return start, .Need_More }
		if buf[pos + 1] != '\n' { return start, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Nil}
		return pos + 2, .None
	case '#':
		if pos >= len(buf) { return start, .Need_More }
		if buf[pos] != 't' && buf[pos] != 'f' { return start, .Protocol_Error }
		if pos + 2 >= len(buf) { return start, .Need_More }
		if buf[pos + 1] != '\r' || buf[pos + 2] != '\n' { return start, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Boolean, bool_val = buf[pos] == 't'}
		return pos + 3, .None
	case:
		return start, .Protocol_Error
	}
}

@(private, require_results)
_parse_into :: proc(ctx: ^Parse_Ctx, pos_in: int, slot: int, depth: int) -> (int, Error) {
	if depth > ctx.lim.max_depth { return pos_in, .Limit_Exceeded }
	buf := ctx.buf
	pos := pos_in
	if pos >= len(buf) { return pos, .Need_More }
	tag := buf[pos]
	start := pos
	pos += 1
	switch tag {
	case '+', '-', ':', '$', '!', '=', '_', '#':
		return _parse_scalar(ctx, start, pos, slot, tag)
	case '*', '%', '~', '|', '>':
		return _parse_aggregate(ctx, pos, slot, depth, tag)
	case ',', '(':
		return _parse_misc(ctx, pos, slot, start, tag)
	case:
		return start, .Protocol_Error
	}
}

@(private)
_parse_root :: #force_inline proc(ctx: ^Parse_Ctx, slot: int) -> (int, Error) {
	buf := ctx.buf
	if len(buf) == 0 { return 0, .Need_More }
	tag := buf[0]
	switch tag {
	case '+', '-':
		line, next, lerr := _read_line(buf, 1)
		if lerr != .None { return 0, lerr }
		kind := Value_Kind.Simple_String if tag == '+' else .Simple_Error
		ctx.nodes[slot] = Node{kind = kind, str_val = transmute(string)line}
		return next, .None
	case ':':
		line, next, lerr := _read_line(buf, 1)
		if lerr != .None { return 0, lerr }
		v, ok := _parse_i64(line)
		if !ok { return 0, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Integer, int_val = v}
		return next, .None
	case '$', '!', '=':
		kind := Value_Kind.Bulk_String
		allow_null := true
		if tag == '!' {
			kind = .Bulk_Error
			allow_null = false
		} else if tag == '=' {
			kind = .Verbatim_String
			allow_null = false
		}
		node, next, err := _read_bulk(buf, 1, kind, allow_null, ctx.lim)
		if err != .None { return 0, err }
		ctx.nodes[slot] = node
		return next, .None
	case '_':
		if 1 >= len(buf) { return 0, .Need_More }
		if buf[1] != '\r' { return 0, .Protocol_Error }
		if 2 >= len(buf) { return 0, .Need_More }
		if buf[2] != '\n' { return 0, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Nil}
		return 3, .None
	case '#':
		if 1 >= len(buf) { return 0, .Need_More }
		if buf[1] != 't' && buf[1] != 'f' { return 0, .Protocol_Error }
		if 3 >= len(buf) { return 0, .Need_More }
		if buf[2] != '\r' || buf[3] != '\n' { return 0, .Protocol_Error }
		ctx.nodes[slot] = Node{kind = .Boolean, bool_val = buf[1] == 't'}
		return 4, .None
	case '*', '%', '~', '|', '>':
		return _parse_aggregate(ctx, 1, slot, 0, tag)
	case ',', '(':
		return _parse_misc(ctx, 1, slot, 0, tag)
	case:
		return 0, .Protocol_Error
	}
}

// resp_parse parses one complete RESP2/RESP3 frame from buf into nodes_buf.
// On .Need_More the input is a partial frame; on success nodes_buf is the tape
// and all node strings borrow buf.
@(require_results)
resp_parse :: proc(
	buf: []u8,
	nodes_buf: ^[dynamic]Node,
	limits := Limits{},
) -> (reply: Reply, consumed: int, err: Error) {
	if nodes_buf == nil {
		return {}, 0, .Invalid_Argument
	}
	raw := (^runtime.Raw_Dynamic_Array)(nodes_buf)
	raw.len = 0
	if len(buf) == 0 {
		return {}, 0, .Need_More
	}
	if raw.cap < 1 {
		if rerr := non_zero_reserve(nodes_buf, 1); rerr != nil {
			return {}, 0, .Out_Of_Memory
		}
	}
	raw.len = 1
	ctx := Parse_Ctx{buf = buf, nodes = nodes_buf, lim = _limits_effective(limits)}
	pos, perr := _parse_root(&ctx, 0)
	if perr != .None {
		raw.len = 0
		return {}, 0, perr
	}
	reply = Reply{nodes = nodes_buf^[:], root = 0}
	return reply, pos, .None
}
