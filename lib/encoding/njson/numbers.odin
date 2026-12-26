// Fast strict RFC 8259 number parsing (Eisel-Lemire), WASM-safe.
package njson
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
