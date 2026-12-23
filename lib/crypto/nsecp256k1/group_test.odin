package nsecp256k1

import "core:testing"

@(test)
test_group_reference_and_conversions :: proc(t: ^testing.T) {
	g := GE_G
	ref_g := _ref_from_ge(&g)
	// G is on y^2 = x^3 + 7.
	y2 := _ref_mul(ref_g.y, ref_g.y)
	x3 := _ref_mul(_ref_mul(ref_g.x, ref_g.x), ref_g.x)
	x3 = _ref_add(x3, Ref_Fp{7, 0, 0, 0})
	testing.expect(t, _ref_eq(y2, x3), "reference G is not on the curve")
	testing.expect(t, ge_is_valid_var(&g), "ge_is_valid_var rejects G")

	// ge_set_xo_var recovers G and -G.
	x := g.x
	odd_g := int(fe_is_odd(&g.y))
	rec: Ge
	ok := ge_set_xo_var(&rec, &x, odd_g)
	testing.expect(t, ok, "ge_set_xo_var rejected valid x")
	_ref_expect_ge(t, &rec, ref_g, "ge_set_xo_var parity mismatch")
	ok2 := ge_set_xo_var(&rec, &x, 1 - odd_g)
	testing.expect(t, ok2, "ge_set_xo_var rejected opposite parity")
	_ref_expect_ge(t, &rec, _ref_point_neg(ref_g), "ge_set_xo_var negated mismatch")

	// Storage round trip.
	st: Ge_Storage
	ge_to_storage(&st, &g)
	back: Ge
	ge_from_storage(&back, &st)
	_ref_expect_ge(t, &back, ref_g, "ge_to_storage/ge_from_storage mismatch")
	testing.expect(t, size_of(Ge_Storage) == 64, "Ge_Storage is not 64 bytes")

	// Conversion between Jacobian and affine forms.
	gj: Gej
	gej_set_ge(&gj, &g)
	recovered: Ge
	ge_set_gej_var(&recovered, &gj)
	_ref_expect_ge(t, &recovered, ref_g, "gej_set_ge/ge_set_gej_var mismatch")
	gej_set_ge(&gj, &g)
	ge_set_gej(&recovered, &gj)
	_ref_expect_ge(t, &recovered, ref_g, "constant-time ge_set_gej mismatch")

	// Negation.
	neg: Ge
	ge_neg(&neg, &g)
	_ref_expect_ge(t, &neg, _ref_point_neg(ref_g), "ge_neg mismatch")
	gej_neg(&gj, &gj)
	_ref_expect_gej(t, &gj, _ref_point_neg(ref_g), "gej_neg mismatch")

	// Endomorphism lambda: x -> beta*x, y unchanged.
	lam_g: Ge
	ge_mul_lambda(&lam_g, &g)
	beta_fe := FE_BETA
	beta := _ref_from_fe(&beta_fe)
	lam_ref := Ref_Point{x = _ref_mul(ref_g.x, beta), y = ref_g.y}
	_ref_expect_ge(t, &lam_g, lam_ref, "ge_mul_lambda mismatch")

	// Rescaling a Jacobian point leaves its affine coordinates unchanged.
	scaled := gj
	s := _test_small_fe(7)
	gej_rescale(&scaled, &s)
	_ref_expect_gej(t, &scaled, _ref_from_gej(&gj), "gej_rescale changed affine point")
}

@(test)
test_group_add_edge_cases :: proc(t: ^testing.T) {
	g := GE_G
	ref_g := _ref_from_ge(&g)

	// P + P (doubling), P + (-P) (infinity), and P + infinity.
	for use_ct in ([2]bool{false, true}) {
		acc_a: Gej
		gej_set_ge(&acc_a, &g)
		if use_ct {
			gej_add_ge(&acc_a, &acc_a, &g)
		} else {
			gej_add_ge_var(&acc_a, &acc_a, &g, nil)
		}
		_ref_expect_gej(t, &acc_a, _ref_point_double(ref_g), "P + P mismatch")

		neg_g: Ge
		ge_neg(&neg_g, &g)
		acc_b: Gej
		gej_set_ge(&acc_b, &g)
		if use_ct {
			gej_add_ge(&acc_b, &acc_b, &neg_g)
		} else {
			gej_add_ge_var(&acc_b, &acc_b, &neg_g, nil)
		}
		_ref_expect_inf(t, &acc_b, "P + (-P) must be infinity")

		// Jacobian + Jacobian and Jacobian + affine infinity handling.
		a := Gej{}
		gej_set_ge(&a, &g)
		b := Gej{}
		gej_set_ge(&b, &neg_g)
		sum: Gej
		gej_add_var(&sum, &a, &b, nil)
		_ref_expect_inf(t, &sum, "gej_add_var P + (-P) must be infinity")
	}

	// a infinity + b in gej_add_ge.
	infj: Gej
	gej_set_infinity(&infj)
	res: Gej
	gej_add_ge(&res, &infj, &g)
	_ref_expect_gej(t, &res, ref_g, "infinity + G mismatch")

	// b infinity paths.
	gej_add_ge_var(&res, &infj, &g, nil)
	_ref_expect_gej(t, &res, ref_g, "gej_add_ge_var infinity + G mismatch")
	neg_inf_ge := Ge{infinity = true}
	gej_set_ge(&res, &g)
	gej_add_ge_var(&res, &res, &neg_inf_ge, nil)
	_ref_expect_gej(t, &res, ref_g, "gej_add_ge_var G + b-infinity mismatch")
	gej_set_ge(&res, &g)
	bj: Gej
	gej_set_infinity(&bj)
	gej_add_var(&res, &res, &bj, nil)
	_ref_expect_gej(t, &res, ref_g, "gej_add_var G + b-infinity mismatch")

	// Degenerate addition: P + (-lambda*P) has y1 = -y2 but x1 != x2.
	lam_g: Ge
	ge_mul_lambda(&lam_g, &g)
	neg_lam_g: Ge
	ge_neg(&neg_lam_g, &lam_g)
	ref_lam := _ref_point_neg(_ref_from_ge(&lam_g))
	want_deg := _ref_point_add(ref_g, ref_lam)
	gej_set_ge(&res, &g)
	gej_add_ge(&res, &res, &neg_lam_g)
	_ref_expect_gej(t, &res, want_deg, "gej_add_ge degenerate slope mismatch")
	gej_set_ge(&res, &g)
	gej_add_ge_var(&res, &res, &neg_lam_g, nil)
	_ref_expect_gej(t, &res, want_deg, "gej_add_ge_var degenerate slope mismatch")
	gj_lam: Gej
	gej_set_ge(&gj_lam, &neg_lam_g)
	gej_set_ge(&res, &g)
	gej_add_var(&res, &res, &gj_lam, nil)
	_ref_expect_gej(t, &res, want_deg, "gej_add_var degenerate slope mismatch")

	// P + lambda*P (regular addition).
	want_lam_add := _ref_point_add(ref_g, _ref_from_ge(&lam_g))
	gej_set_ge(&res, &g)
	gej_add_ge(&res, &res, &lam_g)
	_ref_expect_gej(t, &res, want_lam_add, "P + lambda*P mismatch")
}

@(test)
test_group_zinv_and_cmov :: proc(t: ^testing.T) {
	g := GE_G
	ref_g := _ref_from_ge(&g)
	infj: Gej
	gej_set_infinity(&infj)

	// gej_add_zinv_var: b is treated as Jacobian with z = 1/bzinv.
	a_gej: Gej
	gej_set_ge(&a_gej, &g)
	gej_double_var(&a_gej, &a_gej, nil)
	ref_a := _ref_from_gej(&a_gej)
	// Build an arbitrary affine b = 5*G and a nonzero bzinv.
	five_g: Gej
	gej_set_ge(&five_g, &g)
	gej_add_ge(&five_g, &five_g, &g)
	gej_double_var(&five_g, &five_g, nil)
	gej_add_ge(&five_g, &five_g, &g)
	b_ge: Ge
	ge_set_gej(&b_ge, &five_g)
	bzinv: Fe
	fe_set_int(&bzinv, 5)
	b_s := _ref_from_fe(&bzinv)
	b_s2 := _ref_mul(b_s, b_s)
	b_s3 := _ref_mul(b_s2, b_s)
	ref_b := _ref_from_ge(&b_ge)
	ref_b_scaled := Ref_Point{x = _ref_mul(ref_b.x, b_s2), y = _ref_mul(ref_b.y, b_s3)}
	want_zinv := _ref_point_add(ref_a, ref_b_scaled)

	zinv_res: Gej
	gej_add_zinv_var(&zinv_res, &a_gej, &b_ge, &bzinv)
	_ref_expect_gej(t, &zinv_res, want_zinv, "gej_add_zinv_var regular mismatch")

	zinv_inf: Gej
	gej_add_zinv_var(&zinv_inf, &infj, &b_ge, &bzinv)
	want_inf := Ref_Point{x = _ref_mul(ref_b.x, b_s2), y = _ref_mul(ref_b.y, b_s3)}
	_ref_expect_gej(t, &zinv_inf, want_inf, "gej_add_zinv_var infinity + b mismatch")

	// cmov helpers.
	cm_r := a_gej
	cm_a := zinv_res
	gej_cmov(&cm_r, &cm_a, 0)
	_ref_expect_gej(t, &cm_r, _ref_from_gej(&a_gej), "gej_cmov flag 0 mismatch")
	gej_cmov(&cm_r, &cm_a, 1)
	_ref_expect_gej(t, &cm_r, _ref_from_gej(&cm_a), "gej_cmov flag 1 mismatch")

	st_r: Ge_Storage
	ge_to_storage(&st_r, &g)
	st_a: Ge_Storage
	ge_to_storage(&st_a, &b_ge)
	ge_storage_cmov(&st_r, &st_a, 0)
	gx: Ge
	ge_from_storage(&gx, &st_r)
	_ref_expect_ge(t, &gx, ref_g, "ge_storage_cmov flag 0 mismatch")
	ge_storage_cmov(&st_r, &st_a, 1)
	ge_from_storage(&gx, &st_r)
	_ref_expect_ge(t, &gx, _ref_from_ge(&b_ge), "ge_storage_cmov flag 1 mismatch")
}

@(test)
test_group_scalar_mul_reference :: proc(t: ^testing.T) {
	g := GE_G
	ref_g := _ref_from_ge(&g)
	for k in _test_edge_scalars() {
		got := _test_scalar_mul_ladder(&g, k)
		want := _ref_scalar_mul(ref_g, k)
		_ref_expect_gej(t, &got, want, "scalar multiplication edge mismatch")
	}

	// Deterministic pseudo-random scalars reduced through sc_set_b32.
	state: u64 = 0xA11CE5EED1234567
	for _ in 0 ..< 8 {
		k := _test_rng_scalar(&state)
		got := _test_scalar_mul_ladder(&g, k)
		want := _ref_scalar_mul(ref_g, k)
		_ref_expect_gej(t, &got, want, "scalar multiplication random mismatch")
	}
}
