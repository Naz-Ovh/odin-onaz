package types

import "core:math/bits"

U256_ZERO :: U256{}
U256_MAX :: U256{
	limbs = {
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
	},
}

// --- Constructors and conversions ---

u256_from_u64 :: proc(v: u64) -> U256 {
	return U256{limbs = {v, 0, 0, 0}}
}

u256_from_u128 :: proc(v: u128) -> U256 {
	return U256{limbs = {u64(v), u64(v >> 64), 0, 0}}
}

@(require_results)
u256_to_u64 :: proc(v: U256) -> (u64, Error) {
	if v.limbs[1] != 0 || v.limbs[2] != 0 || v.limbs[3] != 0 {
		return 0, .Overflow
	}
	return v.limbs[0], .None
}

@(require_results)
u256_to_u128 :: proc(v: U256) -> (u128, Error) {
	if v.limbs[2] != 0 || v.limbs[3] != 0 {
		return 0, .Overflow
	}
	return (u128(v.limbs[1]) << 64) | u128(v.limbs[0]), .None
}

u256_from_be_bytes :: proc(b: [32]u8) -> U256 {
	r: U256
	idx := 0
	for li := 3; li >= 0; li -= 1 {
		limb: u64
		for _k in 0 ..< 8 {
			limb = (limb << 8) | u64(b[idx])
			idx += 1
			_ = _k
		}
		r.limbs[li] = limb
	}
	return r
}

u256_from_le_bytes :: proc(b: [32]u8) -> U256 {
	r: U256
	for i in 0 ..< 4 {
		limb: u64
		for k in 0 ..< 8 {
			limb |= u64(b[i * 8 + k]) << (8 * uint(k))
		}
		r.limbs[i] = limb
	}
	return r
}

// u256_from_be_slice accepts 0..32 big-endian bytes (shorter input is
// treated as left-padded with zeros, as in RLP integer decoding).
@(require_results)
u256_from_be_slice :: proc(s: []u8) -> (U256, Error) {
	if len(s) > 32 {
		return {}, .Invalid_Length
	}
	buf: [32]u8
	for i in 0 ..< len(s) {
		buf[32 - len(s) + i] = s[i]
	}
	return u256_from_be_bytes(buf), .None
}

u256_to_be_bytes :: proc(v: U256) -> [32]u8 {
	out: [32]u8
	idx := 0
	for li := 3; li >= 0; li -= 1 {
		for k := 7; k >= 0; k -= 1 {
			out[idx] = u8(v.limbs[li] >> (8 * uint(k)))
			idx += 1
		}
	}
	return out
}

u256_to_le_bytes :: proc(v: U256) -> [32]u8 {
	out: [32]u8
	for i in 0 ..< 4 {
		for k in 0 ..< 8 {
			out[i * 8 + k] = u8(v.limbs[i] >> (8 * uint(k)))
		}
	}
	return out
}

// u256_be_trimmed_len is the minimal big-endian byte length of v
// (0 for zero), as needed by RLP quantity encoding.
u256_be_trimmed_len :: proc(v: U256) -> int {
	return u256_byte_len(v)
}

// --- Queries and comparison ---

u256_is_zero :: proc "contextless" (v: U256) -> bool {
	return v.limbs[0] == 0 && v.limbs[1] == 0 && v.limbs[2] == 0 && v.limbs[3] == 0
}

u256_cmp :: proc(a, b: U256) -> int {
	for i := 3; i >= 0; i -= 1 {
		if a.limbs[i] != b.limbs[i] {
			return -1 if a.limbs[i] < b.limbs[i] else 1
		}
	}
	return 0
}

u256_eq :: proc "contextless" (a, b: U256) -> bool {
	return a.limbs == b.limbs
}

u256_lt :: proc(a, b: U256) -> bool {
	return u256_cmp(a, b) < 0
}

u256_le :: proc(a, b: U256) -> bool {
	return u256_cmp(a, b) <= 0
}

u256_gt :: proc(a, b: U256) -> bool {
	return u256_cmp(a, b) > 0
}

u256_ge :: proc(a, b: U256) -> bool {
	return u256_cmp(a, b) >= 0
}

// u256_bit_len returns the position of the highest set bit plus one
// (0 for zero).
u256_bit_len :: proc(v: U256) -> int {
	for i := 3; i >= 0; i -= 1 {
		if v.limbs[i] != 0 {
			return i * 64 + (64 - int(bits.count_leading_zeros(v.limbs[i])))
		}
	}
	return 0
}

u256_byte_len :: proc(v: U256) -> int {
	return (u256_bit_len(v) + 7) / 8
}

// u256_limbs_used returns the number of significant limbs (0 for zero).
u256_limbs_used :: proc "contextless" (v: U256) -> int {
	for i := 3; i >= 0; i -= 1 {
		if v.limbs[i] != 0 {
			return i + 1
		}
	}
	return 0
}

// --- Addition and subtraction ---
// Plain *_add/*_sub/*_mul wrap modulo 2^256 (EVM semantics).
// checked_* return the wrapping result together with .Overflow /
// .Underflow; overflowing_* return the wrapping result and a bool.

u256_wrapping_add :: proc(a, b: U256) -> U256 {
	r: U256
	carry: u128
	for i in 0 ..< 4 {
		t := u128(a.limbs[i]) + u128(b.limbs[i]) + carry
		r.limbs[i] = u64(t)
		carry = t >> 64
	}
	return r
}

u256_add :: proc(a, b: U256) -> U256 {
	return u256_wrapping_add(a, b)
}

@(require_results)
u256_checked_add :: proc(a, b: U256) -> (U256, Error) {
	r: U256
	carry: u128
	for i in 0 ..< 4 {
		t := u128(a.limbs[i]) + u128(b.limbs[i]) + carry
		r.limbs[i] = u64(t)
		carry = t >> 64
	}
	if carry != 0 {
		return r, .Overflow
	}
	return r, .None
}

u256_overflowing_add :: proc(a, b: U256) -> (U256, bool) {
	r, err := u256_checked_add(a, b)
	return r, err == .Overflow
}

u256_wrapping_sub :: proc(a, b: U256) -> U256 {
	r: U256
	borrow: u64
	for i in 0 ..< 4 {
		ai := u128(a.limbs[i])
		bi := u128(b.limbs[i]) + u128(borrow)
		if ai >= bi {
			r.limbs[i] = u64(ai - bi)
			borrow = 0
		} else {
			r.limbs[i] = u64(((u128(1) << 64) + ai) - bi)
			borrow = 1
		}
	}
	return r
}

u256_sub :: proc(a, b: U256) -> U256 {
	return u256_wrapping_sub(a, b)
}

@(require_results)
u256_checked_sub :: proc(a, b: U256) -> (U256, Error) {
	r: U256
	borrow: u64
	for i in 0 ..< 4 {
		ai := u128(a.limbs[i])
		bi := u128(b.limbs[i]) + u128(borrow)
		if ai >= bi {
			r.limbs[i] = u64(ai - bi)
			borrow = 0
		} else {
			r.limbs[i] = u64(((u128(1) << 64) + ai) - bi)
			borrow = 1
		}
	}
	if borrow != 0 {
		return r, .Underflow
	}
	return r, .None
}

u256_overflowing_sub :: proc(a, b: U256) -> (U256, bool) {
	r, err := u256_checked_sub(a, b)
	return r, err == .Underflow
}

// --- Multiplication ---

u256_mul_full :: proc(a, b: U256) -> [8]u64 {
	tmp: [8]u64
	for i in 0 ..< 4 {
		carry: u64
		for j in 0 ..< 4 {
			t := u128(a.limbs[i]) * u128(b.limbs[j]) + u128(tmp[i + j]) + u128(carry)
			tmp[i + j] = u64(t)
			carry = u64(t >> 64)
		}
		tmp[i + 4] = carry
	}
	return tmp
}

u256_wrapping_mul :: proc(a, b: U256) -> U256 {
	full := u256_mul_full(a, b)
	return U256{limbs = {full[0], full[1], full[2], full[3]}}
}

u256_mul :: proc(a, b: U256) -> U256 {
	return u256_wrapping_mul(a, b)
}

@(require_results)
u256_checked_mul :: proc(a, b: U256) -> (U256, Error) {
	full := u256_mul_full(a, b)
	low := U256{limbs = {full[0], full[1], full[2], full[3]}}
	if full[4] != 0 || full[5] != 0 || full[6] != 0 || full[7] != 0 {
		return low, .Overflow
	}
	return low, .None
}

u256_overflowing_mul :: proc(a, b: U256) -> (U256, bool) {
	r, err := u256_checked_mul(a, b)
	return r, err == .Overflow
}

// --- Division ---

// u256_div_rem_u64 divides by a single u64 limb (fast path).
u256_div_rem_u64 :: proc(a: U256, d: u64) -> (q: U256, r: U256) {
	rem: u64
	for i := 3; i >= 0; i -= 1 {
		cur := (u128(rem) << 64) | u128(a.limbs[i])
		q.limbs[i] = u64(cur / u128(d))
		rem = u64(cur % u128(d))
	}
	r.limbs[0] = rem
	return q, r
}

// u256_div_rem_knuth is Knuth TAOCP Algorithm D for a divisor with at
// least two significant limbs. Callers guarantee b != 0 and a >= b.
// div_rem_normalize left-shifts divisor and dividend by s bits so the
// divisor's top limb has its high bit set (Knuth D1).
div_rem_normalize :: proc(a, b: U256, n, m, s: int, vn: ^[4]u64, un: ^[5]u64) {
	if s == 0 {
		for i in 0 ..< n {
			vn[i] = b.limbs[i]
		}
		for i in 0 ..< m {
			un[i] = a.limbs[i]
		}
		return
	}
	su := uint(s)
	su2 := uint(64 - s)
	for i in 0 ..< n {
		hi: u64
		if i > 0 {
			hi = b.limbs[i - 1] >> su2
		}
		vn[i] = (b.limbs[i] << su) | hi
	}
	for i in 0 ..< m {
		hi: u64
		if i > 0 {
			hi = a.limbs[i - 1] >> su2
		}
		un[i] = (a.limbs[i] << su) | hi
	}
	un[m] = a.limbs[m - 1] >> su2
}

// div_rem_denormalize right-shifts the remainder back by s bits (D8).
div_rem_denormalize :: proc(un: [5]u64, n, s: int) -> U256 {
	r: U256
	if s == 0 {
		for i in 0 ..< n {
			r.limbs[i] = un[i]
		}
		return r
	}
	su := uint(s)
	su2 := uint(64 - s)
	for i in 0 ..< n {
		r.limbs[i] = (un[i] >> su) | (un[i + 1] << su2)
	}
	return r
}

u256_div_rem_knuth :: proc(a, b: U256) -> (q: U256, r: U256) {
	n := u256_limbs_used(b)
	m := u256_limbs_used(a)
	s := int(bits.count_leading_zeros(b.limbs[n - 1]))
	vn: [4]u64
	un: [5]u64
	div_rem_normalize(a, b, n, m, s, &vn, &un)
	vn1 := vn[n - 1]
	vn2 := vn[n - 2]
	base128 := u128(1) << 64
	for j := m - n; j >= 0; j -= 1 {
		num := (u128(un[j + n]) << 64) | u128(un[j + n - 1])
		qhat := num / u128(vn1)
		rhat := num % u128(vn1)
		for {
			too_big := qhat >= base128
			if !too_big {
				too_big = qhat * u128(vn2) > (rhat << 64) + u128(un[j + n - 2])
			}
			if !too_big {
				break
			}
			qhat -= 1
			rhat += u128(vn1)
			if rhat >= base128 {
				break
			}
		}
		qhat64 := u64(qhat)
		carry: u64
		borrow: u64
		for i in 0 ..< n {
			p := u128(qhat64) * u128(vn[i]) + u128(carry)
			carry = u64(p >> 64)
			sub := u128(borrow) + u128(u64(p))
			cur := u128(un[j + i])
			if cur >= sub {
				un[j + i] = u64(cur - sub)
				borrow = 0
			} else {
				un[j + i] = u64(base128 + cur - sub)
				borrow = 1
			}
		}
		sub_top := u128(borrow) + u128(carry)
		cur_top := u128(un[j + n])
		went_negative := cur_top < sub_top
		if went_negative {
			un[j + n] = u64(base128 + cur_top - sub_top)
		} else {
			un[j + n] = u64(cur_top - sub_top)
		}
		q.limbs[j] = qhat64
		if went_negative {
			// Add-back step (D6): qhat was one too large; add the
			// divisor back into the running remainder.
			q.limbs[j] -= 1
			c: u64
			for i in 0 ..< n {
				t := u128(un[j + i]) + u128(vn[i]) + u128(c)
				un[j + i] = u64(t)
				c = u64(t >> 64)
			}
			un[j + n] = u64(u128(un[j + n]) + u128(c))
		}
	}
	return q, div_rem_denormalize(un, n, s)
}

// u256_div_rem returns quotient and remainder (a == q*b + r, r < b).
// Division by zero returns .Divide_By_Zero.
@(require_results)
u256_div_rem :: proc(a, b: U256) -> (q: U256, r: U256, err: Error) {
	if u256_is_zero(b) {
		return {}, {}, .Divide_By_Zero
	}
	if u256_cmp(a, b) < 0 {
		return {}, a, .None
	}
	if b.limbs[1] == 0 && b.limbs[2] == 0 && b.limbs[3] == 0 {
		q, r = u256_div_rem_u64(a, b.limbs[0])
		return q, r, .None
	}
	if a.limbs[2] == 0 && a.limbs[3] == 0 && b.limbs[2] == 0 && b.limbs[3] == 0 {
		au := (u128(a.limbs[1]) << 64) | u128(a.limbs[0])
		bu := (u128(b.limbs[1]) << 64) | u128(b.limbs[0])
		return u256_from_u128(au / bu), u256_from_u128(au % bu), .None
	}
	q, r = u256_div_rem_knuth(a, b)
	return q, r, .None
}

// --- Shifts and bitwise ops ---

// u256_shl shifts left by shift bits; shift >= 256 yields zero (EVM).
u256_shl :: proc(v: U256, shift: u32) -> U256 {
	if shift >= 256 {
		return {}
	}
	r: U256
	limb_shift := int(shift / 64)
	bit_shift := uint(shift % 64)
	for i := 3; i >= 0; i -= 1 {
		src := i - limb_shift
		if src < 0 {
			continue
		}
		val := v.limbs[src] << bit_shift
		if bit_shift != 0 && src > 0 {
			val |= v.limbs[src - 1] >> (64 - bit_shift)
		}
		r.limbs[i] = val
	}
	return r
}

@(require_results)
u256_checked_shl :: proc(v: U256, shift: u32) -> (U256, Error) {
	if shift >= 256 {
		return {}, .Overflow
	}
	return u256_shl(v, shift), .None
}

// u256_shr is a logical shift right; shift >= 256 yields zero.
u256_shr :: proc(v: U256, shift: u32) -> U256 {
	if shift >= 256 {
		return {}
	}
	r: U256
	limb_shift := int(shift / 64)
	bit_shift := uint(shift % 64)
	for i in 0 ..< 4 {
		src := i + limb_shift
		if src > 3 {
			continue
		}
		val := v.limbs[src] >> bit_shift
		if bit_shift != 0 && src < 3 {
			val |= v.limbs[src + 1] << (64 - bit_shift)
		}
		r.limbs[i] = val
	}
	return r
}

@(require_results)
u256_checked_shr :: proc(v: U256, shift: u32) -> (U256, Error) {
	if shift >= 256 {
		return {}, .Overflow
	}
	return u256_shr(v, shift), .None
}

u256_bit_and :: proc(a, b: U256) -> U256 {
	r: U256
	for i in 0 ..< 4 {
		r.limbs[i] = a.limbs[i] & b.limbs[i]
	}
	return r
}

u256_bit_or :: proc(a, b: U256) -> U256 {
	r: U256
	for i in 0 ..< 4 {
		r.limbs[i] = a.limbs[i] | b.limbs[i]
	}
	return r
}

u256_bit_xor :: proc(a, b: U256) -> U256 {
	r: U256
	for i in 0 ..< 4 {
		r.limbs[i] = a.limbs[i] ~ b.limbs[i]
	}
	return r
}

u256_bit_not :: proc(a: U256) -> U256 {
	r: U256
	for i in 0 ..< 4 {
		r.limbs[i] = ~a.limbs[i]
	}
	return r
}

// u256_pow_checked computes base^exp by square-and-multiply.
// 0^0 = 1. Overflow of an intermediate returns .Overflow.
@(require_results)
u256_pow_checked :: proc(base, exp: U256) -> (U256, Error) {
	result := U256{limbs = {1, 0, 0, 0}}
	b := base
	e := exp
	for !u256_is_zero(e) {
		if e.limbs[0] & 1 == 1 {
			r, err := u256_checked_mul(result, b)
			if err != .None {
				return r, err
			}
			result = r
		}
		e = u256_shr(e, 1)
		if !u256_is_zero(e) {
			nb, err := u256_checked_mul(b, b)
			if err != .None {
				return {}, err
			}
			b = nb
		}
	}
	return result, .None
}
