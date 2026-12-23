package nsecp256k1

import "core:testing"

@(test)
test_ecmult_const_reference_edges :: proc(t: ^testing.T) {
	g := GE_G
	ref_g := _ref_from_ge(&g)
	edges := _test_edge_scalars()
	for k in edges {
		kc := k
		got: Gej
		ecmult_const(&got, &g, &kc)
		want := _ref_scalar_mul(ref_g, k)
		_ref_expect_gej(t, &got, want, "ecmult_const edge reference mismatch")
	}

	// 0*A and A = infinity give infinity.
	zero := SC_ZERO
	got: Gej
	ecmult_const(&got, &g, &zero)
	_ref_expect_inf(t, &got, "ecmult_const 0*A must be infinity")
	inf_ge := Ge{infinity = true}
	one := SC_ONE
	ecmult_const(&got, &inf_ge, &one)
	_ref_expect_inf(t, &got, "ecmult_const A=infinity must be infinity")

	// Constant-time multiplication on a nontrivial affine point.
	seven := Sc{d = {7, 0, 0, 0}}
	aj := _test_scalar_mul_ladder(&g, seven)
	a_ge: Ge
	ge_set_gej_var(&a_ge, &aj)
	ref_a := _ref_from_ge(&a_ge)
	subset := [?]Sc{
		zero,
		one,
		edges[3],
		edges[4],
		edges[6],
		edges[10],
	}
	for k in subset {
		kc := k
		got_a: Gej
		ecmult_const(&got_a, &a_ge, &kc)
		want := _ref_scalar_mul(ref_a, k)
		_ref_expect_gej(t, &got_a, want, "ecmult_const arbitrary base mismatch")
	}
}

@(test)
test_ecmult_const_matches_ecmult_random :: proc(t: ^testing.T) {
	g := GE_G
	five := Sc{d = {5, 0, 0, 0}}
	aj := _test_scalar_mul_ladder(&g, five)
	a_ge: Ge
	ge_set_gej_var(&a_ge, &aj)
	state: u64 = 0x0C0FFEE123456789
	for _ in 0 ..< 300 {
		k := _test_rng_scalar(&state)
		kc := k
		r_const: Gej
		ecmult_const(&r_const, &a_ge, &kc)
		r_var: Gej
		ecmult(&r_var, &aj, &kc, nil)
		_test_expect_gej_equal(t, &r_const, &r_var, "ecmult_const vs ecmult mismatch on random base")
	}
}
