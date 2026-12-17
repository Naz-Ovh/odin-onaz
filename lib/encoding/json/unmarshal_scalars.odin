// Scalar, enum, bit_set, and union decoding from Cursor for JSON unmarshaling.
package onaz_json
import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:reflect"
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
// scan_clean_ascii scans a JSON string starting at src[quote_pos] == '"' and
// succeeds only for a clean ASCII body (bytes 0x20..0x7f excluding quote and
// backslash) ending at a closing quote. Anything escaped, non-ASCII, control,
// unterminated, or malformed returns ok=false so the caller runs the full
// validating scanner and escape decoder.
// Bounds: every byte access is guarded by i < len(src); unaligned 8-byte loads
// only occur when i+8 <= len(src). Alignment: u64le loads accept any address.
// Lifetime: src is borrowed and immutable for the call.
// skip_ws_rare keeps the wide SIMD whitespace scanner out of hot decode loops;
// callers only invoke it after a direct whitespace byte test.
@(private, require_results) skip_ws_rare :: #force_no_inline proc(src: []u8, pos: int) -> int {
	return skip_ws(src, pos)
}
// Bounds: callers pass 0<=quote_pos<len(src); word loads need i+8<=len(src), tail guarded by i<len(src). Alignment: unaligned u64le loads. Lifetime: src is immutable for the call.
@(private, require_results) scan_clean_ascii :: #force_inline proc(src: []u8, quote_pos: int) -> (start, end, next: int, ok: bool) #no_bounds_check {
	n := len(src)
	i := quote_pos + 1
	ONES :: u64(0x0101_0101_0101_0101)
	HIGH :: u64(0x8080_8080_8080_8080)
	CTRL :: u64(0x2020_2020_2020_2020)
	QUOTE :: u64(0x2222_2222_2222_2222)
	SLASH :: u64(0x5c5c_5c5c_5c5c_5c5c)
	for i + 8 <= n {
		v := u64(intrinsics.unaligned_load((^u64le)(uintptr(raw_data(src)) + uintptr(i))))
		xq := v ~ QUOTE
		xs := v ~ SLASH
		flags := (v & HIGH) | ((v - CTRL) & ~v & HIGH) |
			((xq - ONES) & ~xq & HIGH) | ((xs - ONES) & ~xs & HIGH)
		if flags != 0 {
			off := int(intrinsics.count_trailing_zeros(flags)) >> 3
			c := src[i + off]
			if c == '"' { return quote_pos + 1, i + off, i + off + 1, true }
			return 0, 0, quote_pos, false
		}
		i += 8
	}
	for i < n {
		c := src[i]
		if c == '"' { return quote_pos + 1, i, i + 1, true }
		if c < 0x20 || c == '\\' || c >= 0x80 { return 0, 0, quote_pos, false }
		i += 1
	}
	return 0, 0, quote_pos, false
}
// Bounds: caller buffers are valid for n bytes; each branch writes/reads only within [0,n); n>32 uses mem_copy. Alignment: unaligned u64le/u32le/u16le load/store. Lifetime: both buffers live and non-overlapping for the call.
@(private) fast_copy_small :: #force_inline proc(dst, src: rawptr, n: int) #no_bounds_check {
	if n <= 0 { return }
	d := uintptr(dst)
	s := uintptr(src)
	if n <= 32 {
		if n >= 16 {
			intrinsics.unaligned_store((^u64le)(d), intrinsics.unaligned_load((^u64le)(s)))
			intrinsics.unaligned_store((^u64le)(d + 8), intrinsics.unaligned_load((^u64le)(s + 8)))
			intrinsics.unaligned_store((^u64le)(d + uintptr(n - 16)), intrinsics.unaligned_load((^u64le)(s + uintptr(n - 16))))
			intrinsics.unaligned_store((^u64le)(d + uintptr(n - 8)), intrinsics.unaligned_load((^u64le)(s + uintptr(n - 8))))
		} else if n >= 8 {
			intrinsics.unaligned_store((^u64le)(d), intrinsics.unaligned_load((^u64le)(s)))
			intrinsics.unaligned_store((^u64le)(d + uintptr(n - 8)), intrinsics.unaligned_load((^u64le)(s + uintptr(n - 8))))
		} else if n >= 4 {
			intrinsics.unaligned_store((^u32le)(d), intrinsics.unaligned_load((^u32le)(s)))
			intrinsics.unaligned_store((^u32le)(d + uintptr(n - 4)), intrinsics.unaligned_load((^u32le)(s + uintptr(n - 4))))
		} else if n >= 2 {
			intrinsics.unaligned_store((^u16le)(d), intrinsics.unaligned_load((^u16le)(s)))
			intrinsics.unaligned_store((^u16le)(d + uintptr(n - 2)), intrinsics.unaligned_load((^u16le)(s + uintptr(n - 2))))
		} else { (^u8)(dst)^ = (^u8)(src)^ }
		return
	}
	intrinsics.mem_copy(dst, src, n)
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
@(private, require_results) mar_enum_signed :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_Enum, size: int, swap: bool) -> Marshal_Error {
	iv: i64
	switch size {
	case 1: iv = i64((^i8)(data)^)
	case 2: iv = i64(i16(mar_load_u16(data, swap)))
	case 4: iv = i64(i32(mar_load_u32(data, swap)))
	case 8: iv = i64(mar_load_u64(data, swap))
	case: return .Unsupported_Type
	}
	if m.opts.use_enum_names {
		for ev, idx in info.values {
			if i64(ev) == iv { return mar_emit_string_slice(m, transmute([]u8)info.names[idx]) }
		}
	}
	if !emit_i64(&m.w, iv) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_enum_unsigned :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_Enum, size: int, swap: bool) -> Marshal_Error {
	uv: u64
	switch size {
	case 1: uv = u64((^u8)(data)^)
	case 2: uv = u64(mar_load_u16(data, swap))
	case 4: uv = u64(mar_load_u32(data, swap))
	case 8: uv = mar_load_u64(data, swap)
	case: return .Unsupported_Type
	}
	if m.opts.use_enum_names {
		for ev, idx in info.values {
			if u64(i64(ev)) == uv { return mar_emit_string_slice(m, transmute([]u8)info.names[idx]) }
		}
	}
	if !emit_u64(&m.w, uv) { return .Out_Of_Memory }
	return .None
}
@(private, require_results) mar_emit_enum :: proc(m: ^Marshal_Ctx, data: rawptr, info: ^runtime.Type_Info_Enum, size: int) -> Marshal_Error {
	base_ti := runtime.type_info_base(info.base)
	biti, is_int := base_ti.variant.(^runtime.Type_Info_Integer)
	if !is_int { return .Unsupported_Type }
	swap := mar_needs_swap(biti.endianness)
	if biti.signed { return mar_enum_signed(m, data, info, size, swap) }
	return mar_enum_unsigned(m, data, info, size, swap)
}
@(private, require_results) unmarshal_enum :: proc(
	u: ^Unmarshal_Ctx,
	dst: rawptr,
	eti: ^runtime.Type_Info_Enum,
	kind: Kind,
) -> Unmarshal_Error {
	bti := runtime.type_info_base(eti.base)
	biti, bok := bti.variant.(^runtime.Type_Info_Integer)
	if !bok { return fail(u, .Unsupported_Type, "unsupported enum backing type") }
	if kind == .String {
		start := u.c.pos
		s, _, serr := cursor_read_string(&u.c, &u.value_scratch)
		if serr.code != .None { return cursor_fail(u, serr) }
		for name, i in eti.names {
			if name == s {
				ev := i64(eti.values[i])
				ik := write_integer_checked(dst, biti, bti.size, ev, 0, false)
				if ik != .None { return fail_at(u, start, ik, "enum value out of range") }
				return {}
			}
		}
		return fail_at(u, start, .Type_Mismatch, "invalid enum value")
	}
	if kind == .Float { return decode_integer_token(u, biti, bti.size, dst) }
	return fail(u, .Type_Mismatch, "expected enum name or integer")
}
@(private, require_results) unmarshal_scalar :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	ti: ^runtime.Type_Info,
	kind: Kind,
) -> Unmarshal_Error {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_String:
		if v.encoding != .UTF_8 { return fail(u, .Unsupported_Type, "only UTF-8 strings are supported") }
		if kind != .String { return fail(u, .Type_Mismatch, "expected JSON string") }
		return decode_string_token(u, dst.data, v.is_cstring)
	case ^runtime.Type_Info_Boolean:
		if kind != .Bool { return fail(u, .Type_Mismatch, "expected JSON boolean") }
		b, berr := cursor_read_bool(&u.c)
		if berr.code != .None { return cursor_fail(u, berr) }
		(^bool)(dst.data)^ = b
		return {}
	case ^runtime.Type_Info_Integer:
		if kind != .Float { return fail(u, .Type_Mismatch, "expected JSON integer") }
		return decode_integer_token(u, v, ti.size, dst.data)
	case ^runtime.Type_Info_Float:
		if kind != .Float { return fail(u, .Type_Mismatch, "expected JSON number") }
		fv, ferr := cursor_read_f64(&u.c)
		if ferr.code != .None { return cursor_fail(u, ferr) }
		switch ti.size {
		case 2: (^f16)(dst.data)^ = f16(fv)
		case 4: (^f32)(dst.data)^ = f32(fv)
		case 8: (^f64)(dst.data)^ = fv
		case:
			return fail(u, .Unsupported_Type, "unsupported float size")
		}
		if endian_needs_swap(v.endianness) { reverse_bytes_in_place(dst.data, ti.size) }
		return {}
	case ^runtime.Type_Info_Enum: return unmarshal_enum(u, dst.data, v, kind)
	}
	return fail(u, .Unsupported_Type, "unsupported target type")
}
@(private, require_results) decode_bit_set_element :: proc(
	u: ^Unmarshal_Ctx,
	bti: ^runtime.Type_Info_Bit_Set,
	eti: ^runtime.Type_Info_Enum,
	is_enum: bool,
) -> (v: i64, err: Unmarshal_Error) {
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None { return 0, cursor_fail(u, kerr) }
	if kind == .String {
		if !is_enum || eti == nil { return 0, fail(u, .Type_Mismatch, "expected integer for bit_set") }
		s, _, serr := cursor_read_string(&u.c, &u.value_scratch)
		if serr.code != .None { return 0, cursor_fail(u, serr) }
		for name, i in eti.names {
			if name == s {
				return i64(eti.values[i]), {}
			}
		}
		return 0, fail(u, .Type_Mismatch, "invalid enum member in bit_set")
	}
	if kind != .Float { return 0, fail(u, .Type_Mismatch, "expected integer or enum string in bit_set") }
	pn, start, ierr := read_integer_number(u)
	if ierr.kind != .None { return 0, ierr }
	if pn.kind == .Uint {
		if pn.u_val > u64(max(i64)) { return 0, fail_at(u, start, .Integer_Overflow, "bit_set element out of range") }
		return i64(pn.u_val), {}
	}
	return pn.i_val, {}
}
@(private, require_results) unmarshal_bit_set :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	bti: ^runtime.Type_Info_Bit_Set,
	size: int,
) -> Unmarshal_Error {
	enter_err := cursor_enter_array(&u.c)
	if enter_err.code != .None { return cursor_fail(u, enter_err) }
	eti: ^runtime.Type_Info_Enum = nil
	is_enum := false
	if bti.elem != nil {
		elem_ti := runtime.type_info_base(bti.elem)
		if e, ok := elem_ti.variant.(^runtime.Type_Info_Enum); ok {
			eti = e
			is_enum = true
		}
	}
	bits := u128(0)
	first := true
	idx := 0
	for {
		more, nerr := cursor_next_elem(&u.c, &first)
		if nerr.code != .None { return cursor_fail(u, nerr) }
		if !more { break }
		codec.path_push_index(&u.path, idx)
		v, derr := decode_bit_set_element(u, bti, eti, is_enum)
		if derr.kind == .None {
			if v < bti.lower || v > bti.upper {
				derr = fail(u, .Integer_Overflow, "bit_set element out of range")
			} else if u128(v - bti.lower) >= 128 {
				derr = fail(u, .Integer_Overflow, "bit_set element out of range")
			}
		}
		codec.path_pop(&u.path)
		if derr.kind != .None { return derr }
		bits |= u128(1) << u128(v - bti.lower)
		idx += 1
	}
	switch size {
	case 0:
	case 1: (^u8)(dst.data)^ = u8(bits)
	case 2: (^u16)(dst.data)^ = u16(bits)
	case 4: (^u32)(dst.data)^ = u32(bits)
	case 8: (^u64)(dst.data)^ = u64(bits)
	case 16: (^u128)(dst.data)^ = bits
	case:
		return fail(u, .Unsupported_Type, "unsupported bit_set backing size")
	}
	return {}
}
@(private, require_results) score_union_variant :: proc(
	u: ^Unmarshal_Ctx,
	kind: Kind,
	num_is_float: bool,
	var_ti: ^runtime.Type_Info,
) -> int {
	base := runtime.type_info_base(var_ti)
	switch kind {
	case .Bool:
		_, ok := base.variant.(^runtime.Type_Info_Boolean)
		return 100 if ok else -1
	case .String:
		if s, ok := base.variant.(^runtime.Type_Info_String); ok { return 100 if s.encoding == .UTF_8 else -1 }
		if _, ok := base.variant.(^runtime.Type_Info_Enum); ok { return 90 }
		return -1
	case .Int, .Uint, .Float:
		if kind == .Float && num_is_float {
			_, ok := base.variant.(^runtime.Type_Info_Float)
			return 100 if ok else -1
		}
		if _, ok := base.variant.(^runtime.Type_Info_Integer); ok { return 100 }
		if _, ok := base.variant.(^runtime.Type_Info_Enum); ok { return 90 }
		if _, ok := base.variant.(^runtime.Type_Info_Float); ok { return 50 }
		return -1
	case .Array:
		#partial switch _ in base.variant {
		case ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array,
			^runtime.Type_Info_Array, ^runtime.Type_Info_Bit_Set:
			return 100
		}
		return -1
	case .Object:
		if _, ok := base.variant.(^runtime.Type_Info_Struct); ok {
			fields := cached_unmarshal_fields(u, var_ti.id)
			look := u.c
			hits := 0
			if cursor_enter_object(&look).code == .None {
				first := true
				for {
					key, more, ferr := cursor_next_field(&look, &first, &u.key_scratch)
					if ferr.code != .None || !more { break }
					for f in fields {
						if f.name == key {
							hits += 1
							break
						}
					}
					if cursor_skip(&look).code != .None { break }
				}
			}
			return 100 + hits
		}
		if _, ok := base.variant.(^runtime.Type_Info_Map); ok { return 50 }
		return -1
	case .Null: return -1
	}
	return -1
}
@(private, require_results) cursor_number_is_float_literal :: proc(c: ^Cursor) -> bool {
	i := c.pos
	n := len(c.src)
	if i < n && (c.src[i] == '-' || c.src[i] == '+') { i += 1 }
	for i < n {
		ch := c.src[i]
		if ch == '.' || ch == 'e' || ch == 'E' { return true }
		if is_value_delim(ch) { break }
		i += 1
	}
	return false
}
@(private, require_results) unmarshal_union :: proc(
	u: ^Unmarshal_Ctx,
	dst: any,
	uv: ^runtime.Type_Info_Union,
) -> Unmarshal_Error {
	if len(uv.variants) == 0 { return fail(u, .Unsupported_Type, "empty union has no variants") }
	if len(uv.variants) == 1 && !uv.no_nil {
		inner := uv.variants[0]
		mem.zero(dst.data, uv.size)
		if err := unmarshal_value(u, any{dst.data, inner.id}); err.kind != .None { return err }
		reflect.set_union_variant_type_info(dst, inner)
		return {}
	}
	kind, kerr := cursor_peek_kind(&u.c)
	if kerr.code != .None { return cursor_fail(u, kerr) }
	num_is_float := kind == .Float && cursor_number_is_float_literal(&u.c)
	best_score := -1
	best_ti: ^runtime.Type_Info = nil
	for vti in uv.variants {
		sc := score_union_variant(u, kind, num_is_float, vti)
		if sc > best_score {
			best_score = sc
			best_ti = vti
		}
	}
	if best_ti == nil || best_score < 0 { return fail(u, .Type_Mismatch, "no matching union variant for JSON value") }
	mem.zero(dst.data, uv.size)
	if err := unmarshal_value(u, any{dst.data, best_ti.id}); err.kind != .None { return err }
	reflect.set_union_variant_type_info(dst, best_ti)
	return {}
}
