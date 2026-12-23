package nsecp256k1

import "core:testing"


@(private)
_test_rng_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	state^ = x
	return x * 0x2545F4914F6CDD1D
}

@(private)
_test_rng_scalar :: proc(state: ^u64) -> Sc {
	bytes: [32]u8
	for i in 0 ..< 4 {
		v := state^
		v ~= v >> 12
		v ~= v << 25
		v ~= v >> 27
		state^ = v
		v *= 0x2545F4914F6CDD1D
		for j in 0 ..< 8 {
			bytes[i * 8 + j] = u8(v >> uint(56 - 8 * j))
		}
	}
	s: Sc
	_ = sc_set_b32(&s, &bytes)
	return s
}

@(private)
_test_rng_fe :: proc(state: ^u64) -> Fe {
	bytes: [32]u8
	for i in 0 ..< 4 {
		v := _test_rng_next(state)
		for j in 0 ..< 8 {
			bytes[i * 8 + j] = u8(v >> uint(56 - 8 * j))
		}
	}
	f: Fe
	fe_set_b32_mod(&f, &bytes)
	return f
}

@(private)
_test_gej_equal :: proc(a, b: ^Gej) -> bool {
	if a.infinity != b.infinity {
		return false
	}
	if a.infinity {
		return true
	}
	z1sq, z2sq, z1cu, z2cu, lx, rx, ly, ry: Fe
	fe_sqr(&z1sq, &a.z)
	fe_sqr(&z2sq, &b.z)
	fe_mul(&lx, &a.x, &z2sq)
	fe_mul(&rx, &b.x, &z1sq)
	fe_mul(&z1cu, &z1sq, &a.z)
	fe_mul(&z2cu, &z2sq, &b.z)
	fe_mul(&ly, &a.y, &z2cu)
	fe_mul(&ry, &b.y, &z1cu)
	return fe_equal(&lx, &rx) && fe_equal(&ly, &ry)
}

@(private)
_test_expect_gej_equal :: proc(t: ^testing.T, a, b: ^Gej, msg: string) {
	if !testing.expect(t, _test_gej_equal(a, b), msg) {
		testing.fail_now(t, msg)
	}
}

@(private)
_test_compute_odd_table :: proc(
	table: ^[ECMULT_TABLE_SIZE_G]Ge_Storage,
	gen: ^Gej,
) {
	gj := gen^
	ge, dgen: Ge
	ge_set_gej_var(&ge, &gj)
	ge_to_storage(&table[0], &ge)
	gej_double_var(&gj, gen, nil)
	ge_set_gej_var(&dgen, &gj)
	for j in 1 ..< ECMULT_TABLE_SIZE_G {
		gej_set_ge(&gj, &ge)
		gej_add_ge_var(&gj, &gj, &dgen, nil)
		ge_set_gej_var(&ge, &gj)
		ge_to_storage(&table[j], &ge)
	}
}

@(test)
test_ecmult_tables_recomputed_from_g :: proc(t: ^testing.T) {
	g := GE_G
	gj: Gej
	gej_set_ge(&gj, &g)

	pre_g: [ECMULT_TABLE_SIZE_G]Ge_Storage
	_test_compute_odd_table(&pre_g, &gj)
	for i in 0 ..< ECMULT_TABLE_SIZE_G {
		testing.expect(t, pre_g[i].x.n == ECMULT_PRE_G[i].x.n, "ECMULT_PRE_G x mismatch")
		testing.expect(t, pre_g[i].y.n == ECMULT_PRE_G[i].y.n, "ECMULT_PRE_G y mismatch")
	}

	for _ in 0 ..< 128 {
		gej_double_var(&gj, &gj, nil)
	}
	pre_g_128: [ECMULT_TABLE_SIZE_G]Ge_Storage
	_test_compute_odd_table(&pre_g_128, &gj)
	for i in 0 ..< ECMULT_TABLE_SIZE_G {
		testing.expect(t, pre_g_128[i].x.n == ECMULT_PRE_G_128[i].x.n, "ECMULT_PRE_G_128 x mismatch")
		testing.expect(t, pre_g_128[i].y.n == ECMULT_PRE_G_128[i].y.n, "ECMULT_PRE_G_128 y mismatch")
	}
}

@(test)
test_ecmult_reference_edges :: proc(t: ^testing.T) {
	g := GE_G
	ref_g := _ref_from_ge(&g)
	gj_g: Gej
	gej_set_ge(&gj_g, &g)

	seven := Sc{d = {7, 0, 0, 0}}
	aj := _test_scalar_mul_ladder(&g, seven)
	a_ge: Ge
	ge_set_gej_var(&a_ge, &aj)
	ref_a := _ref_from_ge(&a_ge)
	three := Sc{d = {3, 0, 0, 0}}
	ref_3g := _ref_scalar_mul(ref_g, three)

	ctx: Ecmult_Gen_Context
	ecmult_gen_context_init(&ctx)
	bctx: Ecmult_Gen_Context
	blind := Sc{d = {0x123456789ABCDEF0, 0x0F1E2D3C4B5A6978, 0, 0}}
	proj: Fe
	fe_set_int(&proj, 5)
	ecmult_gen_blind(&bctx, &blind, &proj)

	for k in _test_edge_scalars() {
		kc := k
		want_g := _ref_scalar_mul(ref_g, k)
		want_a := _ref_scalar_mul(ref_a, k)

		r_const: Gej
		ecmult_const(&r_const, &g, &kc)
		_ref_expect_gej(t, &r_const, want_g, "ecmult_const reference mismatch")

		r_var: Gej
		ecmult(&r_var, &gj_g, &kc, nil)
		_ref_expect_gej(t, &r_var, want_g, "ecmult A=G reference mismatch")

		r_gen: Gej
		ecmult_gen(&ctx, &r_gen, &kc)
		_ref_expect_gej(t, &r_gen, want_g, "ecmult_gen unblinded reference mismatch")

		r_genb: Gej
		ecmult_gen(&bctx, &r_genb, &kc)
		_ref_expect_gej(t, &r_genb, want_g, "ecmult_gen blinded reference mismatch")

		want_comb := _ref_point_add(want_a, ref_3g)
		r_comb: Gej
		ecmult(&r_comb, &aj, &kc, &three)
		_ref_expect_gej(t, &r_comb, want_comb, "ecmult combined reference mismatch")

		r_a: Gej
		ecmult(&r_a, &aj, &kc, nil)
		_ref_expect_gej(t, &r_a, want_a, "ecmult A reference mismatch")
	}

	// Infinity and nil/zero scalar paths.
	zero := SC_ZERO
	one := SC_ONE
	got: Gej
	ecmult(&got, &gj_g, &zero, nil)
	_ref_expect_inf(t, &got, "ecmult zero scalar must be infinity")

	ecmult(&got, &gj_g, &zero, &one)
	_ref_expect_gej(t, &got, ref_g, "ecmult 0*A + 1*G mismatch")

	zeroj: Gej
	gej_set_infinity(&zeroj)
	ecmult(&got, &zeroj, &one, &one)
	_ref_expect_gej(t, &got, ref_g, "ecmult infinity A + G mismatch")

	ecmult(&got, &aj, &one, &zero)
	_ref_expect_gej(t, &got, ref_a, "ecmult A + 0*G mismatch")
}

@(test)
test_ecmult_agreement_2000_random :: proc(t: ^testing.T) {
	g := GE_G
	gj_g: Gej
	gej_set_ge(&gj_g, &g)
	ctx: Ecmult_Gen_Context
	ecmult_gen_context_init(&ctx)
	bctx: Ecmult_Gen_Context
	state: u64 = 0xBADC0FFEE1234567

	for round in 0 ..< 2000 {
		if round % 250 == 0 {
			blind := _test_rng_scalar(&state)
			if sc_is_zero(&blind) {
				blind = SC_ONE
			}
			proj := _test_rng_fe(&state)
			if fe_normalizes_to_zero(&proj) {
				fe_set_int(&proj, 1)
			}
			ecmult_gen_blind(&bctx, &blind, &proj)
		}
		k := _test_rng_scalar(&state)
		kc := k

		r_const: Gej
		ecmult_const(&r_const, &g, &kc)
		r_var: Gej
		ecmult(&r_var, &gj_g, &kc, nil)
		r_gen: Gej
		ecmult_gen(&ctx, &r_gen, &kc)
		r_genb: Gej
		ecmult_gen(&bctx, &r_genb, &kc)

		_test_expect_gej_equal(t, &r_var, &r_const, "ecmult vs ecmult_const random mismatch")
		_test_expect_gej_equal(t, &r_gen, &r_const, "ecmult_gen vs ecmult_const random mismatch")
		_test_expect_gej_equal(t, &r_genb, &r_const, "blinded ecmult_gen vs ecmult_const random mismatch")
	}
}
