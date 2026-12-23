// Double scalar multiplication R = na*A + ng*G with GLV endomorphism and
// wNAF (single point, no scratch space). Port of ecmult.h and the single-point
// part of ecmult_impl.h.
package nsecp256k1

// Build setting: window size used for the precomputed odd multiples of G.
NSECP_ECMULT_WINDOW :: #config(NSECP_ECMULT_WINDOW, 8)

#assert(NSECP_ECMULT_WINDOW >= 2 && NSECP_ECMULT_WINDOW <= 24, "NSECP_ECMULT_WINDOW must be in [2, 24]")

// Fixed wNAF window for the variable point A.
ECMULT_WINDOW_A :: 5
ECMULT_TABLE_SIZE_A :: 1 << (ECMULT_WINDOW_A - 2)
ECMULT_TABLE_SIZE_G :: 1 << (NSECP_ECMULT_WINDOW - 2)

// Bounds: caller arrays pre_a and zr have at least n entries; all indices stay
// in 0..n-1. a must not be infinity.
ecmult_odd_multiples_table :: proc "contextless" (
	n: int,
	pre_a: []Ge,
	zr: []Fe,
	z: ^Fe,
	a: ^Gej,
) #no_bounds_check {
	d, ai: Gej = ---, ---
	d_ge: Ge = ---
	gej_double_var(&d, a, nil)
	// Work on an isomorphic curve where d is affine (d.z folded into the z ratio).
	ge_set_xy(&d_ge, &d.x, &d.y)
	ge_set_gej_zinv(&pre_a[0], a, &d.z)
	gej_set_ge(&ai, &pre_a[0])
	ai.z = a.z
	zr[0] = d.z
	for i in 1 ..< n {
		gej_add_ge_var(&ai, &ai, &d_ge, &zr[i])
		ge_set_xy(&pre_a[i], &ai.x, &ai.y)
	}
	fe_mul(z, &ai.z, &d.z)
}

// Bounds: pre has at least (1 << (w - 2)) entries; n is an odd digit chosen
// from that table range by the wNAF encoder.
ecmult_table_get_ge :: #force_inline proc "contextless" (
	r: ^Ge,
	pre: []Ge,
	n: int,
	w: int,
) #no_bounds_check {
	if n > 0 {
		r^ = pre[(n - 1) / 2]
	} else {
		r^ = pre[(-n - 1) / 2]
		fe_negate(&r.y, &r.y, 1)
	}
}

// Bounds: pre and x have at least (1 << (w - 2)) entries.
ecmult_table_get_ge_lambda :: #force_inline proc "contextless" (
	r: ^Ge,
	pre: []Ge,
	x: []Fe,
	n: int,
	w: int,
) #no_bounds_check {
	if n > 0 {
		ge_set_xy(r, &x[(n - 1) / 2], &pre[(n - 1) / 2].y)
	} else {
		ge_set_xy(r, &x[(-n - 1) / 2], &pre[(-n - 1) / 2].y)
		fe_negate(&r.y, &r.y, 1)
	}
}

// Bounds: pre has at least (1 << (w - 2)) entries.
ecmult_table_get_ge_storage :: #force_inline proc "contextless" (
	r: ^Ge,
	pre: []Ge_Storage,
	n: int,
	w: int,
) #no_bounds_check {
	if n > 0 {
		ge_from_storage(r, &pre[(n - 1) / 2])
	} else {
		ge_from_storage(r, &pre[(-n - 1) / 2])
		fe_negate(&r.y, &r.y, 1)
	}
}

// Convert scalar a to wNAF digits in wnaf[0..<len]; returns highest set bit + 1.
// Bounds: len <= 256 and len(wnaf) >= len; 2 <= w <= 31. Variable time in a.
ecmult_wnaf :: proc "contextless" (wnaf: []int, len: int, a: ^Sc, w: int) -> int #no_bounds_check {
	s := a^
	last_set_bit := -1
	sign := 1
	carry := 0
	for bit in 0 ..< len {
		wnaf[bit] = 0
	}
	if (sc_get_bits_limb32(&s, 255, 1) & 1) != 0 {
		sc_negate(&s, &s)
		sign = -1
	}
	bit := 0
	for bit < len {
		if int(sc_get_bits_limb32(&s, uint(bit), 1)) == carry {
			bit += 1
			continue
		}
		now := w
		if now > len - bit {
			now = len - bit
		}
		word := int(sc_get_bits_var(&s, uint(bit), uint(now))) + carry
		carry = (word >> uint(w - 1)) & 1
		word -= carry << uint(w)
		wnaf[bit] = sign * word
		last_set_bit = bit
		bit += now
	}
	sc_clear(&s)
	return last_set_bit + 1
}

// Compute r = na*A + ng*G in variable time. ng may be nil.
// Bounds: pre_a/aux are fixed 8-entry tables indexed by wNAF digits (window 5,
// index 0..7); wnaf arrays are [129]int read at i < bits <= 129; the G storage
// tables have (1 << (w - 2)) entries and digits stay in [-2^(w-1)+1, 2^(w-1)-1].
ecmult :: proc "contextless" (r: ^Gej, a: ^Gej, na: ^Sc, ng: ^Sc) #no_bounds_check {
	pre_a: [ECMULT_TABLE_SIZE_A]Ge = ---
	aux: [ECMULT_TABLE_SIZE_A]Fe = ---
	na_1, na_lam: Sc = ---, ---
	ng_1, ng_128: Sc = ---, ---
	wnaf_na_1, wnaf_na_lam: [129]int = ---, ---
	wnaf_ng_1, wnaf_ng_128: [129]int = ---, ---
	Z: Fe = ---
	tmpa: Ge = ---
	bits_na_1, bits_na_lam := 0, 0
	bits_ng_1, bits_ng_128 := 0, 0
	bits := 0
	active := false

	fe_set_int(&Z, 1)

	if !sc_is_zero(na) && !gej_is_infinity(a) {
		active = true
		sc_split_lambda(&na_1, &na_lam, na)
		bits_na_1 = ecmult_wnaf(wnaf_na_1[:], 129, &na_1, ECMULT_WINDOW_A)
		bits_na_lam = ecmult_wnaf(wnaf_na_lam[:], 129, &na_lam, ECMULT_WINDOW_A)
		if bits_na_1 > bits {
			bits = bits_na_1
		}
		if bits_na_lam > bits {
			bits = bits_na_lam
		}
		// Build the odd multiples table of a; no prior point so no rescaling.
		tmp := a^
		ecmult_odd_multiples_table(ECMULT_TABLE_SIZE_A, pre_a[:], aux[:], &Z, &tmp)
		ge_table_set_globalz(ECMULT_TABLE_SIZE_A, pre_a[:], aux[:])
		// aux now holds x*beta for the lambda-split point lookups.
		beta := FE_BETA
		for j in 0 ..< ECMULT_TABLE_SIZE_A {
			fe_mul(&aux[j], &pre_a[j].x, &beta)
		}
	}

	if ng != nil {
		sc_split_128(&ng_1, &ng_128, ng)
		bits_ng_1 = ecmult_wnaf(wnaf_ng_1[:], 129, &ng_1, NSECP_ECMULT_WINDOW)
		bits_ng_128 = ecmult_wnaf(wnaf_ng_128[:], 129, &ng_128, NSECP_ECMULT_WINDOW)
		if bits_ng_1 > bits {
			bits = bits_ng_1
		}
		if bits_ng_128 > bits {
			bits = bits_ng_128
		}
	}

	gej_set_infinity(r)
	for i := bits - 1; i >= 0; i -= 1 {
		gej_double_var(r, r, nil)
		if active {
			if i < bits_na_1 {
				n := wnaf_na_1[i]
				if n != 0 {
					ecmult_table_get_ge(&tmpa, pre_a[:], n, ECMULT_WINDOW_A)
					gej_add_ge_var(r, r, &tmpa, nil)
				}
			}
			if i < bits_na_lam {
				n := wnaf_na_lam[i]
				if n != 0 {
					ecmult_table_get_ge_lambda(&tmpa, pre_a[:], aux[:], n, ECMULT_WINDOW_A)
					gej_add_ge_var(r, r, &tmpa, nil)
				}
			}
		}
		if ng != nil {
			if i < bits_ng_1 {
				n := wnaf_ng_1[i]
				if n != 0 {
					ecmult_table_get_ge_storage(&tmpa, ECMULT_PRE_G[:], n, NSECP_ECMULT_WINDOW)
					gej_add_zinv_var(r, r, &tmpa, &Z)
				}
			}
			if i < bits_ng_128 {
				n := wnaf_ng_128[i]
				if n != 0 {
					ecmult_table_get_ge_storage(&tmpa, ECMULT_PRE_G_128[:], n, NSECP_ECMULT_WINDOW)
					gej_add_zinv_var(r, r, &tmpa, &Z)
				}
			}
		}
	}

	if !gej_is_infinity(r) {
		fe_mul(&r.z, &r.z, &Z)
	}
	sc_clear(&na_1)
	sc_clear(&na_lam)
	sc_clear(&ng_1)
	sc_clear(&ng_128)
}
