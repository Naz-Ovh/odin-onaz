package nsecp256k1

import "core:testing"

// Small deterministic generator for field inversion tests.
@(private = "file")
_fi_rng_next :: proc(state: ^u64) -> u64 {
	state^ += 0x9E3779B97F4A7C15
	z := state^
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

@(private = "file")
_fi_random_fe :: proc(state: ^u64) -> Fe {
	bytes: [32]u8
	for i in 0 ..< 4 {
		v := _fi_rng_next(state)
		for j in 0 ..< 8 {
			bytes[i * 8 + j] = u8(v >> uint(56 - 8 * j))
		}
	}
	a: Fe
	fe_set_b32_mod(&a, &bytes)
	return a
}

@(private = "file")
_fi_expect_inv :: proc(t: ^testing.T, x: Fe) {
	xc := x
	xn := x
	fe_normalize(&xn)
	want_zero := fe_is_zero(&xn)

	got, got_var: Fe
	fe_inv(&got, &xc)
	fe_inv_var(&got_var, &xc)

	n1 := got
	n2 := got_var
	fe_normalize(&n1)
	fe_normalize(&n2)
	testing.expect(t, n1.n == n2.n, "fe_inv vs fe_inv_var mismatch")

	alias := x
	fe_inv(&alias, &alias)
	fe_normalize(&alias)
	testing.expect(t, alias.n == n1.n, "fe_inv in-place mismatch")
	alias_var := x
	fe_inv_var(&alias_var, &alias_var)
	fe_normalize(&alias_var)
	testing.expect(t, alias_var.n == n1.n, "fe_inv_var in-place mismatch")

	if want_zero {
		testing.expect(t, fe_is_zero(&n1), "inverse of zero must be zero")
		return
	}
	one: Fe
	fe_set_int(&one, 1)
	prod: Fe
	fe_mul(&prod, &got, &xn)
	fe_normalize(&prod)
	testing.expect(t, prod.n == one.n, "x * inv(x) != 1")
	prod_var: Fe
	fe_mul(&prod_var, &got_var, &xn)
	fe_normalize(&prod_var)
	testing.expect(t, prod_var.n == one.n, "x * inv_var(x) != 1")
}

@(test)
test_field_inv_edges_and_random :: proc(t: ^testing.T) {
	p_minus_1: Fe
	p_repr: Fe
	fe_set_b32_mod(&p_minus_1, &[32]u8{
		0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFE, 0xFF, 0xFF, 0xFC, 0x2E,
	})
	fe_set_b32_mod(&p_repr, &[32]u8{
		0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFE, 0xFF, 0xFF, 0xFC, 0x2F,
	})
	cases := [?]Fe{
		Fe{},
		FE_ONE,
		Fe{n = {2, 0, 0, 0, 0}},
		p_minus_1,
		p_repr,
		Fe{n = {FE_M52, FE_M52, FE_M52, FE_M52, FE_M48}},
	}
	for x in cases {
		_fi_expect_inv(t, x)
	}

	state: u64 = 0x5EED1234ABCD5678
	for _ in 0 ..< 2000 {
		x := _fi_random_fe(&state)
		_fi_expect_inv(t, x)
	}
	// A few deliberately non-normalized magnitudes.
	for _ in 0 ..< 200 {
		x := _fi_random_fe(&state)
		fe_add(&x, &x)
		fe_add(&x, &x)
		fe_add(&x, &x)
		_fi_expect_inv(t, x)
	}
}
