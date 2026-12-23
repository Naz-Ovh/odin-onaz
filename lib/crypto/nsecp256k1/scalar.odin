package nsecp256k1

import "base:intrinsics"
import "core:mem"

// Scalar modulo the secp256k1 group order n, 4x64 limbs, always reduced.
Sc :: struct {
	d: [4]u64,
}

// Limbs of the secp256k1 order.
N_0 :: u64(0xBFD25E8CD0364141)
N_1 :: u64(0xBAAEDCE6AF48A03B)
N_2 :: u64(0xFFFFFFFFFFFFFFFE)
N_3 :: u64(0xFFFFFFFFFFFFFFFF)

// Limbs of 2^256 minus the secp256k1 order.
N_C_0 :: u64(0x402DA1732FC9BEBF)
N_C_1 :: u64(0x4551231950B75FC4)
N_C_2 :: u64(1)

// Limbs of half the secp256k1 order.
N_H_0 :: u64(0xDFE92F46681B20A0)
N_H_1 :: u64(0x5D576E7357A4501D)
N_H_2 :: u64(0xFFFFFFFFFFFFFFFF)
N_H_3 :: u64(0x7FFFFFFFFFFFFFFF)

SC_M62 :: u64(0x3FFFFFFFFFFFFFFF)

// Branchless 1 iff a < b, 0 otherwise.
_sc_lt_u64 :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	// High bit of the unsigned 128-bit difference is 1 exactly when a < b.
	return u64((u128(a) - u128(b)) >> 127)
}

// Branchless 1 iff a > b, 0 otherwise.
_sc_gt_u64 :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	return _sc_lt_u64(b, a)
}

// Branchless 1 iff a >= b, 0 otherwise.
_sc_ge_u64 :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	return 1 - _sc_lt_u64(a, b)
}

// Branchless 1 iff x == 0, 0 otherwise.
_sc_is_zero_u64 :: #force_inline proc "contextless" (x: u64) -> u64 {
	return ((x | (u64(0) - x)) >> 63) ~ u64(1)
}

// Branchless 1 iff a == b, 0 otherwise.
_sc_eq_u64 :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	return _sc_is_zero_u64(a ~ b)
}

// Volatile read of a secret flag so the compiler cannot turn masks into branches.
_sc_volatile_int :: #force_inline proc "contextless" (v: int) -> int {
	t := v
	intrinsics.volatile_store(&t, t)
	return intrinsics.volatile_load(&t)
}

// Volatile read of a secret signed mask source.
_sc_volatile_i64 :: #force_inline proc "contextless" (v: i64) -> i64 {
	t := v
	intrinsics.volatile_store(&t, t)
	return intrinsics.volatile_load(&t)
}

_sc_read_be64 :: #force_inline proc "contextless" (b: ^[32]u8, off: int) -> u64 #no_bounds_check {
	// off is one of 0, 8, 16, 24, so off..off+7 is inside b[0..31].
	return (u64(b[off]) << 56) |
		(u64(b[off + 1]) << 48) |
		(u64(b[off + 2]) << 40) |
		(u64(b[off + 3]) << 32) |
		(u64(b[off + 4]) << 24) |
		(u64(b[off + 5]) << 16) |
		(u64(b[off + 6]) << 8) |
		u64(b[off + 7])
}

_sc_write_be64 :: #force_inline proc "contextless" (b: ^[32]u8, off: int, x: u64) #no_bounds_check {
	// off is one of 0, 8, 16, 24, so off..off+7 is inside b[0..31].
	b[off + 7] = u8(x)
	b[off + 6] = u8(x >> 8)
	b[off + 5] = u8(x >> 16)
	b[off + 4] = u8(x >> 24)
	b[off + 3] = u8(x >> 32)
	b[off + 2] = u8(x >> 40)
	b[off + 1] = u8(x >> 48)
	b[off] = u8(x >> 56)
}

// Clear a scalar to prevent the leak of sensitive data.
sc_clear :: proc "contextless" (r: ^Sc) {
	mem.zero_explicit(r, size_of(Sc))
}

// Access bits (1 <= count <= 32); all requested bits must lie in one 32-bit limb.
sc_get_bits_limb32 :: #force_inline proc "contextless" (a: ^Sc, offset, count: uint) -> u32 #no_bounds_check {
	// Fixed loop over the four limbs; no memory index depends on offset or count.
	word := offset >> 6
	sh := offset & 0x3F
	w: u64 = 0
	for i in 0 ..< 4 {
		sel := _sc_eq_u64(u64(word), u64(i))
		w |= a.d[i] & (u64(0) - sel)
	}
	return u32(w >> sh) & (u32(0xFFFFFFFF) >> uint(32 - count))
}

// Access bits (1 <= count <= 32); not constant time in offset and count.
sc_get_bits_var :: #force_inline proc "contextless" (a: ^Sc, offset, count: uint) -> u32 #no_bounds_check {
	// offset + count <= 256 bounds every limb index to 0..3.
	idx := offset >> 6
	sh := offset & 0x3F
	mask := u64(u32(0xFFFFFFFF) >> uint(32 - count))
	if (offset + count - 1) >> 6 == idx {
		return u32((a.d[idx] >> sh) & mask)
	}
	return u32(((a.d[idx] >> sh) | (a.d[idx + 1] << uint(64 - sh))) & mask)
}

// Branchless check whether a >= n; returns 0 or 1.
_sc_check_overflow :: #force_inline proc "contextless" (a: ^Sc) -> u64 #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	no: u64 = 0
	yes: u64 = 0
	no |= _sc_lt_u64(a.d[3], N_3)
	no |= _sc_lt_u64(a.d[2], N_2)
	yes |= _sc_gt_u64(a.d[2], N_2) & (1 - no)
	no |= _sc_lt_u64(a.d[1], N_1)
	yes |= _sc_gt_u64(a.d[1], N_1) & (1 - no)
	yes |= _sc_ge_u64(a.d[0], N_0) & (1 - no)
	return yes
}

// Replace r by r - overflow * n (mod 2^256), where overflow is 0 or 1.
_sc_reduce :: #force_inline proc "contextless" (r: ^Sc, overflow: u64) -> u64 #no_bounds_check {
	// Fixed indices 0..3 of d[4]; overflow is 0 or 1.
	mask := u64(0) - overflow
	t := u128(r.d[0]) + u128(N_C_0 & mask)
	r.d[0] = u64(t)
	t >>= 64
	t += u128(r.d[1]) + u128(N_C_1 & mask)
	r.d[1] = u64(t)
	t >>= 64
	t += u128(r.d[2]) + u128(N_C_2 & mask)
	r.d[2] = u64(t)
	t >>= 64
	t += u128(r.d[3])
	r.d[3] = u64(t)
	return overflow
}

_sc_set_b32 :: proc "contextless" (r: ^Sc, b: ^[32]u8) -> u64 #no_bounds_check {
	// Fixed indices 0..3 of d[4]; reads go through fixed byte offsets.
	r.d[0] = _sc_read_be64(b, 24)
	r.d[1] = _sc_read_be64(b, 16)
	r.d[2] = _sc_read_be64(b, 8)
	r.d[3] = _sc_read_be64(b, 0)
	return _sc_reduce(r, _sc_check_overflow(r))
}

// Set a scalar from 32 big-endian bytes, reduced mod n; returns whether input >= n.
sc_set_b32 :: proc "contextless" (r: ^Sc, b: ^[32]u8) -> (overflow: bool) {
	return _sc_set_b32(r, b) != 0
}

// Set a scalar from big-endian bytes; true iff the result is a valid nonzero secret key.
sc_set_b32_seckey :: proc "contextless" (r: ^Sc, b: ^[32]u8) -> bool #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	over := _sc_set_b32(r, b)
	orv := r.d[0] | r.d[1] | r.d[2] | r.d[3]
	ok := (1 - over) & (1 - _sc_is_zero_u64(orv))
	return ok != 0
}

// Set a scalar to an unsigned 32-bit integer.
sc_set_int :: proc "contextless" (r: ^Sc, v: u32) {
	r.d = {u64(v), 0, 0, 0}
}

// Convert a scalar to 32 big-endian bytes.
sc_get_b32 :: proc "contextless" (bin: ^[32]u8, a: ^Sc) #no_bounds_check {
	// Fixed indices 0..3 of d[4]; writes go through fixed byte offsets.
	_sc_write_be64(bin, 0, a.d[3])
	_sc_write_be64(bin, 8, a.d[2])
	_sc_write_be64(bin, 16, a.d[1])
	_sc_write_be64(bin, 24, a.d[0])
}

// Add two scalars modulo n; returns whether the unreduced sum overflowed n.
sc_add :: proc "contextless" (r, a, b: ^Sc) -> (overflow: bool) #no_bounds_check {
	// Fixed indices 0..3 of d[4] on r, a and b.
	t := u128(a.d[0]) + u128(b.d[0])
	r.d[0] = u64(t)
	t >>= 64
	t += u128(a.d[1]) + u128(b.d[1])
	r.d[1] = u64(t)
	t >>= 64
	t += u128(a.d[2]) + u128(b.d[2])
	r.d[2] = u64(t)
	t >>= 64
	t += u128(a.d[3]) + u128(b.d[3])
	r.d[3] = u64(t)
	t >>= 64
	ov := u64(t) + _sc_check_overflow(r)
	_sc_reduce(r, ov)
	return ov != 0
}

// Conditionally add 2^bit to r; flag must be 0 or 1, result must not overflow n.
sc_cadd_bit :: proc "contextless" (r: ^Sc, bit: uint, flag: int) #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	vflag := _sc_volatile_int(flag)
	b := bit + uint((u32(vflag) - 1) & 0x100) // forcing bit >= 256 makes this a no-op
	sh := b & 0x3F
	word := u64(b >> 6)
	add0 := _sc_eq_u64(word, 0) << sh
	add1 := _sc_eq_u64(word, 1) << sh
	add2 := _sc_eq_u64(word, 2) << sh
	add3 := _sc_eq_u64(word, 3) << sh

	t := u128(r.d[0]) + u128(add0)
	r.d[0] = u64(t)
	t >>= 64
	t += u128(r.d[1]) + u128(add1)
	r.d[1] = u64(t)
	t >>= 64
	t += u128(r.d[2]) + u128(add2)
	r.d[2] = u64(t)
	t >>= 64
	t += u128(r.d[3]) + u128(add3)
	r.d[3] = u64(t)
}

// Clear, set and inspect predicates.

sc_is_zero :: #force_inline proc "contextless" (a: ^Sc) -> bool #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	orv := a.d[0] | a.d[1] | a.d[2] | a.d[3]
	return _sc_is_zero_u64(orv) != 0
}

sc_is_one :: #force_inline proc "contextless" (a: ^Sc) -> bool #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	v := (a.d[0] ~ u64(1)) | a.d[1] | a.d[2] | a.d[3]
	return _sc_is_zero_u64(v) != 0
}

sc_is_even :: #force_inline proc "contextless" (a: ^Sc) -> bool #no_bounds_check {
	// Fixed index 0 of d[4].
	return (a.d[0] & 1) == 0
}

sc_eq :: #force_inline proc "contextless" (a, b: ^Sc) -> bool #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	v := (a.d[0] ~ b.d[0]) | (a.d[1] ~ b.d[1]) | (a.d[2] ~ b.d[2]) | (a.d[3] ~ b.d[3])
	return _sc_is_zero_u64(v) != 0
}

sc_is_high :: proc "contextless" (a: ^Sc) -> bool #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	no: u64 = 0
	yes: u64 = 0
	no |= _sc_lt_u64(a.d[3], N_H_3)
	yes |= _sc_gt_u64(a.d[3], N_H_3) & (1 - no)
	no |= _sc_lt_u64(a.d[2], N_H_2) & (1 - yes)
	no |= _sc_lt_u64(a.d[1], N_H_1) & (1 - yes)
	yes |= _sc_gt_u64(a.d[1], N_H_1) & (1 - no)
	yes |= _sc_gt_u64(a.d[0], N_H_0) & (1 - no)
	return yes != 0
}

// Negate a scalar modulo n.
sc_negate :: proc "contextless" (r, a: ^Sc) #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	nonzero := u64(0) - (1 - _sc_is_zero_u64(a.d[0] | a.d[1] | a.d[2] | a.d[3]))
	t := u128(~a.d[0]) + u128(N_0 + 1)
	r.d[0] = u64(t) & nonzero
	t >>= 64
	t += u128(~a.d[1]) + u128(N_1)
	r.d[1] = u64(t) & nonzero
	t >>= 64
	t += u128(~a.d[2]) + u128(N_2)
	r.d[2] = u64(t) & nonzero
	t >>= 64
	t += u128(~a.d[3]) + u128(N_3)
	r.d[3] = u64(t) & nonzero
}

// Multiply a scalar by the inverse of 2 modulo n.
sc_half :: proc "contextless" (r, a: ^Sc) #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	mask := u64(0) - (a.d[0] & 1)
	t := u128((a.d[0] >> 1) | (a.d[1] << 63))
	t += u128((N_H_0 + 1) & mask)
	r.d[0] = u64(t)
	t >>= 64
	t += u128((a.d[1] >> 1) | (a.d[2] << 63))
	t += u128(N_H_1 & mask)
	r.d[1] = u64(t)
	t >>= 64
	t += u128((a.d[2] >> 1) | (a.d[3] << 63))
	t += u128(N_H_2 & mask)
	r.d[2] = u64(t)
	t >>= 64
	r.d[3] = u64(t) + (a.d[3] >> 1) + (N_H_3 & mask)
}

// Conditionally negate in constant time; flag must be 0 or 1.
// Returns 1 if not negated, -1 if negated.
sc_cond_negate :: proc "contextless" (r: ^Sc, flag: int) -> int #no_bounds_check {
	// Fixed indices 0..3 of d[4].
	vflag := _sc_volatile_int(flag)
	mask := u64(0) - u64(vflag)
	nonzero := u64(0) - (1 - _sc_is_zero_u64(r.d[0] | r.d[1] | r.d[2] | r.d[3]))
	t := u128(r.d[0] ~ mask) + u128((N_0 + 1) & mask)
	r.d[0] = u64(t) & nonzero
	t >>= 64
	t += u128(r.d[1] ~ mask) + u128(N_1 & mask)
	r.d[1] = u64(t) & nonzero
	t >>= 64
	t += u128(r.d[2] ~ mask) + u128(N_2 & mask)
	r.d[2] = u64(t) & nonzero
	t >>= 64
	t += u128(r.d[3] ~ mask) + u128(N_3 & mask)
	r.d[3] = u64(t) & nonzero
	return int(2 * _sc_is_zero_u64(mask)) - 1
}

// Copy a to r if flag is 1, leave r unchanged if flag is 0; flag must be 0 or 1.
sc_cmov :: proc "contextless" (r, a: ^Sc, flag: int) #no_bounds_check {
	// Fixed indices 0..3 of d[4] on r and a.
	vflag := u64(_sc_volatile_int(flag))
	mask0 := vflag + ~u64(0)
	mask1 := ~mask0
	r.d[0] = (r.d[0] & mask0) | (a.d[0] & mask1)
	r.d[1] = (r.d[1] & mask0) | (a.d[1] & mask1)
	r.d[2] = (r.d[2] & mask0) | (a.d[2] & mask1)
	r.d[3] = (r.d[3] & mask0) | (a.d[3] & mask1)
}

// Split k into r1 + r2 * 2^128; r1 and r2 each fit in 128 bits.
sc_split_128 :: proc "contextless" (r1, r2, k: ^Sc) #no_bounds_check {
	// Fixed indices 0..3 of d[4] on r1, r2 and k.
	r1.d[0] = k.d[0]
	r1.d[1] = k.d[1]
	r1.d[2] = 0
	r1.d[3] = 0
	r2.d[0] = k.d[2]
	r2.d[1] = k.d[3]
	r2.d[2] = 0
	r2.d[3] = 0
}

// Endomorphism decomposition constants: r1 + lambda * r2 == k (mod n).
SC_LAMBDA :: Sc{{0xDF02967C1B23BD72, 0x122E22EA20816678, 0xA5261C028812645A, 0x5363AD4CC05C30E0}}
SC_MINUS_B1 :: Sc{{0x6F547FA90ABFE4C3, 0xE4437ED6010E8828, 0, 0}}
SC_MINUS_B2 :: Sc{{0xD765CDA83DB1562C, 0x8A280AC50774346D, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF}}
SC_G1 :: Sc{{0xE893209A45DBB031, 0x3DAA8A1471E8CA7F, 0xE86C90E49284EB15, 0x3086D221A7D46BCD}}
SC_G2 :: Sc{{0x1571B4AE8AC47F71, 0x221208AC9DF506C6, 0x6F547FA90ABFE4C4, 0xE4437ED6010E8828}}

// Split k as r1 + lambda * r2 (mod n); r1, r2, k must be distinct.
sc_split_lambda :: proc "contextless" (r1, r2, k: ^Sc) {
	c1, c2: Sc
	g1 := SC_G1
	g2 := SC_G2
	minus_b1 := SC_MINUS_B1
	minus_b2 := SC_MINUS_B2
	lambda := SC_LAMBDA
	// These _var calls are constant time since the shift amount is constant.
	sc_mul_shift_var(&c1, k, &g1, 384)
	sc_mul_shift_var(&c2, k, &g2, 384)
	sc_mul(&c1, &c1, &minus_b1)
	sc_mul(&c2, &c2, &minus_b2)
	_ = sc_add(r2, &c1, &c2)
	sc_mul(r1, r2, &lambda)
	sc_negate(r1, r1)
	_ = sc_add(r1, r1, k)
}

// Convert signed62 limbs to a scalar.
sc_from_signed62 :: proc "contextless" (r: ^Sc, a: ^Modinv64_Signed62) #no_bounds_check {
	// Fixed indices 0..3 of r.d[4] and 0..4 of a.v[5].
	a0 := u64(a.v[0])
	a1 := u64(a.v[1])
	a2 := u64(a.v[2])
	a3 := u64(a.v[3])
	a4 := u64(a.v[4])
	r.d[0] = a0 | (a1 << 62)
	r.d[1] = (a1 >> 2) | (a2 << 60)
	r.d[2] = (a2 >> 4) | (a3 << 58)
	r.d[3] = (a3 >> 6) | (a4 << 56)
}

// Convert a scalar to signed62 limbs.
sc_to_signed62 :: proc "contextless" (r: ^Modinv64_Signed62, a: ^Sc) #no_bounds_check {
	// Fixed indices 0..3 of a.d[4] and 0..4 of r.v[5].
	a0 := a.d[0]
	a1 := a.d[1]
	a2 := a.d[2]
	a3 := a.d[3]
	r.v[0] = i64(a0 & SC_M62)
	r.v[1] = i64(((a0 >> 62) | (a1 << 2)) & SC_M62)
	r.v[2] = i64(((a1 >> 60) | (a2 << 4)) & SC_M62)
	r.v[3] = i64(((a2 >> 58) | (a3 << 6)) & SC_M62)
	r.v[4] = i64(a3 >> 56)
}

SC_MODINFO :: Modinv64_Modinfo{
	modulus = Modinv64_Signed62{v = {0x3FD25E8CD0364141, 0x2ABB739ABD2280EE, -0x15, 0, 256}},
	modulus_inv62 = 0x34F20099AA774EC1,
}

// Compute the inverse of a scalar modulo n in constant time.
sc_inverse :: proc "contextless" (r, x: ^Sc) {
	s: Modinv64_Signed62
	mi := SC_MODINFO
	sc_to_signed62(&s, x)
	modinv64(&s, &mi)
	sc_from_signed62(r, &s)
}

// Compute the inverse of a scalar modulo n without a constant-time guarantee.
sc_inverse_var :: proc "contextless" (r, x: ^Sc) {
	s: Modinv64_Signed62
	mi := SC_MODINFO
	sc_to_signed62(&s, x)
	modinv64_var(&s, &mi)
	sc_from_signed62(r, &s)
}
