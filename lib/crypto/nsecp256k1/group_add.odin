// Group addition and doubling formulas.
// Port of the point formulas in group_impl.h (except batch conversions).
package nsecp256k1

import "base:intrinsics"

// Double Jacobian point a into r. Constant time; r may alias a.
gej_double :: proc "contextless" (r, a: ^Gej) {
	// Operations: 3 mul, 4 sqr, 8 add/half/mul_int/negate.
	l, s, t: Fe = ---, ---, ---
	r.infinity = a.infinity

	// Formula used:
	// L = (3/2) * X1^2
	// S = Y1^2
	// T = -X1*S
	// X3 = L^2 + 2*T
	// Y3 = -(L*(X3 + T) + S^2)
	// Z3 = Y1*Z1
	fe_mul(&r.z, &a.z, &a.y) /* Z3 = Y1*Z1 (1) */
	fe_sqr(&s, &a.y)         /* S = Y1^2 (1) */
	fe_sqr(&l, &a.x)         /* L = X1^2 (1) */
	fe_mul_int(&l, 3)        /* L = 3*X1^2 (3) */
	fe_half(&l)              /* L = 3/2*X1^2 (2) */
	fe_negate(&t, &s, 1)     /* T = -S (2) */
	fe_mul(&t, &t, &a.x)     /* T = -X1*S (1) */
	fe_sqr(&r.x, &l)         /* X3 = L^2 (1) */
	fe_add(&r.x, &t)         /* X3 = L^2 + T (2) */
	fe_add(&r.x, &t)         /* X3 = L^2 + 2*T (3) */
	fe_sqr(&s, &s)           /* S' = S^2 (1) */
	fe_add(&t, &r.x)         /* T' = X3 + T (4) */
	fe_mul(&r.y, &t, &l)     /* Y3 = L*(X3 + T) (1) */
	fe_add(&r.y, &s)         /* Y3 = L*(X3 + T) + S^2 (2) */
	fe_negate(&r.y, &r.y, 2) /* Y3 = -(L*(X3 + T) + S^2) (3) */
}

// Double Jacobian point a into r in variable time; optionally report z ratio.
gej_double_var :: proc "contextless" (r, a: ^Gej, rzr: ^Fe) {
	if a.infinity {
		gej_set_infinity(r)
		if rzr != nil {
			fe_set_int(rzr, 1)
		}
		return
	}
	if rzr != nil {
		rzr^ = a.y
		fe_normalize_weak(rzr)
	}
	gej_double(r, a)
}

// Add Jacobian a and b into r in variable time; optionally report z ratio.
gej_add_var :: proc "contextless" (r, a, b: ^Gej, rzr: ^Fe) {
	/* 12 mul, 4 sqr, 11 add/negate/normalizes_to_zero (ignoring special cases) */
	z22, z12, u1, u2, s1, s2, h, i, h2, h3, t: Fe = ---, ---, ---, ---, ---, ---, ---, ---, ---, ---, ---
	if a.infinity {
		r^ = b^
		return
	}
	if b.infinity {
		if rzr != nil {
			fe_set_int(rzr, 1)
		}
		r^ = a^
		return
	}
	fe_sqr(&z22, &b.z)
	fe_sqr(&z12, &a.z)
	fe_mul(&u1, &a.x, &z22)
	fe_mul(&u2, &b.x, &z12)
	fe_mul(&s1, &a.y, &z22)
	fe_mul(&s1, &s1, &b.z)
	fe_mul(&s2, &b.y, &z12)
	fe_mul(&s2, &s2, &a.z)
	fe_negate(&h, &u1, 1)
	fe_add(&h, &u2)
	fe_negate(&i, &s2, 1)
	fe_add(&i, &s1)
	if fe_normalizes_to_zero_var(&h) {
		if fe_normalizes_to_zero_var(&i) {
			gej_double_var(r, a, rzr)
		} else {
			if rzr != nil {
				fe_set_int(rzr, 0)
			}
			gej_set_infinity(r)
		}
		return
	}
	r.infinity = false
	fe_mul(&t, &h, &b.z)
	if rzr != nil {
		rzr^ = t
	}
	fe_mul(&r.z, &a.z, &t)
	fe_sqr(&h2, &h)
	fe_negate(&h2, &h2, 1)
	fe_mul(&h3, &h2, &h)
	fe_mul(&t, &u1, &h2)
	fe_sqr(&r.x, &i)
	fe_add(&r.x, &h3)
	fe_add(&r.x, &t)
	fe_add(&r.x, &t)
	fe_add(&t, &r.x)
	fe_mul(&r.y, &t, &i)
	fe_mul(&h3, &h3, &s1)
	fe_add(&r.y, &h3)
}

// Add Jacobian a and affine b into r in variable time; optionally report z ratio.
gej_add_ge_var :: proc "contextless" (r, a: ^Gej, b: ^Ge, rzr: ^Fe) {
	/* Operations: 8 mul, 3 sqr, 11 add/negate/normalizes_to_zero (ignoring special cases) */
	z12, u1, u2, s1, s2, h, i, h2, h3, t: Fe = ---, ---, ---, ---, ---, ---, ---, ---, ---, ---
	if a.infinity {
		gej_set_ge(r, b)
		return
	}
	if b.infinity {
		if rzr != nil {
			fe_set_int(rzr, 1)
		}
		r^ = a^
		return
	}
	fe_sqr(&z12, &a.z)
	u1 = a.x
	fe_mul(&u2, &b.x, &z12)
	s1 = a.y
	fe_mul(&s2, &b.y, &z12)
	fe_mul(&s2, &s2, &a.z)
	fe_negate(&h, &u1, GEJ_X_MAGNITUDE_MAX)
	fe_add(&h, &u2)
	fe_negate(&i, &s2, 1)
	fe_add(&i, &s1)
	if fe_normalizes_to_zero_var(&h) {
		if fe_normalizes_to_zero_var(&i) {
			gej_double_var(r, a, rzr)
		} else {
			if rzr != nil {
				fe_set_int(rzr, 0)
			}
			gej_set_infinity(r)
		}
		return
	}
	r.infinity = false
	if rzr != nil {
		rzr^ = h
	}
	fe_mul(&r.z, &a.z, &h)
	fe_sqr(&h2, &h)
	fe_negate(&h2, &h2, 1)
	fe_mul(&h3, &h2, &h)
	fe_mul(&t, &u1, &h2)
	fe_sqr(&r.x, &i)
	fe_add(&r.x, &h3)
	fe_add(&r.x, &t)
	fe_add(&r.x, &t)
	fe_add(&t, &r.x)
	fe_mul(&r.y, &t, &i)
	fe_mul(&h3, &h3, &s1)
	fe_add(&r.y, &h3)
}

// Add Jacobian a and affine b scaled by inverse bzinv into r (variable time).
gej_add_zinv_var :: proc "contextless" (r, a: ^Gej, b: ^Ge, bzinv: ^Fe) {
	/* Operations: 9 mul, 3 sqr, 11 add/negate/normalizes_to_zero (ignoring special cases) */
	az, z12, u1, u2, s1, s2, h, i, h2, h3, t: Fe = ---, ---, ---, ---, ---, ---, ---, ---, ---, ---, ---
	if a.infinity {
		bzinv2, bzinv3: Fe = ---, ---
		r.infinity = b.infinity
		fe_sqr(&bzinv2, bzinv)
		fe_mul(&bzinv3, &bzinv2, bzinv)
		fe_mul(&r.x, &b.x, &bzinv2)
		fe_mul(&r.y, &b.y, &bzinv3)
		fe_set_int(&r.z, 1)
		return
	}
	if b.infinity {
		r^ = a^
		return
	}
	// Work on the isomorphic curve where b has effective z = 1.
	fe_mul(&az, &a.z, bzinv)
	fe_sqr(&z12, &az)
	u1 = a.x
	fe_mul(&u2, &b.x, &z12)
	s1 = a.y
	fe_mul(&s2, &b.y, &z12)
	fe_mul(&s2, &s2, &az)
	fe_negate(&h, &u1, GEJ_X_MAGNITUDE_MAX)
	fe_add(&h, &u2)
	fe_negate(&i, &s2, 1)
	fe_add(&i, &s1)
	if fe_normalizes_to_zero_var(&h) {
		if fe_normalizes_to_zero_var(&i) {
			gej_double_var(r, a, nil)
		} else {
			gej_set_infinity(r)
		}
		return
	}
	r.infinity = false
	fe_mul(&r.z, &a.z, &h)
	fe_sqr(&h2, &h)
	fe_negate(&h2, &h2, 1)
	fe_mul(&h3, &h2, &h)
	fe_mul(&t, &u1, &h2)
	fe_sqr(&r.x, &i)
	fe_add(&r.x, &h3)
	fe_add(&r.x, &t)
	fe_add(&r.x, &t)
	fe_add(&t, &r.x)
	fe_mul(&r.y, &t, &i)
	fe_mul(&h3, &h3, &s1)
	fe_add(&r.y, &h3)
}

// Add Jacobian a and affine b into r using the complete unified formula.
// Constant time in a and b except for the public infinity flags of a; r may
// alias a. b must not be infinity.
gej_add_ge :: proc "contextless" (r, a: ^Gej, b: ^Ge) {
	/* Operations: 7 mul, 5 sqr, 21 add/cmov/half/mul_int/negate/normalizes_to_zero */
	zz, u1, u2, s1, s2, t, tt, m, n, q, rr: Fe = ---, ---, ---, ---, ---, ---, ---, ---, ---, ---, ---
	m_alt, rr_alt: Fe = ---, ---
	a_inf := int(a.infinity)

	/* In:
	 *    Eric Brier and Marc Joye, Weierstrass Elliptic Curves and Side-Channel Attacks.
	 *    In D. Naccache and P. Paillier, Eds., Public Key Cryptography, vol. 2274 of Lecture Notes in Computer Science, pages 335-345. Springer-Verlag, 2002.
	 * we find as solution for a unified addition/doubling formula:
	 *    lambda = ((x1 + x2)^2 - x1 * x2 + a) / (y1 + y2), with a = 0 for secp256k1's curve equation.
	 *    x3 = lambda^2 - (x1 + x2)
	 *    2*y3 = lambda * (x1 + x2 - 2 * x3) - (y1 + y2).
	 *
	 * Substituting x_i = Xi / Zi^2 and yi = Yi / Zi^3, for i=1,2,3, gives:
	 *    U1 = X1*Z2^2, U2 = X2*Z1^2
	 *    S1 = Y1*Z2^3, S2 = Y2*Z1^3
	 *    Z = Z1*Z2
	 *    T = U1+U2
	 *    M = S1+S2
	 *    Q = -T*M^2
	 *    R = T^2-U1*U2
	 *    X3 = R^2+Q
	 *    Y3 = -(R*(2*X3+Q)+M^4)/2
	 *    Z3 = M*Z
	 * (Note that the paper uses xi = Xi / Zi and yi = Yi / Zi instead.)
	 *
	 * This formula has the benefit of being the same for both addition and
	 * doubling. It breaks down when a point is infinity or y1 = -y2; those
	 * cases are handled by the cmovs below.
	 */

	fe_sqr(&zz, &a.z) /* z = Z1^2 */
	u1 = a.x /* u1 = U1 = X1*Z2^2 (GEJ_X_M) */
	fe_mul(&u2, &b.x, &zz) /* u2 = U2 = X2*Z1^2 (1) */
	s1 = a.y /* s1 = S1 = Y1*Z2^3 (GEJ_Y_M) */
	fe_mul(&s2, &b.y, &zz) /* s2 = Y2*Z1^2 (1) */
	fe_mul(&s2, &s2, &a.z) /* s2 = S2 = Y2*Z1^3 (1) */
	t = u1
	fe_add(&t, &u2) /* t = T = U1+U2 (GEJ_X_M+1) */
	m = s1
	fe_add(&m, &s2) /* m = M = S1+S2 (GEJ_Y_M+1) */
	fe_sqr(&rr, &t) /* rr = T^2 (1) */
	fe_negate(&m_alt, &u2, 1) /* Malt = -X2*Z1^2 (2) */
	fe_mul(&tt, &u1, &m_alt) /* tt = -U1*U2 (1) */
	fe_add(&rr, &tt) /* rr = R = T^2-U1*U2 (2) */

	// If lambda = R/M = R/0 we have a problem (except when Z=0, specialized later).
	degenerate := int(fe_normalizes_to_zero(&m))
	// Alternate slope (y1 - y2)/(x1 - x2) is defined when M == 0 and x1 != x2.
	rr_alt = s1
	fe_mul_int(&rr_alt, 2) /* rr_alt = Y1*Z2^3 - Y2*Z1^3 (GEJ_Y_M*2) */
	fe_add(&m_alt, &u1) /* Malt = X1*Z2^2 - X2*Z1^2 (GEJ_X_M+2) */

	flag := 1 - degenerate
	vflag := flag
	mask0 := u64(intrinsics.volatile_load((^int)(&vflag))) + ~u64(0)
	_fe_cmov_mask(&rr_alt, &rr, mask0) /* rr_alt (GEJ_Y_M*2) */
	_fe_cmov_mask(&m_alt, &m, mask0) /* m_alt (GEJ_X_M+2) */
	/* Now Ralt / Malt = lambda and is guaranteed not to be 0. */
	fe_sqr(&n, &m_alt) /* n = Malt^2 (1) */
	fe_negate(&q, &t, GEJ_X_MAGNITUDE_MAX + 1) /* q = -T (GEJ_X_M+2) */
	fe_mul(&q, &q, &n) /* q = Q = -T*Malt^2 (1) */
	/* Either M == Malt or M == 0, so M^3 * Malt is Malt^4 or zero. */
	fe_sqr(&n, &n) /* n = Malt^4 (1) */
	_fe_cmov_mask(&n, &m, ~mask0) /* n = M^3 * Malt (GEJ_Y_M+1) */
	fe_sqr(&t, &rr_alt) /* t = Ralt^2 (1) */
	fe_mul(&r.z, &a.z, &m_alt) /* r->z = Z3 = Malt*Z (1) */
	fe_add(&t, &q) /* t = Ralt^2 + Q (2) */
	r.x = t /* r->x = X3 = Ralt^2 + Q (2) */
	fe_mul_int(&t, 2) /* t = 2*X3 (4) */
	fe_add(&t, &q) /* t = 2*X3 + Q (5) */
	fe_mul(&t, &t, &rr_alt) /* t = Ralt*(2*X3 + Q) (1) */
	fe_add(&t, &n) /* t = Ralt*(2*X3 + Q) + M^3*Malt (GEJ_Y_M+2) */
	fe_negate(&r.y, &t, GEJ_Y_MAGNITUDE_MAX + 2) /* r->y = -(Ralt*(2*X3 + Q) + M^3*Malt) (GEJ_Y_M+3) */
	fe_half(&r.y) /* r->y = Y3 = -.../2 ((GEJ_Y_M+3)/2 + 1) */

	// In case a->infinity == 1, replace r with (b->x, b->y, 1).
	fe_one := FE_ONE
	vfinf := a_inf
	minf := u64(intrinsics.volatile_load((^int)(&vfinf))) + ~u64(0)
	_fe_cmov_mask(&r.x, &b.x, minf)
	_fe_cmov_mask(&r.y, &b.y, minf)
	_fe_cmov_mask(&r.z, &fe_one, minf)

	// r->z is zero exactly when the sum is infinity (including a = -b).
	r.infinity = fe_normalizes_to_zero(&r.z)
}
