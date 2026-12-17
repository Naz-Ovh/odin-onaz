// Fast strict RFC 8259 number parsing (Eisel-Lemire) and formatting (Schubfach),
// ported from yyjson and sonic-number's algorithms to portable pure Odin.
package onaz_json

import "base:intrinsics"
import "core:math/bits"
import "core:strconv"

@(private)
Parsed_Number :: struct {
	kind:     Kind,
	i_val:    i64,
	u_val:    u64,
	f_val:    f64,
	next_pos: int,
	err_code: Error_Code,
}

@(private)
Number_Scan :: struct {
	next_pos:     int,
	int_val:      u64,
	exp10:        int,
	mantissa:     u64,
	int_overflow: bool,
	has_frac:     bool,
	has_exp:      bool,
	neg:          bool,
	trunc:        bool,
	valid:        bool,
}

@(private, require_results)
swar_read_8 :: #force_inline proc "contextless" (src: []u8, i: int) -> (u64, bool) {
	v := u64(intrinsics.unaligned_load((^u64le)(&src[i])))
	if (((v + 0x4646_4646_4646_4646) | (v - 0x3030_3030_3030_3030)) & 0x8080_8080_8080_8080) != 0 { return 0, false }
	MASK :: 0x0000_00ff_0000_00ff
	MUL1 :: 0x000f_4240_0000_0064
	MUL2 :: 0x0000_2710_0000_0001
	d := v - 0x3030_3030_3030_3030
	d = d*10 + d>>8
	return u64(u32(((d & MASK)*MUL1 + ((d >> 16) & MASK)*MUL2) >> 32)), true
}

// read_significant_digits rereads the first 19 significant digits of a long
// decimal literal and adjusts the decimal exponent for dropped digits.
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
		} else {
			exp -= 1
		}
		if mantissa == 0 && c == '0' { continue }
		mantissa = mantissa*10 + u64(c - '0')
		nd += 1
	}
	exp += int_left
	return mantissa, exp, i < end
}

// scan_fraction scans the digits after a decimal point, updating mantissa.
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

// scan_exponent scans an e/E exponent and returns its saturating value.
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
		} else {
			x = 1_000_000
		}
		i += 1
	}
	return i, -x if exp_neg else x, true
}

// scan_number validates RFC 8259 number syntax and gathers significand data.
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
					} else {
						res.int_val = res.int_val*100_000_000 + chunk
					}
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
			} else {
				res.int_val = res.int_val*10 + d
			}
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

// eisel_lemire converts w * 10^q to IEEE-754 f64 bits (without sign).
@(private, require_results)
eisel_lemire :: proc(q: int, w_in: u64) -> u64 {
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
		} else {
			val *= F64_POW10_TABLE[scan.exp10]
		}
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
parse_number :: proc(src: []u8, pos: int) -> Parsed_Number {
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

// format_u64_dec writes v's decimal digits right-aligned into buf and returns
// the starting index. Callers provide at least 20 bytes.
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

// f64_bin_to_dec computes the shortest decimal significand and exponent.
@(private, require_results)
f64_bin_to_dec :: proc(sig_raw: u64, exp_raw: u32, sig_bin: u64, exp_bin: i32) -> (u64, i32) {
	k, h: i32
	for sig_raw != 0 {
		k = (exp_bin * 315653) >> 20
		h = exp_bin + ((-k * 217707) >> 16)
		p10_hi, p10_lo := pow10_sig(-int(k))
		cb := sig_bin << uint(h + 1)
		m1 := u128(cb) * u128(p10_lo)
		s_hi := u64(m1 >> 64)
		s_lo := u64(m1)
		m2 := u128(cb) * u128(p10_hi) + u128(s_hi)
		s_hi = u64(m2 >> 64)
		s_lo = u64(m2)
		mod := s_hi % 10
		dec := s_hi - mod
		c := (mod << (64 - 4)) | (s_lo >> 4)
		half_ulp := p10_hi >> uint(4 - h)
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
	vbl := u128_round_to_odd(p10_hi, p10_lo, cbl << uint(h))
	vb := u128_round_to_odd(p10_hi, p10_lo, cb << uint(h))
	vbr := u128_round_to_odd(p10_hi, p10_lo, cbr << uint(h))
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

// f64_shortest_dec converts finite nonzero raw bits to shortest decimal digits.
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
	for sig_dec % 10 == 0 {
		sig_dec /= 10
		exp_dec += 1
	}
	return sig_dec, exp_dec
}

// format_f64_buf writes a JSON float into out and returns its byte length.
@(private, require_results)
format_f64_buf :: proc(out: []u8, raw: u64) -> (int, bool) {
	exp_raw := (raw >> 52) & 0x7ff
	if exp_raw == 0x7ff { return 0, false }
	p := 0
	if (raw >> 63) != 0 {
		out[p] = '-'
		p += 1
	}
	if (raw << 1) == 0 {
		out[p] = '0'
		out[p + 1] = '.'
		out[p + 2] = '0'
		return p + 3, true
	}
	sig_dec, exp_dec := f64_shortest_dec(raw)
	digits_tmp: [24]u8
	start := format_u64_dec(digits_tmp[:], sig_dec)
	digits := digits_tmp[start:]
	count := len(digits)
	dot := int(exp_dec) + count
	if dot > -6 && dot <= 21 {
		if dot <= 0 {
			out[p] = '0'
			out[p + 1] = '.'
			p += 2
			for _ in 0 ..< -dot {
				out[p] = '0'
				p += 1
			}
			copy(out[p:], digits)
			p += count
		} else if dot >= count {
			copy(out[p:], digits)
			p += count
			for _ in 0 ..< dot - count {
				out[p] = '0'
				p += 1
			}
			out[p] = '.'
			out[p + 1] = '0'
			p += 2
		} else {
			copy(out[p:], digits[:dot])
			p += dot
			out[p] = '.'
			p += 1
			copy(out[p:], digits[dot:])
			p += count - dot
		}
		return p, true
	}
	out[p] = digits[0]
	p += 1
	if count > 1 {
		out[p] = '.'
		p += 1
		copy(out[p:], digits[1:])
		p += count - 1
	}
	out[p] = 'e'
	p += 1
	e := int(exp_dec) + count - 1
	if e < 0 {
		out[p] = '-'
		p += 1
		e = -e
	}
	exp_tmp: [8]u8
	exp_start := format_u64_dec(exp_tmp[:], u64(e))
	copy(out[p:], exp_tmp[exp_start:])
	p += len(exp_tmp) - exp_start
	return p, true
}

@(private, require_results)
append_f64 :: proc(dst: ^[dynamic]u8, v: f64) -> bool {
	raw := transmute(u64)v
	buf: [40]u8
	n, ok := format_f64_buf(buf[:], raw)
	if !ok { return false }
	if _, err := append(dst, ..buf[:n]); err != nil { return false }
	return true
}
