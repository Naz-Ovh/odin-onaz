// Fast number formatting (Schubfach) and integer formatting helpers.
package njson
import "base:intrinsics"
import "core:math/bits"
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
