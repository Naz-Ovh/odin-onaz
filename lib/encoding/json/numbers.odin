// Fast strict RFC 8259 number parsing (Eisel-Lemire) and formatting (Schubfach), WASM-safe.
package onaz_json
import "base:intrinsics"
import "core:math/bits"
import "core:strconv"
@(private)
Parsed_Number :: struct { kind:     Kind, i_val:    i64, u_val:    u64, f_val:    f64, next_pos: int, err_code: Error_Code, }
@(private)
Number_Scan :: struct { next_pos:     int, int_val:      u64, exp10:        int, mantissa:     u64, int_overflow: bool, has_frac:     bool, has_exp:      bool, neg:          bool, trunc:        bool, valid:        bool, }
@(private, require_results)
// Bounds: caller guarantees i+8<=len(src); Alignment: unaligned u64le load; Lifetime: src immutable for call.
swar_read_8 :: #force_inline proc "contextless" (src: []u8, i: int) -> (u64, bool) #no_bounds_check {
	v := u64(intrinsics.unaligned_load((^u64le)(&src[i])))
	if (((v + 0x4646_4646_4646_4646) | (v - 0x3030_3030_3030_3030)) & 0x8080_8080_8080_8080) != 0 { return 0, false }
	MASK :: 0x0000_00ff_0000_00ff
	MUL1 :: 0x000f_4240_0000_0064
	MUL2 :: 0x0000_2710_0000_0001
	d := v - 0x3030_3030_3030_3030
	d = d*10 + d>>8
	return u64(u32(((d & MASK)*MUL1 + ((d >> 16) & MASK)*MUL2) >> 32)), true
}
@(private, require_results)
read_significant_digits :: proc(src: []u8, start, end, int_digits, literal_exp: int) -> (mantissa: u64, exp: int, trunc: bool) {
	exp = literal_exp
	int_left := int_digits
	nd := 0
	i := start
	for i < end && nd < 19 {
		c := src[i]
		i += 1
		if !is_digit(c) { continue }
		if int_left > 0 {
			int_left -= 1
		} else { exp -= 1 }
		if mantissa == 0 && c == '0' { continue }
		mantissa = mantissa*10 + u64(c - '0')
		nd += 1
	}
	exp += int_left
	return mantissa, exp, i < end
}
@(private, require_results)
scan_fraction :: proc(src: []u8, start: int, mantissa: ^u64) -> (int, int, bool) {
	n := len(src)
	i := start + 1
	frac_start := i
	for i < n {
		if i + 8 <= n {
			chunk, ok := swar_read_8(src, i)
			if ok {
				mantissa^ = mantissa^*100_000_000 + chunk
				i += 8
				continue
			}
		}
		if !is_digit(src[i]) { break }
		mantissa^ = mantissa^*10 + u64(src[i] - '0')
		i += 1
	}
	count := i - frac_start
	return i, count, count > 0
}
@(private, require_results)
scan_exponent :: proc(src: []u8, start: int) -> (int, int, bool) {
	n := len(src)
	i := start + 1
	exp_neg := false
	if i < n && (src[i] == '+' || src[i] == '-') {
		exp_neg = src[i] == '-'
		i += 1
	}
	if i >= n || !is_digit(src[i]) { return i, 0, false }
	x := 0
	for i < n && is_digit(src[i]) {
		if x < 1_000_000 {
			x = x*10 + int(src[i] - '0')
		} else { x = 1_000_000 }
		i += 1
	}
	return i, -x if exp_neg else x, true
}
@(private, require_results)
scan_number :: proc(src: []u8, pos: int) -> Number_Scan {
	res: Number_Scan
	n := len(src)
	if pos < 0 || pos >= n { return res }
	i := pos
	if src[i] == '-' {
		res.neg = true
		i += 1
		if i >= n { return res }
	}
	if !is_digit(src[i]) { return res }
	if src[i] == '0' && i + 1 < n && is_digit(src[i + 1]) { return res }
	int_start := i
	for i < n {
		if i + 8 <= n {
			chunk, ok := swar_read_8(src, i)
			if ok {
				res.mantissa = res.mantissa*100_000_000 + chunk
				if !res.int_overflow {
					if res.int_val > (max(u64) - chunk)/100_000_000 {
						res.int_overflow = true
					} else { res.int_val = res.int_val*100_000_000 + chunk }
				}
				i += 8
				continue
			}
		}
		if !is_digit(src[i]) { break }
		d := u64(src[i] - '0')
		res.mantissa = res.mantissa*10 + d
		if !res.int_overflow {
			if res.int_val > (max(u64) - d)/10 {
				res.int_overflow = true
			} else { res.int_val = res.int_val*10 + d }
		}
		i += 1
	}
	int_digits := i - int_start
	digits_total := int_digits
	digits_end := i
	frac_digits := 0
	if i < n && src[i] == '.' {
		res.has_frac = true
		next_i, count, ok := scan_fraction(src, i, &res.mantissa)
		if !ok { return res }
		i = next_i
		frac_digits = count
		digits_total += frac_digits
		digits_end = i
	}
	literal_exp := 0
	if i < n && (src[i] == 'e' || src[i] == 'E') {
		next_i, e, ok := scan_exponent(src, i)
		if !ok { return res }
		i = next_i
		literal_exp = e
		res.has_exp = true
	}
	res.exp10 = literal_exp - frac_digits
	if digits_total > 19 {
		res.mantissa, res.exp10, res.trunc = read_significant_digits(
			src, int_start, digits_end, int_digits, literal_exp,
		)
	}
	res.next_pos = i
	res.valid = true
	return res
}
@(private, require_results)
pow10_sig :: #force_inline proc "contextless" (exp: int) -> (hi, lo: u64) {
	entry := POW10_SIG_TABLE[exp - POW10_SIG_MIN_EXP]
	return entry[0], entry[1]
}
@(private, require_results)
eisel_lemire :: #force_inline proc "contextless" (q: int, w_in: u64) -> u64 {
	if w_in == 0 || q < -342 { return 0 }
	if q > 308 { return 0x7ff0_0000_0000_0000 }
	lz := bits.count_leading_zeros(w_in)
	w := w_in << lz
	entry := EISEL_POW5_TABLE[q - EISEL_POW5_MIN_EXP]
	pow_hi, pow_lo := entry[0], entry[1]
	prod := u128(w) * u128(pow_hi)
	hi := u64(prod >> 64)
	lo := u64(prod)
	PRECISION_MASK :: u64(max(u64) >> (52 + 3))
	if hi & PRECISION_MASK == PRECISION_MASK {
		second_hi := u64((u128(w) * u128(pow_lo)) >> 64)
		lo += second_hi
		if second_hi > lo { hi += 1 }
	}
	upperbit := int(hi >> 63)
	shift := uint(upperbit + 64 - 52 - 3)
	mantissa := hi >> shift
	power2 := (((152170 + 65536) * q) >> 16) + 63 + upperbit - int(lz) + 1023
	if power2 <= 0 {
		if -power2 + 1 >= 64 { return 0 }
		mantissa >>= uint(-power2 + 1)
		mantissa += mantissa & 1
		mantissa >>= 1
		return mantissa
	}
	if lo <= 1 && q >= -4 && q <= 23 && mantissa & 3 == 1 {
		if mantissa << shift == hi { mantissa &= ~u64(1) }
	}
	mantissa += mantissa & 1
	mantissa >>= 1
	if mantissa >= u64(2) << 52 {
		mantissa = u64(1) << 52
		power2 += 1
	}
	mantissa &= ~(u64(1) << 52)
	if power2 >= 0x7ff { return 0x7ff0_0000_0000_0000 }
	return mantissa | (u64(power2) << 52)
}
@(private, require_results)
parse_float_scan :: proc(scan: Number_Scan, src: []u8, pos: int) -> (f64, bool) {
	if !scan.has_frac && !scan.has_exp && !scan.int_overflow {
		val := f64(scan.int_val)
		return -val if scan.neg else val, true
	}
	if scan.mantissa == 0 {
		bits_out := u64(0)
		if scan.neg { bits_out = u64(1) << 63 }
		return transmute(f64)bits_out, true
	}
	if !scan.trunc && scan.mantissa < (u64(1) << 53) && scan.exp10 >= -22 && scan.exp10 <= 22 {
		val := f64(scan.mantissa)
		if scan.exp10 < 0 {
			val /= F64_POW10_TABLE[-scan.exp10]
		} else { val *= F64_POW10_TABLE[scan.exp10] }
		return -val if scan.neg else val, true
	}
	bits_out := eisel_lemire(scan.exp10, scan.mantissa)
	if scan.trunc {
		upper := eisel_lemire(scan.exp10, scan.mantissa + 1)
		if upper != bits_out {
			val, ok := strconv.parse_f64(string(src[pos:scan.next_pos]))
			return val, ok
		}
	}
	if scan.neg { bits_out |= u64(1) << 63 }
	return transmute(f64)bits_out, true
}
@(private, require_results)
// Bounds: SWAR guarded i+8<=n, scalar guarded i<n; Alignment: unaligned via swar; Lifetime: src immutable for call.
parse_fraction_fast :: #force_inline proc "contextless" ( src: []u8, start: int, sig_in: u64, digits_in: int) -> (sig: u64, next_i: int, frac_digits: int, status: u8) #no_bounds_check {
	n := len(src)
	i := start + 1
	if i >= n || !is_digit(src[i]) { return 0, i, 0, 1 }
	sig = sig_in
	total := digits_in
	frac := 0
	for i + 8 <= n && total + 8 <= 19 {
		chunk, ok := swar_read_8(src, i)
		if !ok { break }
		sig = sig * 100_000_000 + chunk
		i += 8
		total += 8
		frac += 8
	}
	for i < n {
		d := src[i] - '0'
		if d > 9 { break }
		if total >= 19 { return sig, i, frac, 2 }
		sig = sig * 10 + u64(d)
		i += 1
		total += 1
		frac += 1
	}
	return sig, i, frac, 0
}
@(private, require_results)
parse_number_scan :: proc(src: []u8, pos: int) -> Parsed_Number {
	result := Parsed_Number{err_code = .Number, next_pos = pos}
	scan := scan_number(src, pos)
	if !scan.valid { return result }
	result.next_pos = scan.next_pos
	if !scan.has_frac && !scan.has_exp && !scan.int_overflow {
		magnitude := scan.int_val
		if scan.neg {
			if magnitude <= (u64(1) << 63) {
				result.kind = .Int
				result.i_val = min(i64) if magnitude == (u64(1) << 63) else -i64(magnitude)
				result.err_code = .None
				return result
			}
		} else if magnitude <= u64(max(i64)) {
			result.kind = .Int
			result.i_val = i64(magnitude)
			result.err_code = .None
			return result
		} else {
			result.kind = .Uint
			result.u_val = magnitude
			result.err_code = .None
			return result
		}
	}
	val, ok := parse_float_scan(scan, src, pos)
	if !ok { return result }
	val_bits := transmute(u64)val
	if (val_bits & 0x7fff_ffff_ffff_ffff) == 0x7ff0_0000_0000_0000 { return result }
	result.kind = .Float
	result.f_val = val
	result.err_code = .None
	return result
}
@(private, require_results)
// Bounds: i<n on entry and every load guarded by j<n; Alignment: byte loads only; Lifetime: src immutable, no pointers escape.
parse_number_int_digits :: #force_inline proc "contextless" ( src: []u8, i: int, sig0: u64) -> (sig: u64, next_i: int, digits: int, overflow: bool) #no_bounds_check {
	n := len(src)
	sig = sig0
	digits = 1
	j := i + 1
	for j < n {
		d := src[j] - '0'
		if d > 9 { break }
		if digits >= 19 { return sig, j, digits, true }
		sig = sig * 10 + u64(d)
		digits += 1
		j += 1
	}
	return sig, j, digits, false
}
// Bounds: dot_i < len(src) and src[dot_i] == '.'; parse_fraction_fast guards all fraction reads. Every later src[i] access is guarded by i < len(src). Lifetime:
@(private, require_results)
// Bounds: dot_i<n validated and parse_fraction_fast guards reads, later loads guarded i<n; Alignment: byte/unaligned swar; Lifetime: src immutable.
parse_number_frac :: proc(src: []u8, pos: int, neg: bool, sig: u64, digits: int, dot_i: int) -> Parsed_Number #no_bounds_check {
	bad := Parsed_Number{err_code = .Number, next_pos = pos}
	frac_sig, i, frac_digits, status := parse_fraction_fast(src, dot_i, sig, digits)
	if status == 1 { return bad }
	if status == 2 { return parse_number_scan(src, pos) }
	n := len(src)
	if i < n && (src[i] == 'e' || src[i] == 'E') { return parse_number_scan(src, pos) }
	result := Parsed_Number{kind = .Float, next_pos = i, err_code = .None}
	if frac_sig == 0 {
		bits_out := u64(1) << 63 if neg else u64(0)
		result.f_val = transmute(f64)bits_out
		return result
	}
	exp10 := -frac_digits
	val: f64
	if frac_sig < (u64(1) << 53) && exp10 >= -22 {
		val = f64(frac_sig) / F64_POW10_TABLE[-exp10]
	} else {
		bits_out := eisel_lemire(exp10, frac_sig)
		if (bits_out & 0x7fff_ffff_ffff_ffff) == 0x7ff0_0000_0000_0000 { return bad }
		if neg { bits_out |= u64(1) << 63 }
		result.f_val = transmute(f64)bits_out
		return result
	}
	if neg { val = -val }
	result.f_val = val
	return result
}
@(private, require_results)
finish_parsed_integer :: #force_inline proc "contextless" (neg: bool, sig: u64, next_i: int) -> Parsed_Number {
	result := Parsed_Number{next_pos = next_i, err_code = .None}
	if neg {
		if sig <= (u64(1) << 63) {
			result.kind = .Int
			result.i_val = min(i64) if sig == (u64(1) << 63) else -i64(sig)
			return result
		}
		result.kind = .Float
		result.f_val = -f64(sig)
		return result
	}
	if sig <= u64(max(i64)) {
		result.kind = .Int
		result.i_val = i64(sig)
	} else {
		result.kind = .Uint
		result.u_val = sig
	}
	return result
}
@(private, require_results)
// Bounds: pos validated first, every src access guarded i<n, swar guarded; Alignment: byte/unaligned swar; Lifetime: src immutable, result has no pointers.
parse_number :: proc(src: []u8, pos: int) -> Parsed_Number #no_bounds_check {
	result := Parsed_Number{err_code = .Number, next_pos = pos}
	n := len(src)
	if pos < 0 || pos >= n { return result }
	i := pos
	neg := false
	if src[i] == '-' {
		neg = true
		i += 1
		if i >= n { return result }
	}
	c := src[i]
	if c < '0' || c > '9' { return result }
	sig: u64
	digits: int
	if c == '0' {
		i += 1
		if i < n && is_digit(src[i]) { return result }
		sig = 0
		digits = 1
	} else {
		over: bool
		sig, i, digits, over = parse_number_int_digits(src, i, u64(c - '0'))
		if over { return parse_number_scan(src, pos) }
	}
	if i < n {
		c = src[i]
		if c == '.' { return parse_number_frac(src, pos, neg, sig, digits, i) }
		if c == 'e' || c == 'E' { return parse_number_scan(src, pos) }
	}
	return finish_parsed_integer(neg, sig, i)
}
@(private)
// Bounds: off/off+1 writable and idx 0..99 reads 2 table bytes; Alignment: unaligned u16le; Lifetime: dst live, DIGIT_TABLE rodata.
put_digit2 :: #force_inline proc "contextless" (dst: [^]u8, off: int, idx: u32) #no_bounds_check {
	v := intrinsics.unaligned_load((^u16le)(&DIGIT_TABLE[int(idx) * 2]))
	intrinsics.unaligned_store((^u16le)(&dst[off]), v)
}
// write_u32_len_8 writes 8 digits at dst[off] and returns off+8. Bounds: 8 writable bytes at dst[off]; put_digit2 stays inside them. Alignment/lifetime:
@(private, require_results)
// Bounds: caller has 8 writable bytes at dst[off] and put_digit2 stays inside; Alignment: unaligned put_digit2; Lifetime: dst live for call.
write_u32_len_8 :: #force_inline proc "contextless" (dst: [^]u8, off: int, val: u32) -> int #no_bounds_check {
	aabb := u32((u64(val) * 109951163) >> 40)
	ccdd := val - aabb * 10000
	aa := (aabb * 5243) >> 19
	cc := (ccdd * 5243) >> 19
	bb := aabb - aa * 100
	dd := ccdd - cc * 100
	put_digit2(dst, off, aa)
	put_digit2(dst, off + 2, bb)
	put_digit2(dst, off + 4, cc)
	put_digit2(dst, off + 6, dd)
	return off + 8
}
// write_u32_len_4 writes 4 digits at dst[off] and returns off+4. Bounds: 4 writable bytes at dst[off]; put_digit2 writes offsets 0 and 2. Alignment and
@(private, require_results)
// Bounds: caller has 4 writable bytes at dst[off], put_digit2 offsets 0/2 inside; Alignment: unaligned; Lifetime: dst live for call.
write_u32_len_4 :: #force_inline proc "contextless" (dst: [^]u8, off: int, val: u32) -> int #no_bounds_check {
	aa := (val * 5243) >> 19
	bb := val - aa * 100
	put_digit2(dst, off, aa)
	put_digit2(dst, off + 2, bb)
	return off + 4
}
@(private, require_results)
// Bounds: caller has 8 writable bytes at dst[off]; all stores stay in [off,off+8); Alignment: unaligned put_digit2; Lifetime: dst live for call.
write_u32_len_1_to_8 :: #force_inline proc "contextless" (dst: [^]u8, off: int, val: u32) -> int #no_bounds_check {
	if val < 100 {
		if val < 10 {
			dst[off] = u8('0' + val)
			return off + 1
		}
		put_digit2(dst, off, val)
		return off + 2
	}
	if val < 10000 {
		aa := (val * 5243) >> 19
		bb := val - aa * 100
		if aa < 10 {
			dst[off] = u8('0' + aa)
			put_digit2(dst, off + 1, bb)
			return off + 3
		}
		put_digit2(dst, off, aa)
		put_digit2(dst, off + 2, bb)
		return off + 4
	}
	if val < 1_000_000 {
		aa := u32((u64(val) * 429497) >> 32)
		bbcc := val - aa * 10_000
		bb := (bbcc * 5243) >> 19
		cc := bbcc - bb * 100
		if aa < 10 {
			dst[off] = u8('0' + aa)
			put_digit2(dst, off + 1, bb)
			put_digit2(dst, off + 3, cc)
			return off + 5
		}
		put_digit2(dst, off, aa)
		put_digit2(dst, off + 2, bb)
		put_digit2(dst, off + 4, cc)
		return off + 6
	}
	aabb := u32((u64(val) * 109951163) >> 40)
	ccdd := val - aabb * 10_000
	aa := (aabb * 5243) >> 19
	cc := (ccdd * 5243) >> 19
	bb := aabb - aa * 100
	dd := ccdd - cc * 100
	if aa < 10 {
		dst[off] = u8('0' + aa)
		put_digit2(dst, off + 1, bb)
		put_digit2(dst, off + 3, cc)
		put_digit2(dst, off + 5, dd)
		return off + 7
	}
	put_digit2(dst, off, aa)
	put_digit2(dst, off + 2, bb)
	put_digit2(dst, off + 4, cc)
	put_digit2(dst, off + 6, dd)
	return off + 8
}
@(private, require_results)
// Bounds: caller provides 8/16/20 writable bytes for digit paths; stores stay in returned count; Alignment: unaligned put_digit2; Lifetime: dst live, no alias with table.
write_u64_fwd :: #force_inline proc "contextless" (dst: [^]u8, v: u64) -> int #no_bounds_check {
	if v < 100_000_000 { return write_u32_len_1_to_8(dst, 0, u32(v)) }
	if v < 1_000_000_000 {
		hgh := u32(v / 100_000_000)
		low := u32(v - u64(hgh) * 100_000_000)
		dst[0] = u8('0' + hgh)
		return write_u32_len_8(dst, 1, low)
	}
	if v < 10_000_000_000_000_000 {
		hgh := v / 100_000_000
		low := u32(v - hgh * 100_000_000)
		off := write_u32_len_1_to_8(dst, 0, u32(hgh))
		return write_u32_len_8(dst, off, low)
	}
	tmp := v / 100_000_000
	low := u32(v - tmp * 100_000_000)
	hgh := tmp / 10_000
	mid := u32(tmp - hgh * 10_000)
	off := write_u32_len_1_to_8(dst, 0, u32(hgh))
	off = write_u32_len_4(dst, off, mid)
	return write_u32_len_8(dst, off, low)
}
@(private, require_results)
format_u64_dec :: proc(buf: []u8, v: u64) -> int {
	x := v
	i := len(buf)
	for x >= 100 {
		q := x / 100
		r := int(x - q*100)
		i -= 2
		buf[i] = DIGIT_TABLE[r*2]
		buf[i + 1] = DIGIT_TABLE[r*2 + 1]
		x = q
	}
	if x >= 10 {
		i -= 2
		r := int(x)
		buf[i] = DIGIT_TABLE[r*2]
		buf[i + 1] = DIGIT_TABLE[r*2 + 1]
	} else {
		i -= 1
		buf[i] = u8('0' + x)
	}
	return i
}
@(private)
append_u64 :: proc(dst: ^[dynamic]u8, v: u64) -> bool {
	buf: [24]u8
	start := format_u64_dec(buf[:], v)
	if _, err := append(dst, ..buf[start:]); err != nil { return false }
	return true
}
@(private)
append_i64 :: proc(dst: ^[dynamic]u8, v: i64) -> bool {
	buf: [24]u8
	if v < 0 {
		x := u64(-(v + 1)) + 1
		start := format_u64_dec(buf[1:], x) + 1
		count := len(buf) - start
		copy(buf[1:1 + count], buf[start:])
		buf[0] = '-'
		if _, err := append(dst, ..buf[:1 + count]); err != nil { return false }
		return true
	}
	start := format_u64_dec(buf[:], u64(v))
	if _, err := append(dst, ..buf[start:]); err != nil { return false }
	return true
}
@(private, require_results)
u128_round_to_odd :: #force_inline proc "contextless" (hi, lo, cp: u64) -> u64 {
	x := u128(cp) * u128(lo)
	x_hi := u64(x >> 64)
	y := u128(cp) * u128(hi) + u128(x_hi)
	y_hi := u64(y >> 64)
	y_lo := u64(y)
	return y_hi | u64(1 if y_lo > 1 else 0)
}
@(private, require_results)
f64_bin_to_dec :: #force_inline proc(sig_raw: u64, exp_raw: u32, sig_bin: u64, exp_bin: i32) -> (u64, i32) {
	k, h: i32
	for sig_raw != 0 {
		k = (exp_bin * 315653) >> 20
		h = exp_bin + ((-k * 217707) >> 16)
		p10_hi, p10_lo := pow10_sig(-int(k))
		cb := sig_bin << (uint(h + 1) & 63)
		m1 := u128(cb) * u128(p10_lo)
		s_hi := u64(m1 >> 64)
		s_lo := u64(m1)
		m2 := u128(cb) * u128(p10_hi) + u128(s_hi)
		s_hi = u64(m2 >> 64)
		s_lo = u64(m2)
		mod := s_hi % 10
		dec := s_hi - mod
		c := (mod << (64 - 4)) | (s_lo >> 4)
		half_ulp := p10_hi >> (uint(4 - h) & 63)
		w1_inside := s_lo >= (u64(1) << 63)
		if s_lo == (u64(1) << 63) { break }
		u0_inside := half_ulp >= c
		if half_ulp == c { break }
		t0 := u64(10) << (64 - 4)
		t1 := c + half_ulp
		w0_inside := t1 >= t0
		if t0 - t1 <= 1 { break }
		trim := u0_inside || w0_inside
		add_10 := u64(10) if w0_inside else 0
		add_1 := mod + (u64(1) if w1_inside else 0)
		return dec + (add_10 if trim else add_1), k
	}
	irregular := sig_raw == 0 && exp_raw > 1
	is_even := (sig_bin & 1) == 0
	cbl := 4*sig_bin - 2 + (u64(1) if irregular else 0)
	cb := 4 * sig_bin
	cbr := 4*sig_bin + 2
	k = (exp_bin * 315653 - (131237 if irregular else 0)) >> 20
	h = exp_bin + ((-k * 217707) >> 16) + 1
	p10_hi, p10_lo := pow10_sig(-int(k))
	p10_lo += 1
	vbl := u128_round_to_odd(p10_hi, p10_lo, cbl << (uint(h) & 63))
	vb := u128_round_to_odd(p10_hi, p10_lo, cb << (uint(h) & 63))
	vbr := u128_round_to_odd(p10_hi, p10_lo, cbr << (uint(h) & 63))
	odd := u64(0) if is_even else 1
	lower := vbl + odd
	upper := vbr - odd
	s := vb / 4
	if s >= 10 {
		sp := s / 10
		u0_inside := lower <= 40*sp
		w0_inside := upper >= 40*sp + 40
		if u0_inside != w0_inside { return sp*10 + (10 if w0_inside else 0), k }
	}
	u1_inside := lower <= 4*s
	w1_inside := upper >= 4*s + 4
	mid := 4*s + 2
	round_up := vb > mid || (vb == mid && (s & 1) != 0)
	return s + (1 if u1_inside != w1_inside && w1_inside || u1_inside == w1_inside && round_up else 0), k
}
@(private, require_results)
f64_shortest_dec :: proc(raw: u64) -> (sig_dec: u64, exp_dec: i32) {
	sig_raw := raw & 0x000f_ffff_ffff_ffff
	exp_raw := u32((raw >> 52) & 0x7ff)
	if exp_raw == 0 {
		sig_bin := sig_raw
		exp_bin := i32(1 - 1023 - 52)
		sig_dec, exp_dec = f64_bin_to_dec(sig_raw, exp_raw, sig_bin, exp_bin)
	} else {
		sig_bin := sig_raw | (u64(1) << 52)
		exp_bin := i32(exp_raw) - 1023 - 52
		fast_int := false
		if exp_bin >= -52 && exp_bin <= 0 {
			sh := u32(-exp_bin)
			if bits.count_trailing_zeros(sig_bin) >= u64(sh) {
				sig_dec = sig_bin >> sh
				exp_dec = 0
				fast_int = true
			}
		}
		if !fast_int { sig_dec, exp_dec = f64_bin_to_dec(sig_raw, exp_raw, sig_bin, exp_bin) }
	}
	if sig_dec % 100 == 0 {
		sig_dec /= 100
		exp_dec += 2
		for sig_dec % 10 == 0 {
			sig_dec /= 10
			exp_dec += 1
		}
	} else if sig_dec % 10 == 0 {
		sig_dec /= 10
		exp_dec += 1
	}
	return sig_dec, exp_dec
}
// trailing zeros trimmed and returns the written length. Bounds: dst has 17 Alignment/lifetime: unaligned stores, dst valid for the call.
@(private, require_results)
// Bounds: out has 40 bytes from 0; fixed shifts stay inside out[p+dot..p+dot+17]<=34, scientific <=p+18; Alignment: unaligned u128; Lifetime: out live for call.
format_f64_digits :: #force_inline proc(out: [^]u8, p_in, count, dot: int) -> (int, bool) #no_bounds_check {
	p := p_in
	if dot > -6 && dot <= 21 {
		if dot <= 0 {
			zero_start := p + 2
			digit_start := zero_start - dot
			for k := count - 1; k >= 0; k -= 1 { out[digit_start + k] = out[p + k] }
			out[p] = '0'
			out[p + 1] = '.'
			for k in 0 ..< -dot { out[zero_start + k] = '0' }
			return digit_start + count, true
		}
		if dot >= count {
			p += count
			for k in 0 ..< dot - count { out[p + k] = '0' }
			p += dot - count
			out[p] = '.'
			out[p + 1] = '0'
			return p + 2, true
		}
		suffix := intrinsics.unaligned_load((^u128)(&out[p + dot]))
		intrinsics.unaligned_store((^u128)(&out[p + dot + 1]), suffix)
		out[p + dot] = '.'
		return p + count + 1, true
	}
	if count > 1 {
		suffix := intrinsics.unaligned_load((^u128)(&out[p + 1]))
		intrinsics.unaligned_store((^u128)(&out[p + 2]), suffix)
		out[p + 1] = '.'
		p += count + 1
	} else { p += count }
	out[p] = 'e'
	p += 1
	e := dot - 1
	if e < 0 {
		out[p] = '-'
		p += 1
		e = -e
	}
	p += write_u64_fwd(&out[p], u64(e))
	return p, true
}
@(private, require_results)
// Bounds: out has 40 bytes; count<=16 and dot in (0,count) keep 16-byte shift <=p+17; Alignment: unaligned; Lifetime: out live, tables rodata.
format_f64_short :: #force_inline proc "contextless" (out: [^]u8, raw: u64) -> (int, bool) #no_bounds_check {
	exp_raw := (raw >> 52) & 0x7ff
	if exp_raw == 0 || exp_raw == 0x7ff { return 0, false }
	sig_raw := raw & 0x000f_ffff_ffff_ffff
	sig_bin := sig_raw | (u64(1) << 52)
	exp_bin := i32(exp_raw) - 1023 - 52
	tz := bits.count_trailing_zeros(sig_bin)
	e2 := int(exp_bin) + int(tz)
	if e2 >= 0 || e2 < -27 { return 0, false }
	k := -e2
	m := sig_bin >> uint(tz)
	prod := u128(m) * u128(POW5_TABLE[k])
	if prod >> 64 != 0 { return 0, false }
	pv := u64(prod)
	if pv > 9_999_999_999_999_999 { return 0, false }
	p := 0
	if (raw >> 63) != 0 {
		out[0] = '-'
		p = 1
	}
	count := write_u64_fwd(&out[p], pv)
	dot := count - k
	if dot <= 0 || dot >= count { return 0, false }
	suffix := intrinsics.unaligned_load((^u128)(&out[p + dot]))
	intrinsics.unaligned_store((^u128)(&out[p + dot + 1]), suffix)
	out[p + dot] = '.'
	return p + count + 1, true
}
@(private, require_results)
// Bounds: out has 40 bytes; fast/digits paths stay under 40 bytes; Alignment: unaligned u128/stores; Lifetime: out live, DIGIT_TABLE rodata.
format_f64_ptr :: proc(out: [^]u8, raw: u64) -> (int, bool) #no_bounds_check {
	exp_raw := (raw >> 52) & 0x7ff
	if exp_raw == 0x7ff { return 0, false }
	p := 0
	if (raw >> 63) != 0 {
		out[0] = '-'
		p = 1
	}
	if (raw << 1) == 0 {
		out[p] = '0'
		out[p + 1] = '.'
		out[p + 2] = '0'
		return p + 3, true
	}
	sig_raw := raw & 0x000f_ffff_ffff_ffff
	if exp_raw != 0 {
		sig_bin := sig_raw | (u64(1) << 52)
		exp_bin := i32(exp_raw) - 1023 - 52
		if exp_bin >= -52 && exp_bin <= 0 && bits.count_trailing_zeros(sig_bin) >= u64(-exp_bin) {
			val := sig_bin >> (uint(-exp_bin) & 63)
			n := write_u64_fwd(&out[p], val)
			out[p + n] = '.'
			out[p + n + 1] = '0'
			return p + n + 2, true
		}
		tz := bits.count_trailing_zeros(sig_bin)
		e2 := int(exp_bin) + int(tz)
		if e2 < 0 && e2 >= -27 {
			k := -e2
			m := sig_bin >> uint(tz)
			prod := u128(m) * u128(POW5_TABLE[k])
			if prod >> 64 == 0 {
				pv := u64(prod)
				if pv <= 9_999_999_999_999_999 {
					count := write_u64_fwd(&out[p], pv)
					return format_f64_digits(out, p, count, count - k)
				}
			}
		}
		sig_dec, exp_dec := f64_bin_to_dec(sig_raw, u32(exp_raw), sig_bin, exp_bin)
		sig_len := 16 + (1 if sig_dec >= 10_000_000_000_000_000 else 0)
		count := write_u64_len_16_to_17_trim(&out[p], sig_dec)
		return format_f64_digits(out, p, count, sig_len + int(exp_dec))
	}
	sig_dec, exp_dec := f64_shortest_dec(raw)
	count := write_u64_fwd(&out[p], sig_dec)
	return format_f64_digits(out, p, count, int(exp_dec) + count)
}
// Bounds: callers pass at least 40 bytes; format_f64_ptr's proof covers all writes inside that span. Alignment: byte and unaligned 128-bit writes.
@(private, require_results)
format_f64_buf :: proc(out: []u8, raw: u64) -> (int, bool) { return format_f64_ptr(raw_data(out), raw) }
@(private, require_results)
append_f64 :: proc(dst: ^[dynamic]u8, v: f64) -> bool {
	raw := transmute(u64)v
	buf: [40]u8
	n, ok := format_f64_buf(buf[:], raw)
	if !ok { return false }
	if _, err := append(dst, ..buf[:n]); err != nil { return false }
	return true
}
