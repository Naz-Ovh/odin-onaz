// Constant-time scalar multiplication r = q*A with a fixed-base signed-digit
// comb and GLV endomorphism. Port of ecmult_const.h and ecmult_const_impl.h
// (the Jacobian point multiplication; no x-only helper).
package nsecp256k1

import "base:intrinsics"

// Optimal group size for 128-bit split scalars, fixed as in C.
ECMULT_CONST_GROUP_SIZE :: 5
ECMULT_CONST_TABLE_SIZE :: 1 << (ECMULT_CONST_GROUP_SIZE - 1)
ECMULT_CONST_GROUPS :: (129 + ECMULT_CONST_GROUP_SIZE - 1) / ECMULT_CONST_GROUP_SIZE

// K = (2^l - 2^129 - 1) * (1 + lambda) mod n for l = 130.
ECMULT_CONST_K :: Sc{d = {
	0xB5C2C1DCDE9798D9,
	0x589AE84826BA29E4,
	0xC2BDD6BF7C118D6B,
	0xA4E88A7DCB13034E,
}}

// Offset 2^128 added to both split scalars to keep them non-negative.
ECMULT_CONST_S_OFFSET :: Sc{d = {0, 0, 1, 0}}

// Fill pre with odd multiples of a and normalize them to one global z.
// Bounds: pre is a fixed 16-element array; zr has the same size.
ecmult_const_odd_multiples_table_globalz :: proc "contextless" (
	pre: ^[ECMULT_CONST_TABLE_SIZE]Ge,
	globalz: ^Fe,
	a: ^Gej,
) {
	zr: [ECMULT_CONST_TABLE_SIZE]Fe = ---
	ecmult_odd_multiples_table(ECMULT_CONST_TABLE_SIZE, pre[:], zr[:], globalz, a)
	ge_table_set_globalz(ECMULT_CONST_TABLE_SIZE, pre[:], zr[:])
}

// Look up the signed-bit combination of table entry n in pre, constant time.
// Bounds: pre is the fixed 16-entry table; loop indices are constants 0..15.
_ecmult_const_table_get_ge :: #force_inline proc "contextless" (
	r: ^Ge,
	pre: ^[ECMULT_CONST_TABLE_SIZE]Ge,
	n: u32,
) #no_bounds_check {
	// If the top bit of n is 0, the resulting point is negated.
	raw_negative := ((n >> uint(ECMULT_CONST_GROUP_SIZE - 1)) ~ 1) & 1
	negative := int(intrinsics.volatile_load(&raw_negative))
	// Bitwise complement of n for the negative case, masked to the index width.
	index := ((u32(0) - u32(negative)) ~ n) & u32((u32(1) << uint(ECMULT_CONST_GROUP_SIZE - 1)) - 1)
	// Set r to pre[0], then scan the whole table with cmov.
	ge_set_xy(r, &pre[0].x, &pre[0].y)
	for m in 1 ..< ECMULT_CONST_TABLE_SIZE {
		flag := _ct_eq_u32(u32(m), index)
		vflag := flag
		mask0 := u64(intrinsics.volatile_load((^int)(&vflag))) + ~u64(0)
		_fe_cmov2_mask(&r.x, &pre[m].x, &r.y, &pre[m].y, mask0)
	}
	neg_y: Fe = ---
	fe_negate(&neg_y, &r.y, 1)
	fe_cmov(&r.y, &neg_y, negative)
}

// Compute r = q*A in constant time in the scalar q. a must not be infinity
// for constant-time behavior (checked here in variable time only on public a).
// Bounds: pre_a/pre_a_lam are fixed 16-entry tables; i and m loops stay inside;
// group*5 offsets stay below 130, within the 256-bit scalar.
ecmult_const :: proc "contextless" (r: ^Gej, a: ^Ge, q: ^Sc) #no_bounds_check {
	s, v1, v2: Sc = ---, ---, ---
	pre_a, pre_a_lam: [ECMULT_CONST_TABLE_SIZE]Ge = ---, ---
	global_z: Fe = ---
	t: Ge = ---

	if ge_is_infinity(a) {
		gej_set_infinity(r)
		return
	}

	// s = (q + K)/2 mod n, then split and offset both halves to [0, 2^129).
	k := ECMULT_CONST_K
	offset := ECMULT_CONST_S_OFFSET
	_ = sc_add(&s, q, &k)
	sc_half(&s, &s)
	sc_split_lambda(&v1, &v2, &s)
	_ = sc_add(&v1, &v1, &offset)
	_ = sc_add(&v2, &v2, &offset)

	// Odd multiples of A and lambda*A on the effective-affine isomorphic curve.
	gej_set_ge(r, a)
	ecmult_const_odd_multiples_table_globalz(&pre_a, &global_z, r)
	for i in 0 ..< ECMULT_CONST_TABLE_SIZE {
		ge_mul_lambda(&pre_a_lam[i], &pre_a[i])
	}

	// Process 5-bit signed groups from the top of both scalars.
	for group := ECMULT_CONST_GROUPS - 1; group >= 0; group -= 1 {
		bits1 := sc_get_bits_var(&v1, uint(group * ECMULT_CONST_GROUP_SIZE), uint(ECMULT_CONST_GROUP_SIZE))
		bits2 := sc_get_bits_var(&v2, uint(group * ECMULT_CONST_GROUP_SIZE), uint(ECMULT_CONST_GROUP_SIZE))
		_ecmult_const_table_get_ge(&t, &pre_a, bits1)
		if group == ECMULT_CONST_GROUPS - 1 {
			gej_set_ge(r, &t)
		} else {
			for _ in 0 ..< ECMULT_CONST_GROUP_SIZE {
				gej_double(r, r)
			}
			gej_add_ge(r, r, &t)
		}
		_ecmult_const_table_get_ge(&t, &pre_a_lam, bits2)
		gej_add_ge(r, r, &t)
	}

	// Map the effective-affine result back to secp256k1.
	fe_mul(&r.z, &r.z, &global_z)
	sc_clear(&s)
	sc_clear(&v1)
	sc_clear(&v2)
}
