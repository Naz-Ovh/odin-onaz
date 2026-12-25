package types

// I256_MIN is -2^255 (limbs {0,0,0,0x8000..} as unsigned is 2^255).
I256_MIN :: I256{
	limbs = {0, 0, 0, 0x8000_0000_0000_0000},
}

// I256_MAX is 2^255-1.
I256_MAX :: I256{
	limbs = {
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
		0x7FFF_FFFF_FFFF_FFFF,
	},
}

I256_NEG_ONE :: I256{
	limbs = {
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
		0xFFFF_FFFF_FFFF_FFFF,
	},
}

i256_from_i64 :: proc(v: i64) -> I256 {
	if v >= 0 {
		return I256{limbs = u256_from_u64(u64(v)).limbs}
	}
	mag := u64(~v) + 1
	return I256{limbs = u256_neg_wrapping(u256_from_u64(mag)).limbs}
}

@(require_results)
i256_from_u256_checked :: proc(v: U256) -> (I256, Error) {
	max_u := U256{limbs = I256_MAX.limbs}
	if u256_cmp(v, max_u) > 0 {
		return {}, .Overflow
	}
	return I256{limbs = v.limbs}, .None
}

// i256_to_u256_checked errors with .Underflow for negative values.
@(require_results)
i256_to_u256_checked :: proc(v: I256) -> (U256, Error) {
	if i256_is_neg(v) {
		return {}, .Underflow
	}
	return U256{limbs = v.limbs}, .None
}

i256_is_neg :: proc "contextless" (v: I256) -> bool {
	return v.limbs[3] >> 63 != 0
}

i256_is_zero :: proc "contextless" (v: I256) -> bool {
	return v.limbs[0] == 0 && v.limbs[1] == 0 && v.limbs[2] == 0 && v.limbs[3] == 0
}

// u256_neg_wrapping returns -a modulo 2^256.
u256_neg_wrapping :: proc(a: U256) -> U256 {
	return u256_wrapping_add(u256_bit_not(a), U256{limbs = {1, 0, 0, 0}})
}

// i256_abs_u256 returns |v| as U256; for I256_MIN this is 2^255, which
// fits U256 but not I256.
i256_abs_u256 :: proc(v: I256) -> U256 {
	u := U256{limbs = v.limbs}
	if i256_is_neg(v) {
		return u256_neg_wrapping(u)
	}
	return u
}

i256_cmp :: proc(a, b: I256) -> int {
	na := i256_is_neg(a)
	nb := i256_is_neg(b)
	if na != nb {
		return -1 if na else 1
	}
	c := u256_cmp(i256_abs_u256(a), i256_abs_u256(b))
	return -c if na else c
}

// i256_from_sign_mag builds an I256 from a sign and magnitude,
// range-checked against [I256_MIN, I256_MAX].
@(require_results)
i256_from_sign_mag :: #force_inline proc(neg: bool, mag: U256) -> (I256, Error) {
	if neg {
		if mag.limbs[3] > I256_MIN.limbs[3] ||
		   (mag.limbs[3] == I256_MIN.limbs[3] && (mag.limbs[0] | mag.limbs[1] | mag.limbs[2]) != 0) {
			return {}, .Overflow
		}
		return I256{limbs = u256_neg_wrapping(mag).limbs}, .None
	}
	if mag.limbs[3] > I256_MAX.limbs[3] {
		return {}, .Overflow
	}
	return I256{limbs = mag.limbs}, .None
}

@(require_results)
i256_checked_add :: proc(a, b: I256) -> (I256, Error) {
	raw := u256_wrapping_add(U256{limbs = a.limbs}, U256{limbs = b.limbs})
	r := I256{limbs = raw.limbs}
	if i256_is_neg(a) == i256_is_neg(b) && i256_is_neg(r) != i256_is_neg(a) {
		return r, .Overflow
	}
	return r, .None
}

@(require_results)
i256_checked_sub :: proc(a, b: I256) -> (I256, Error) {
	raw := u256_wrapping_sub(U256{limbs = a.limbs}, U256{limbs = b.limbs})
	r := I256{limbs = raw.limbs}
	if i256_is_neg(a) != i256_is_neg(b) && i256_is_neg(r) != i256_is_neg(a) {
		return r, .Overflow
	}
	return r, .None
}

@(require_results)
i256_checked_neg :: proc(a: I256) -> (I256, Error) {
	if a == I256_MIN {
		return a, .Overflow
	}
	return I256{limbs = u256_neg_wrapping(U256{limbs = a.limbs}).limbs}, .None
}

@(require_results)
i256_checked_mul :: proc(a, b: I256) -> (I256, Error) {
	mag, err := u256_checked_mul(i256_abs_u256(a), i256_abs_u256(b))
	if err != .None {
		return {}, err
	}
	neg := i256_is_neg(a) != i256_is_neg(b)
	return i256_from_sign_mag(neg, mag)
}

// i256_checked_div_rem truncates toward zero (C/EVM semantics):
// q sign = a^b sign, r sign = a sign. I256_MIN / -1 is .Overflow.
@(require_results)
i256_checked_div_rem :: proc(a, b: I256) -> (q: I256, r: I256, err: Error) {
	if i256_is_zero(b) {
		return {}, {}, .Divide_By_Zero
	}
	if a == I256_MIN && b == I256_NEG_ONE {
		return {}, {}, .Overflow
	}
	qm, rm, derr := u256_div_rem(i256_abs_u256(a), i256_abs_u256(b))
	if derr != .None {
		return {}, {}, derr
	}
	qv, qerr := i256_from_sign_mag(i256_is_neg(a) != i256_is_neg(b), qm)
	if qerr != .None {
		return {}, {}, qerr
	}
	rv, rerr := i256_from_sign_mag(i256_is_neg(a), rm)
	if rerr != .None {
		return {}, {}, rerr
	}
	return qv, rv, .None
}

i256_from_be_bytes :: proc(b: [32]u8) -> I256 {
	return I256{limbs = u256_from_be_bytes(b).limbs}
}

i256_to_be_bytes :: proc(v: I256) -> [32]u8 {
	return u256_to_be_bytes(U256{limbs = v.limbs})
}

// i256_from_dec parses an optionally signed decimal: one leading '+' or
// '-' followed by digits only. "-0" is zero.
@(require_results)
i256_from_dec :: proc(s: string) -> (I256, Error) {
	if len(s) == 0 {
		return {}, .Invalid_Decimal
	}
	neg := false
	rest := s
	if s[0] == '-' {
		neg = true
		rest = s[1:]
	} else if s[0] == '+' {
		rest = s[1:]
	}
	if len(rest) > 0 && rest[0] == '+' {
		return {}, .Invalid_Decimal
	}
	mag, err := u256_from_dec(rest)
	if err != .None {
		return {}, err
	}
	return i256_from_sign_mag(neg, mag)
}

// i256_to_dec_buf writes the signed decimal form into buf (needs up
// to 79 bytes: sign plus 78 digits).
@(require_results)
i256_to_dec_buf :: proc(v: I256, buf: []u8) -> (string, Error) {
	if !i256_is_neg(v) {
		return u256_to_dec_buf(U256{limbs = v.limbs}, buf)
	}
	mag := i256_abs_u256(v)
	tmp: [78]u8
	ms, _ := u256_to_dec_buf(mag, tmp[:])
	if len(buf) < len(ms) + 1 {
		return "", .Buffer_Too_Small
	}
	buf[0] = '-'
	for i in 0 ..< len(ms) {
		buf[1 + i] = ms[i]
	}
	return string(buf[:1 + len(ms)]), .None
}
