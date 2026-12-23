package nsecp256k1

import "core:testing"

@(private)
_test_compute_gen_table :: proc(
	table: ^[NSECP_COMB_BLOCKS][ECMULT_GEN_COMB_POINTS]Ge_Storage,
	gen: ^Ge,
) {
	BLOCKS :: NSECP_COMB_BLOCKS
	TEETH :: NSECP_COMB_TEETH
	SPACING :: ECMULT_GEN_COMB_SPACING
	POINTS :: ECMULT_GEN_COMB_POINTS
	TOTAL :: BLOCKS * POINTS

	prec: [TOTAL]Ge
	ds: [TEETH]Gej
	vs: [TOTAL]Gej
	u: Gej
	half: Sc
	one := SC_ONE
	vs_pos := 0

	sc_half(&half, &one)
	gej_set_infinity(&u)
	for i := 255; i >= 0; i -= 1 {
		gej_double_var(&u, &u, nil)
		if (sc_get_bits_limb32(&half, uint(i), 1) & 1) != 0 {
			gej_add_ge_var(&u, &u, gen, nil)
		}
	}

	for block in 0 ..< BLOCKS {
		sum: Gej
		gej_set_infinity(&sum)
		for tooth in 0 ..< TEETH {
			gej_add_var(&sum, &sum, &u, nil)
			gej_double_var(&u, &u, nil)
			ds[tooth] = u
			if block + tooth != BLOCKS + TEETH - 2 {
				for _ in 1 ..< SPACING {
					gej_double_var(&u, &u, nil)
				}
			}
		}
		gej_neg(&vs[vs_pos], &sum)
		vs_pos += 1
		for tooth in 0 ..< TEETH - 1 {
			stride := 1 << uint(tooth)
			for _ in 0 ..< stride {
				gej_add_var(&vs[vs_pos], &vs[vs_pos - stride], &ds[tooth], nil)
				vs_pos += 1
			}
		}
	}

	for i in 0 ..< TOTAL {
		ge_set_gej_var(&prec[i], &vs[i])
	}
	for block in 0 ..< BLOCKS {
		for index in 0 ..< POINTS {
			ge_to_storage(&table[block][index], &prec[block * POINTS + index])
		}
	}
}

@(test)
test_ecmult_gen_table_recomputed_from_g :: proc(t: ^testing.T) {
	g := GE_G
	table: [NSECP_COMB_BLOCKS][ECMULT_GEN_COMB_POINTS]Ge_Storage
	_test_compute_gen_table(&table, &g)
	for block in 0 ..< NSECP_COMB_BLOCKS {
		for index in 0 ..< ECMULT_GEN_COMB_POINTS {
			testing.expect(
				t,
				table[block][index].x.n == ECMULT_GEN_PREC_TABLE[block][index].x.n,
				"ECMULT_GEN_PREC_TABLE x mismatch",
			)
			testing.expect(
				t,
				table[block][index].y.n == ECMULT_GEN_PREC_TABLE[block][index].y.n,
				"ECMULT_GEN_PREC_TABLE y mismatch",
			)
			ge: Ge
			ge_from_storage(&ge, &ECMULT_GEN_PREC_TABLE[block][index])
			testing.expect(t, ge_is_valid_var(&ge), "comb table entry is not on the curve")
		}
	}
}

@(test)
test_ecmult_gen_context_init_and_blind :: proc(t: ^testing.T) {
	g := GE_G
	ref_g := _ref_from_ge(&g)

	ctx: Ecmult_Gen_Context
	ecmult_gen_context_init(&ctx)
	_ref_expect_ge(t, &ctx.ge_offset, _ref_point_neg(ref_g), "unblinded ge_offset must be -G")
	one_fe := FE_ONE
	fe_one_ref := _ref_from_fe(&one_fe)
	proj_ref := _ref_from_fe(&ctx.proj_blind)
	testing.expect(t, _ref_eq(proj_ref, fe_one_ref), "unblinded proj_blind must be 1")

	blind := Sc{d = {0x1122334455667788, 0x99AABBCCDDEEFF00, 0x0102030405060708, 0x1112131415161718}}
	proj: Fe
	fe_set_int(&proj, 7)
	bctx: Ecmult_Gen_Context
	ecmult_gen_blind(&bctx, &blind, &proj)
	_ref_expect_ge(t, &bctx.ge_offset, _ref_scalar_mul(ref_g, blind), "blinded ge_offset must be blind*G")
	proj7 := _ref_from_fe(&proj)
	testing.expect(t, _ref_eq(_ref_from_fe(&bctx.proj_blind), proj7), "blinded proj_blind mismatch")

	// scalar_offset(init) == scalar_offset(blind) + blind + 1 (mod n).
	tmp := bctx.scalar_offset
	_ = sc_add(&tmp, &tmp, &blind)
	one_sc := SC_ONE
	_ = sc_add(&tmp, &tmp, &one_sc)
	testing.expect(t, sc_eq(&tmp, &ctx.scalar_offset), "scalar_offset/blinding relation mismatch")

	// Zero guards as in C: zero blind acts as 1, zero projective factor as 1.
	zero_sc := SC_ZERO
	zero_fe: Fe
	ecmult_gen_blind(&bctx, &zero_sc, &zero_fe)
	_ref_expect_ge(t, &bctx.ge_offset, ref_g, "zero blind must be replaced by one")
	testing.expect(t, _ref_eq(_ref_from_fe(&bctx.proj_blind), fe_one_ref), "zero proj_blind must be replaced by one")

	// Small scalar results against the reference.
	for v in 0 ..< 5 {
		k: Sc
		sc_set_int(&k, u32(v))
		kc := k
		got, got_b: Gej
		ecmult_gen(&ctx, &got, &kc)
		ecmult_gen(&bctx, &got_b, &kc)
		want := _ref_scalar_mul(ref_g, k)
		_ref_expect_gej(t, &got, want, "ecmult_gen small scalar mismatch")
		_ref_expect_gej(t, &got_b, want, "ecmult_gen blinded small scalar mismatch")
	}
}
