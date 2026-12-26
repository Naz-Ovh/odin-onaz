// Scalar decoding from Cursor for JSON unmarshaling.
package njson
import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "onaz:encoding/codec"
@(private, require_results) endian_needs_swap :: proc(e: runtime.Platform_Endianness) -> bool {
	switch e {
	case .Platform: return false
	case .Little: return ODIN_ENDIAN != .Little
	case .Big: return ODIN_ENDIAN != .Big
	}
	return false
}
@(private) reverse_bytes_in_place :: proc(p: rawptr, n: int) {
	bytes := ([^]u8)(p)
	i := 0
	j := n - 1
	for i < j {
		tmp := bytes[i]
		bytes[i] = bytes[j]
		bytes[j] = tmp
		i += 1
		j -= 1
	}
}
@(private, require_results) write_integer_checked :: proc(
	dst: rawptr,
	iti: ^runtime.Type_Info_Integer,
	size: int,
	val: i64,
	uval: u64,
	is_unsigned: bool,
) -> Unmarshal_Error_Kind {
	ik := codec.write_int_checked(dst, iti, size, val, uval, is_unsigned)
	if ik == .None && endian_needs_swap(iti.endianness) { reverse_bytes_in_place(dst, size) }
	return ik
}
@(private, require_results) is_plain_integer_text :: proc(raw: []u8) -> bool {
	for b in raw {
		if b == '.' || b == 'e' || b == 'E' { return false }
	}
	return true
}
@(private, require_results) read_integer_number :: proc(u: ^Unmarshal_Ctx) -> (pn: Parsed_Number, start: int, err: Unmarshal_Error) {
	start = u.c.pos
	raw_pn, nerr := cursor_read_number(&u.c)
	if nerr.code != .None {
		return Parsed_Number{}, start, cursor_fail(u, nerr)
	}
	if raw_pn.kind == .Float {
		if is_plain_integer_text(u.c.src[start:u.c.pos]) {
			return Parsed_Number{}, start, fail_at(u, start, .Integer_Overflow, "integer value overflows 64-bit range")
		}
		return Parsed_Number{}, start, fail_at(u, start, .Type_Mismatch, "expected integer, got floating-point number")
	}
	return raw_pn, start, {}
}
@(private, require_results) decode_wide_integer_text :: proc(
	u: ^Unmarshal_Ctx,
	raw: string,
	iti: ^runtime.Type_Info_Integer,
	dst: rawptr,
	start: int,
) -> Unmarshal_Error {
	i := 0
	neg := false
	if i < len(raw) && raw[i] == '-' {
		neg = true
		i += 1
	}
	if i >= len(raw) { return fail_at(u, start, .Type_Mismatch, "expected integer") }
	acc := u128(0)
	for j in i ..< len(raw) {
		c := raw[j]
		if c < '0' || c > '9' { return fail_at(u, start, .Type_Mismatch, "expected integer") }
		d := u128(c - '0')
		if acc > (max(u128) - d) / 10 { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
		acc = acc * 10 + d
	}
	if iti.signed {
		limit := u128(1) << 127
		if neg {
			if acc > limit { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
		} else if acc >= limit {
			return fail_at(u, start, .Integer_Overflow, "integer value out of target range")
		}
	} else if neg && acc != 0 {
		return fail_at(u, start, .Integer_Overflow, "integer value out of target range")
	}
	bits := acc
	if neg { bits = 0 - acc }
	(^u128)(dst)^ = bits
	if endian_needs_swap(iti.endianness) { reverse_bytes_in_place(dst, 16) }
	return {}
}
@(private, require_results) decode_integer_token :: proc(
	u: ^Unmarshal_Ctx,
	iti: ^runtime.Type_Info_Integer,
	size: int,
	dst: rawptr,
) -> Unmarshal_Error {
	start := u.c.pos
	pn, nerr := cursor_read_number(&u.c)
	if nerr.code != .None { return cursor_fail(u, nerr) }
	if pn.kind == .Float {
		raw := u.c.src[start:u.c.pos]
		if !is_plain_integer_text(raw) { return fail_at(u, start, .Type_Mismatch, "expected integer, got floating-point number") }
		if size == 16 { return decode_wide_integer_text(u, string(raw), iti, dst, start) }
		return fail_at(u, start, .Integer_Overflow, "integer value overflows 64-bit range")
	}
	if size == 16 && pn.kind == .Uint {
		(^u128)(dst)^ = u128(pn.u_val)
		if endian_needs_swap(iti.endianness) { reverse_bytes_in_place(dst, 16) }
		return {}
	}
	ik: Unmarshal_Error_Kind
	if iti.signed {
		if pn.kind == .Uint { return fail_at(u, start, .Integer_Overflow, "integer value out of signed target range") }
		ik = write_integer_checked(dst, iti, size, pn.i_val, 0, false)
	} else if pn.kind == .Uint {
		ik = write_integer_checked(dst, iti, size, 0, pn.u_val, true)
	} else { ik = write_integer_checked(dst, iti, size, pn.i_val, 0, false) }
	if ik != .None { return fail_at(u, start, ik, "integer value out of target range") }
	return {}
}
@(private, require_results) decode_string_token :: proc(u: ^Unmarshal_Ctx, dst: rawptr, is_cstring: bool) -> Unmarshal_Error {
	start := u.c.pos
	s, _, serr := cursor_read_string(&u.c, &u.value_scratch)
	if serr.code != .None { return cursor_fail(u, serr) }
	if is_cstring {
		cs, cerr := strings.clone_to_cstring(s, u.alloc)
		if cerr != nil { return fail_at(u, start, .Out_Of_Memory, "out of memory cloning cstring") }
		(^cstring)(dst)^ = cs
		return {}
	}
	owned, aerr := strings.clone(s, u.alloc)
	if aerr != nil { return fail_at(u, start, .Out_Of_Memory, "out of memory cloning string") }
	(^string)(dst)^ = owned
	return {}
}
// scan_plain_int scans a canonical decimal JSON integer ("-"? digits, no
// leading zero unless "0", at most 19 digits) ending at EOF or a JSON value
// delimiter. ok is false for anything unusual so callers fall back to the
// full number parser. Bounds: all src[i] reads are guarded by i < len(src).
@(private, require_results) scan_plain_int :: #force_inline proc(src: []u8, pos: int) -> (mag: u64, neg: bool, end: int, ok: bool) {
	n := len(src)
	if pos < 0 || pos >= n { return 0, false, pos, false }
	i := pos
	c := src[i]
	if c == '-' {
		neg = true
		i += 1
		if i >= n { return 0, false, pos, false }
		c = src[i]
	}
	if !is_digit(c) { return 0, false, pos, false }
	if c == '0' {
		i += 1
		if i < n && is_digit(src[i]) { return 0, false, pos, false }
	} else {
		acc := u64(0)
		count := 0
		for i < n {
			d := src[i]
			if !is_digit(d) { break }
			if count >= 19 { return 0, false, pos, false }
			acc = acc * 10 + u64(d - '0')
			count += 1
			i += 1
		}
		mag = acc
	}
	if i < n && !is_value_delim(src[i]) { return 0, false, pos, false }
	return mag, neg, i, true
}
// skip_ws_rare keeps the wide SIMD whitespace scanner out of hot decode loops;
// callers only invoke it after a direct whitespace byte test.
@(private, require_results) skip_ws_rare :: #force_no_inline proc(src: []u8, pos: int) -> int {
	return skip_ws(src, pos)
}
@(private, require_results) unmarshal_fast_string :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	src := u.c.src
	if pos >= 0 && pos < len(src) && src[pos] == '"' {
		start, end, next, ok := scan_clean_ascii(src, pos)
		if ok {
			slen := end - start
			if slen == 0 {
				(^string)(dst)^ = ""
				u.c.pos = next
				return true
			}
			alloc := u.alloc
			if alloc.procedure == nil { return false }
			buf, aerr := alloc.procedure(alloc.data, .Alloc_Non_Zeroed, slen, 1, nil, 0)
			if aerr != nil { return false }
			fast_copy_small(raw_data(buf), rawptr(uintptr(raw_data(src)) + uintptr(start)), slen)
			u.c.pos = next
			(^string)(dst)^ = transmute(string)buf
			return true
		}
	}
	return false
}
@(private, require_results) unmarshal_fast_string_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .String)
	if err.kind != .None || is_null { return err }
	return decode_string_token(u, dst, false)
}
@(private, require_results) unmarshal_fast_bool :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	src := u.c.src
	n := len(src)
	if pos >= 0 && pos < n {
		c := src[pos]
		if c == 't' && pos + 4 <= n {
			base := uintptr(raw_data(src)) + uintptr(pos)
			v := u32(intrinsics.unaligned_load((^u32le)(base)))
			if v == LIT_TRUE_LE && (pos + 4 == n || is_value_delim(src[pos + 4])) {
				(^bool)(dst)^ = true
				u.c.pos = pos + 4
				return true
			}
		} else if c == 'f' && pos + 5 <= n {
			base := uintptr(raw_data(src)) + uintptr(pos + 1)
			v := u32(intrinsics.unaligned_load((^u32le)(base)))
			if v == LIT_ALSE_LE && (pos + 5 == n || is_value_delim(src[pos + 5])) {
				(^bool)(dst)^ = false
				u.c.pos = pos + 5
				return true
			}
		}
	}
	return false
}
@(private, require_results) unmarshal_fast_bool_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Bool)
	if err.kind != .None || is_null { return err }
	b, berr := cursor_read_bool(&u.c)
	if berr.code != .None { return cursor_fail(u, berr) }
	(^bool)(dst)^ = b
	return {}
}
// scan_simple_f64 accepts ordinary decimal literals with at most 19 integer
// digits or a fractional part whose exact mantissa is below 2^53 and at most
// 22 fraction digits; the quotient of exact f64 operands matches the full
// parser's correctly-rounded fast path. Anything else (exponents, long
// fractions, malformed syntax, overflow) returns ok=false for parse_number.
@(private, require_results) scan_simple_f64 :: #force_inline proc(src: []u8, pos: int) -> (val: f64, end: int, ok: bool) {
	n := len(src)
	if pos < 0 || pos >= n { return 0, pos, false }
	i := pos
	neg := false
	if src[i] == '-' {
		neg = true
		i += 1
		if i >= n { return 0, pos, false }
	}
	c := src[i]
	if !is_digit(c) { return 0, pos, false }
	if c == '0' && i + 1 < n && is_digit(src[i + 1]) { return 0, pos, false }
	MAX_EXACT :: u64(1) << 53
	acc := u64(0)
	digits := 0
	for i < n {
		d := src[i]
		if !is_digit(d) { break }
		if digits >= 19 { return 0, pos, false }
		acc = acc * 10 + u64(d - '0')
		digits += 1
		i += 1
	}
	frac := 0
	if i < n && src[i] == '.' {
		i += 1
		if i >= n || !is_digit(src[i]) { return 0, pos, false }
		for i < n {
			d := src[i]
			if !is_digit(d) { break }
			if frac >= 19 || acc >= MAX_EXACT { return 0, pos, false }
			acc = acc * 10 + u64(d - '0')
			frac += 1
			i += 1
		}
		if acc >= MAX_EXACT || frac > 22 { return 0, pos, false }
		val = f64(acc) / F64_POW10_TABLE[frac]
		if neg { val = -val }
		return val, i, true
	}
	val = f64(acc)
	if neg { val = -val }
	return val, i, true
}
@(private, require_results) unmarshal_fast_f64 :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	src := u.c.src
	n := len(src)
	if pos >= 0 && pos < n {
		c := src[pos]
		if c == '-' || is_digit(c) {
			fv, end, ok := scan_simple_f64(src, pos)
			if ok && (end == n || is_value_delim(src[end])) {
				(^f64)(dst)^ = fv
				u.c.pos = end
				return true
			}
		}
	}
	return false
}
@(private, require_results) unmarshal_fast_f64_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null { return err }
	fv, ferr := cursor_read_f64(&u.c)
	if ferr.code != .None { return cursor_fail(u, ferr) }
	(^f64)(dst)^ = fv
	return {}
}
@(private, require_results) unmarshal_fast_i64 :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	mag, neg, end, ok := scan_plain_int(u.c.src, pos)
	if ok {
		if neg {
			if mag <= u64(1) << 63 {
				(^i64)(dst)^ = min(i64) if mag == u64(1) << 63 else -i64(mag)
				u.c.pos = end
				return true
			}
		} else if mag <= u64(max(i64)) {
			(^i64)(dst)^ = i64(mag)
			u.c.pos = end
			return true
		}
	}
	return false
}
@(private, require_results) unmarshal_fast_i64_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null { return err }
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None { return rerr }
	if pn.kind == .Uint { return fail_at(u, start, .Integer_Overflow, "integer value out of signed target range") }
	(^i64)(dst)^ = pn.i_val
	return {}
}
@(private, require_results) unmarshal_fast_int :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	mag, neg, end, ok := scan_plain_int(u.c.src, pos)
	if ok && !neg && mag <= u64(max(int)) {
		(^int)(dst)^ = int(mag)
		u.c.pos = end
		return true
	}
	if ok && neg && mag <= u64(max(int)) + 1 {
		(^int)(dst)^ = min(int) if mag == u64(max(int)) + 1 else -int(mag)
		u.c.pos = end
		return true
	}
	return false
}
@(private, require_results) unmarshal_fast_int_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null { return err }
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None { return rerr }
	if pn.kind == .Uint { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
	if pn.i_val < i64(min(int)) || pn.i_val > i64(max(int)) { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
	(^int)(dst)^ = int(pn.i_val)
	return {}
}
@(private, require_results) unmarshal_fast_u16 :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	mag, neg, end, ok := scan_plain_int(u.c.src, pos)
	if ok && (!neg || mag == 0) && mag <= u64(max(u16)) {
		(^u16)(dst)^ = u16(mag)
		u.c.pos = end
		return true
	}
	return false
}
@(private, require_results) unmarshal_fast_u16_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null { return err }
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None { return rerr }
	if pn.kind == .Uint {
		if pn.u_val > u64(max(u16)) { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
		(^u16)(dst)^ = u16(pn.u_val)
		return {}
	}
	if pn.i_val < 0 || pn.i_val > i64(max(u16)) { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
	(^u16)(dst)^ = u16(pn.i_val)
	return {}
}
@(private, require_results) unmarshal_fast_u32 :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	mag, neg, end, ok := scan_plain_int(u.c.src, pos)
	if ok && (!neg || mag == 0) && mag <= u64(max(u32)) {
		(^u32)(dst)^ = u32(mag)
		u.c.pos = end
		return true
	}
	return false
}
@(private, require_results) unmarshal_fast_u32_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null { return err }
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None { return rerr }
	if pn.kind == .Uint {
		if pn.u_val > u64(max(u32)) { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
		(^u32)(dst)^ = u32(pn.u_val)
		return {}
	}
	if pn.i_val < 0 || pn.i_val > i64(max(u32)) { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
	(^u32)(dst)^ = u32(pn.i_val)
	return {}
}
@(private, require_results) unmarshal_fast_u64 :: #force_inline proc(u: ^Unmarshal_Ctx, dst: rawptr) -> bool {
	pos := u.c.pos
	mag, neg, end, ok := scan_plain_int(u.c.src, pos)
	if ok && (!neg || mag == 0) {
		(^u64)(dst)^ = mag
		u.c.pos = end
		return true
	}
	return false
}
@(private, require_results) unmarshal_fast_u64_slow :: proc(u: ^Unmarshal_Ctx, dst: rawptr) -> Unmarshal_Error {
	is_null, err := fast_check_kind(u, .Float)
	if err.kind != .None || is_null { return err }
	pn, start, rerr := read_integer_number(u)
	if rerr.kind != .None { return rerr }
	if pn.kind == .Uint {
		(^u64)(dst)^ = pn.u_val
		return {}
	}
	if pn.i_val < 0 { return fail_at(u, start, .Integer_Overflow, "integer value out of target range") }
	(^u64)(dst)^ = u64(pn.i_val)
	return {}
}
