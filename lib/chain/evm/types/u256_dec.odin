package types

// --- Decimal parsing / formatting ---
//
// Decimal output writes two digits at a time through a 200-byte ASCII pair
// table, gets u64 digit counts from the bit length, and extracts 10^19
// chunks with a precomputed 128-bit reciprocal (no u128 division).

import "core:encoding/endian"
import "core:math/bits"

DEC_CHUNK :: u64(0x8AC7_2304_89E8_0000) // 10^19, largest power fitting u64 paired chunks

// floor(2^128 / 10^19) = 0x1_d83c94fb6d2ac34a; its high u64 is 1 and its
// low u64 is DEC_RECIP_M0. Used by u256_div_dec_19_used below.
@(private)
DEC_RECIP_M0 :: u64(0xd83c_94fb_6d2a_c34a)

@(private, rodata)
dec_pair_table := [100]u16{
	0x3030, 0x3130, 0x3230, 0x3330, 0x3430, 0x3530, 0x3630, 0x3730,
	0x3830, 0x3930, 0x3031, 0x3131, 0x3231, 0x3331, 0x3431, 0x3531,
	0x3631, 0x3731, 0x3831, 0x3931, 0x3032, 0x3132, 0x3232, 0x3332,
	0x3432, 0x3532, 0x3632, 0x3732, 0x3832, 0x3932, 0x3033, 0x3133,
	0x3233, 0x3333, 0x3433, 0x3533, 0x3633, 0x3733, 0x3833, 0x3933,
	0x3034, 0x3134, 0x3234, 0x3334, 0x3434, 0x3534, 0x3634, 0x3734,
	0x3834, 0x3934, 0x3035, 0x3135, 0x3235, 0x3335, 0x3435, 0x3535,
	0x3635, 0x3735, 0x3835, 0x3935, 0x3036, 0x3136, 0x3236, 0x3336,
	0x3436, 0x3536, 0x3636, 0x3736, 0x3836, 0x3936, 0x3037, 0x3137,
	0x3237, 0x3337, 0x3437, 0x3537, 0x3637, 0x3737, 0x3837, 0x3937,
	0x3038, 0x3138, 0x3238, 0x3338, 0x3438, 0x3538, 0x3638, 0x3738,
	0x3838, 0x3938, 0x3039, 0x3139, 0x3239, 0x3339, 0x3439, 0x3539,
	0x3639, 0x3739, 0x3839, 0x3939,
}

@(private, rodata)
dec_pow10 := [20]u64{
	1, 10, 100, 1000,
	10000, 100000, 1000000, 10000000,
	100000000, 1000000000, 10000000000, 100000000000,
	1000000000000, 10000000000000, 100000000000000, 1000000000000000,
	10000000000000000, 100000000000000000, 1000000000000000000, 10000000000000000000,
}

// u256_dec_slow_error replays the per-digit parse on a cold invalid-digit
// path so error precedence (Overflow before a later bad digit, or
// Invalid_Decimal otherwise) matches the original implementation.
@(private, require_results)
u256_dec_slow_error :: proc(v_in: U256, t: string) -> Error {
	v := v_in
	for i in 0 ..< len(t) {
		c := t[i]
		if c < '0' || c > '9' {
			return .Invalid_Decimal
		}
		nv, err := u256_mul_add_small(v, 10, u64(c - '0'))
		if err != .None {
			return err
		}
		v = nv
	}
	return .None
}

// u256_dec_mul_add does v*mul + add with a single u128 pass and overflow check.
@(private, require_results)
u256_dec_mul_add :: proc(v: U256, mul, add: u64) -> (r: U256, err: Error) {
	carry := u128(add)
	for i in 0 ..< 4 {
		t := u128(v.limbs[i]) * u128(mul) + carry
		r.limbs[i] = u64(t)
		carry = t >> 64
	}
	if carry != 0 {
		return {}, .Overflow
	}
	return r, .None
}

// u256_from_dec parses a decimal string (optional leading '+').
// Empty input, signs other than '+', and non-digits are
// .Invalid_Decimal; overflow is .Overflow. Digits are read two at a time
// into 19-digit chunks and applied with one u128 multiply-add per chunk.
// #no_bounds_check proof: chunks partition t exactly (first_len = len%19,
// then 19), so i+chunk_len <= len(t) and i+k / i+k+1 stay below len(t).
@(require_results)
u256_from_dec :: proc(s: string) -> (U256, Error) #no_bounds_check {
	t := s
	if len(t) > 0 && t[0] == '+' {
		t = t[1:]
	}
	if len(t) == 0 {
		return {}, .Invalid_Decimal
	}
	first_len := len(t) % 19
	if first_len == 0 {
		first_len = 19
	}
	mul := dec_pow10[first_len]
	v: U256
	i := 0
	target := first_len
	for i < len(t) {
		chunk_len := target
		chunk: u64
		k := 0
		for k + 2 <= chunk_len {
			c0 := t[i + k]
			c1 := t[i + k + 1]
			d0 := c0 - '0'
			d1 := c1 - '0'
			if d0 > 9 || d1 > 9 {
				return {}, u256_dec_slow_error(v, t[i:])
			}
			chunk = chunk * 100 + u64(d0) * 10 + u64(d1)
			k += 2
		}
		if k < chunk_len {
			d := t[i + k] - '0'
			if d > 9 {
				return {}, u256_dec_slow_error(v, t[i:])
			}
			chunk = chunk * 10 + u64(d)
		}
		nv, err := u256_dec_mul_add(v, mul, chunk)
		if err != .None {
			return {}, err
		}
		v = nv
		i += chunk_len
		target = 19
		mul = DEC_CHUNK
	}
	return v, .None
}

// dec_digits_u64 returns the decimal digit count of v (1 for zero) from the
// bit length, adjusted against the 10^k table at the only ambiguous values.
@(private, require_results)
dec_digits_u64 :: proc(v: u64) -> int {
	if v == 0 {
		return 1
	}
	bit_len := 64 - int(bits.count_leading_zeros(v))
	d := (bit_len * 1233) >> 12
	if d < 20 && v >= dec_pow10[d] {
		d += 1
	}
	if d > 0 && v < dec_pow10[d - 1] {
		d -= 1
	}
	return d
}

// to_bcd8 packs 8 decimal digits of x < 10^8 into 8 BCD bytes in a u64
// (same Xiang JunBo / Żmij base-10000 -> 100 -> 10 SWAR scheme).
@(private)
to_bcd8 :: #force_inline proc "contextless" (x_in: u64) -> u64 {
	DIV10K_SIG :: (1 << 40) / 10000 + 1
	NEG10K     :: (1 << 32) - 10000
	DIV100_SIG :: (1 << 19) / 100 + 1
	NEG100     :: (1 << 16) - 100
	DIV10_SIG  :: (1 << 10) / 10 + 1
	NEG10      :: (1 << 8) - 10
	x := x_in
	a := x + NEG10K * ((x * DIV10K_SIG) >> 40)
	b := a + NEG100 * (((a * DIV100_SIG) >> 19) & 0x7f_0000_007f)
	return b + NEG10 * (((b * DIV10_SIG) >> 10) & 0xf_000f_000f_000f)
}

// div_1e8 returns x / 10^8 via a 64x64 high multiply.
@(private)
div_1e8 :: #force_inline proc "contextless" (x: u64) -> u64 {
	q, _ := bits.mul_u64(x, 0xabcc_7711_8461_cefd)
	return q >> 26
}

// write_u64_padded19_under_chunk writes 19 zero-padded digits for v < 10^19:
// split into top 3 + mid 8 + low 8 digits, convert each 8 with to_bcd8 and
// store big-endian, and write the top 3 via one /100 and pair lookup.
@(private)
write_u64_padded19_under_chunk :: proc(dst: []u8, v: u64) #no_bounds_check {
	q1 := div_1e8(v)
	lo := v - q1 * 100_000_000
	q2 := div_1e8(q1)
	mid := q1 - q2 * 100_000_000
	endian.unchecked_put_u64be(dst[11:], to_bcd8(lo) + 0x3030_3030_3030_3030)
	endian.unchecked_put_u64be(dst[3:], to_bcd8(mid) + 0x3030_3030_3030_3030)
	h := (q2 * 41) >> 12
	r := q2 - h * 100
	dst[0] = u8('0' + h)
	endian.unchecked_put_u16le(dst[1:], dec_pair_table[r])
}

// write_u64_dec_len writes the low n decimal digits of v into dst (two
// digits at a time via the pair table), right to left.
// #no_bounds_check proof: n <= 20 and dst has at least n bytes by contract;
// r = v - q*100 is always in 0..99 so dec_pair_table[r] is in bounds.
@(private)
write_u64_dec_len :: proc(dst: []u8, v_in: u64, n: int) #no_bounds_check {
	if n == 1 {
		dst[0] = u8('0' + v_in % 10)
		return
	}
	if n == 2 {
		endian.unchecked_put_u16le(dst, dec_pair_table[v_in])
		return
	}
	v := v_in
	i := n
	for i >= 2 {
		q := v / 100
		r := v - q * 100
		i -= 2
		endian.unchecked_put_u16le(dst[i:], dec_pair_table[r])
		v = q
	}
	if i == 1 {
		dst[0] = u8('0' + v % 10)
	}
}

// write_u64_dec writes v in decimal at dst start; len(dst) must be >= 20.
write_u64_dec :: proc(dst: []u8, v_in: u64) -> int {
	if v_in == 0 {
		dst[0] = '0'
		return 1
	}
	n := dec_digits_u64(v_in)
	write_u64_dec_len(dst, v_in, n)
	return n
}

// write_u64_padded19 writes exactly 19 decimal digits (zero padded).
// Values below 10^19 (all decimal chunks) use the SWAR path; larger u64
// inputs keep the old low-19-digit wrapping behavior for compatibility.
// #no_bounds_check proof: dst has 19 bytes by contract; indices 0..18 and
// pair-table r in 0..99 stay in bounds.
write_u64_padded19 :: proc(dst: []u8, v_in: u64) #no_bounds_check {
	if v_in < DEC_CHUNK {
		write_u64_padded19_under_chunk(dst, v_in)
		return
	}
	v := v_in
	i := 19
	for i >= 3 {
		q := v / 100
		r := v - q * 100
		i -= 2
		endian.unchecked_put_u16le(dst[i:], dec_pair_table[r])
		v = q
	}
	dst[0] = u8('0' + v % 10)
}

// u256_div_dec_19_used divides a used-limb U256 by 10^19 in place using
// Möller-Granlund Algorithm 4 with the normalized divisor reciprocal
// v = floor((2^128 - 1)/10^19) - 2^64 = DEC_RECIP_M0: one 64x64 multiply
// and one low multiply for the quotient/remainder, plus two rare corrections.
// N is a compile-time limb count so the loop unrolls without spill overhead.
// #no_bounds_check proof: N is 2..=4 and k's limb index stays in 0..<N.
@(private)
u256_div_dec_19_used :: #force_inline proc(x: ^U256, $N: int) -> (rem: u64) #no_bounds_check {
	r := u64(0)
	#unroll for k in 0 ..< N {
		i := N - 1 - k
		lo := x.limbs[i]
		ph, pl := bits.mul_u64(DEC_RECIP_M0, r)
		p_lo := pl + lo
		p_carry := u64(1) if p_lo < pl else u64(0)
		p_hi := ph + r + p_carry
		qv := p_hi + 1
		rest := lo - qv * DEC_CHUNK
		if rest > p_lo {
			qv -= 1
			rest += DEC_CHUNK
		}
		if rest >= DEC_CHUNK {
			qv += 1
			rest -= DEC_CHUNK
		}
		x.limbs[i] = qv
		r = rest
	}
	return r
}

// u256_to_dec_buf writes the decimal form of v into buf (needs up to
// 78 bytes). Conversion divides in place by 10^19 with the Möller-Granlund
// reciprocal step, skips zero high limbs, stops with a final u64 chunk
// without another division, and writes padded 19-digit chunks with SWAR.
// #no_bounds_check proof: chunks has 5 entries and a 256-bit value has at
// most 5 base-10^19 chunks; need is checked against len(buf) before writes,
// and write_u64_* write at most top_len <= 20 and 19 bytes inside buf[:need].
@(require_results)
u256_to_dec_buf :: proc(v: U256, buf: []u8) -> (string, Error) #no_bounds_check {
	if u256_is_zero(v) {
		if len(buf) < 1 {
			return "", .Buffer_Too_Small
		}
		buf[0] = '0'
		return string(buf[:1]), .None
	}
	chunks: [5]u64
	n := 0
	x := v
	used := 4
	for used > 1 && x.limbs[used - 1] == 0 {
		used -= 1
	}
	for used > 1 {
		rem: u64
		switch used {
		case 4:
			rem = u256_div_dec_19_used(&x, 4)
		case 3:
			rem = u256_div_dec_19_used(&x, 3)
		case 2:
			rem = u256_div_dec_19_used(&x, 2)
		}
		chunks[n] = rem
		n += 1
		if used > 1 && x.limbs[used - 1] == 0 {
			used -= 1
		}
	}
	chunks[n] = x.limbs[0]
	n += 1
	top_len := dec_digits_u64(chunks[n - 1])
	need := top_len + 19 * (n - 1)
	if len(buf) < need {
		return "", .Buffer_Too_Small
	}
	pos := top_len
	write_u64_dec_len(buf, chunks[n - 1], top_len)
	for i := n - 2; i >= 0; i -= 1 {
		write_u64_padded19_under_chunk(buf[pos:], chunks[i])
		pos += 19
	}
	return string(buf[:pos]), .None
}

// u256_to_dec_string is the allocating form of u256_to_dec_buf.
// Returns "" on allocation failure.
@(require_results)
u256_to_dec_string :: proc(v: U256, allocator := context.allocator) -> string {
	buf: [78]u8
	s, _ := u256_to_dec_buf(v, buf[:])
	return alloc_string_copy(s, allocator)
}
