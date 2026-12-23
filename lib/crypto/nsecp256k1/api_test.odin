#+build !js
package nsecp256k1

import "core:crypto/legacy/keccak"
import "core:testing"

// Curve order N and independently computed public keys (pure Python EC
// arithmetic over the generator point, cross-checked against the brief's
// generator vector) are the ground truth here, not this binding's output.
CURVE_ORDER_HEX :: "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141"
GENERATOR_COMPRESSED_HEX :: "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
GENERATOR_UNCOMPRESSED_HEX :: "0479be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8"
ANVIL_KEY_HEX :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
ANVIL_UNCOMPRESSED_HEX :: "048318535b54105d4a7aae60c08fc45f9687181b4fdfc625bd1a753fa7397fed753547f11ca8696646f2f3acb08e31016afac23e630c5d11f59f61fef57b0d2aa5"
ANVIL_ADDRESS_HEX :: "f39fd6e51aad88f6f4ce6ab8827279cfffb92266"

@(test)
test_generator_key_1 :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	key := key_from_byte(1)
	comp, err_c := public_key_create_compressed(&ctx, key)
	testing.expect_value(t, err_c, Error.None)
	expected_c: Public_Key_Compressed
	fill_hex(t, expected_c[:], GENERATOR_COMPRESSED_HEX)
	testing.expect_value(t, comp, expected_c)
	uncomp, err_u := public_key_create_uncompressed(&ctx, key)
	testing.expect_value(t, err_u, Error.None)
	expected_u: Public_Key_Uncompressed
	fill_hex(t, expected_u[:], GENERATOR_UNCOMPRESSED_HEX)
	testing.expect_value(t, uncomp, expected_u)
	xy, err_x := public_key_create_xy(&ctx, key)
	testing.expect_value(t, err_x, Error.None)
	expected_xy: Public_Key_XY
	copy(expected_xy[:], expected_u[1:65])
	testing.expect_value(t, xy, expected_xy)
}

@(test)
test_anvil_account_0 :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	key: Secret_Key
	fill_hex(t, key[:], ANVIL_KEY_HEX)
	uncomp, err_u := public_key_create_uncompressed(&ctx, key)
	testing.expect_value(t, err_u, Error.None)
	expected_u: Public_Key_Uncompressed
	fill_hex(t, expected_u[:], ANVIL_UNCOMPRESSED_HEX)
	testing.expect_value(t, uncomp, expected_u)
	testing.expect(t, public_key_verify(&ctx, uncomp[:]))
	xy, err_x := public_key_create_xy(&ctx, key)
	testing.expect_value(t, err_x, Error.None)
	addr := ethereum_address(xy)
	expected_addr: [20]u8
	fill_hex(t, expected_addr[:], ANVIL_ADDRESS_HEX)
	testing.expect_value(t, addr, expected_addr)
}

@(test)
test_secret_key_boundaries :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	n_bytes: Secret_Key
	fill_hex(t, n_bytes[:], CURVE_ORDER_HEX)
	n_minus_1 := n_bytes
	n_minus_1[31] -= 1
	n_plus_1 := n_bytes
	n_plus_1[31] += 1
	zero_key: Secret_Key
	testing.expect_value(t, secret_key_verify(&ctx, zero_key), false)
	testing.expect_value(t, secret_key_verify(&ctx, n_bytes), false)
	testing.expect_value(t, secret_key_verify(&ctx, n_plus_1), false)
	testing.expect_value(t, secret_key_verify(&ctx, key_from_byte(1)), true)
	testing.expect_value(t, secret_key_verify(&ctx, n_minus_1), true)
	_, err_zero := public_key_create_compressed(&ctx, zero_key)
	testing.expect_value(t, err_zero, Error.Invalid_Secret_Key)
	_, err_n := public_key_create_compressed(&ctx, n_bytes)
	testing.expect_value(t, err_n, Error.Invalid_Secret_Key)
	_, err_ok := public_key_create_compressed(&ctx, n_minus_1)
	testing.expect_value(t, err_ok, Error.None)
}

@(test)
test_key_generation_and_zero :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	seed: [32]u8
	for i in 0 ..< 32 {
		seed[i] = u8(i + 1)
	}
	testing.expect_value(t, context_randomize(&ctx, seed), Error.None)
	first, err_f := secret_key_generate(&ctx)
	testing.expect_value(t, err_f, Error.None)
	testing.expect_value(t, secret_key_verify(&ctx, first), true)
	second, err_s := secret_key_generate(&ctx)
	testing.expect_value(t, err_s, Error.None)
	testing.expect_value(t, secret_key_verify(&ctx, second), true)
	testing.expect(t, first != second)
	comp, err_p := public_key_create_compressed(&ctx, first)
	testing.expect_value(t, err_p, Error.None)
	testing.expect(t, public_key_verify(&ctx, comp[:]))
	wiped := first
	secret_key_zero(&wiped)
	empty: Secret_Key
	testing.expect_value(t, wiped, empty)
	secret_key_zero(nil)
}

@(test)
test_compress_decompress :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	key := key_from_byte(1)
	comp, err_c := public_key_create_compressed(&ctx, key)
	testing.expect_value(t, err_c, Error.None)
	uncomp, err_u := public_key_create_uncompressed(&ctx, key)
	testing.expect_value(t, err_u, Error.None)
	from_uncomp, err_1 := public_key_compress(&ctx, uncomp[:])
	testing.expect_value(t, err_1, Error.None)
	testing.expect_value(t, from_uncomp, comp)
	from_comp, err_2 := public_key_compress(&ctx, comp[:])
	testing.expect_value(t, err_2, Error.None)
	testing.expect_value(t, from_comp, comp)
	to_uncomp, err_3 := public_key_decompress(&ctx, comp[:])
	testing.expect_value(t, err_3, Error.None)
	testing.expect_value(t, to_uncomp, uncomp)
	identity, err_4 := public_key_decompress(&ctx, uncomp[:])
	testing.expect_value(t, err_4, Error.None)
	testing.expect_value(t, identity, uncomp)
	_, err_short_c := public_key_compress(&ctx, comp[:32])
	testing.expect_value(t, err_short_c, Error.Invalid_Public_Key)
	_, err_short_d := public_key_decompress(&ctx, comp[:32])
	testing.expect_value(t, err_short_d, Error.Invalid_Public_Key)
	garbage: [33]u8
	testing.expect_value(t, public_key_verify(&ctx, garbage[:]), false)
	_, err_garbage := public_key_compress(&ctx, garbage[:])
	testing.expect_value(t, err_garbage, Error.Invalid_Public_Key)
}

@(test)
test_sign_and_verify :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	key := key_from_byte(2)
	hash := test_hash(0x11)
	sig_a, err_a := sign(&ctx, hash, key)
	testing.expect_value(t, err_a, Error.None)
	sig_b, err_b := sign(&ctx, hash, key)
	testing.expect_value(t, err_b, Error.None)
	testing.expect_value(t, sig_a, sig_b)
	comp, err_c := public_key_create_compressed(&ctx, key)
	testing.expect_value(t, err_c, Error.None)
	uncomp, err_u := public_key_create_uncompressed(&ctx, key)
	testing.expect_value(t, err_u, Error.None)
	testing.expect_value(t, verify(&ctx, hash, sig_a, comp[:]), true)
	testing.expect_value(t, verify(&ctx, hash, sig_a, uncomp[:]), true)
	bad_hash := hash
	bad_hash[0] ~= 1
	testing.expect_value(t, verify(&ctx, bad_hash, sig_a, comp[:]), false)
	bad_sig := sig_a
	bad_sig[63] ~= 1
	testing.expect_value(t, verify(&ctx, hash, bad_sig, comp[:]), false)
	wrong_comp, err_w := public_key_create_compressed(&ctx, key_from_byte(3))
	testing.expect_value(t, err_w, Error.None)
	testing.expect_value(t, verify(&ctx, hash, sig_a, wrong_comp[:]), false)
	high_s := sig_a
	s_part: [32]u8
	copy(s_part[:], sig_a[32:64])
	neg_s := negate_mod_n(s_part)
	copy(high_s[32:64], neg_s[:])
	testing.expect(t, high_s != sig_a)
	testing.expect_value(t, verify(&ctx, hash, high_s, comp[:]), false)
	_, err_bad_key := sign(&ctx, hash, Secret_Key{})
	testing.expect_value(t, err_bad_key, Error.Invalid_Secret_Key)
}

@(test)
test_sign_recoverable_round_trip :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	key: Secret_Key
	fill_hex(t, key[:], ANVIL_KEY_HEX)
	hash := test_hash(0x42)
	rs, err_r := sign_recoverable(&ctx, hash, key)
	testing.expect_value(t, err_r, Error.None)
	testing.expect(t, rs.recovery_id <= 3)
	plain, err_p := sign(&ctx, hash, key)
	testing.expect_value(t, err_p, Error.None)
	r_part: [32]u8
	copy(r_part[:], plain[:32])
	s_part: [32]u8
	copy(s_part[:], plain[32:64])
	testing.expect_value(t, rs.r, r_part)
	testing.expect_value(t, rs.s, s_part)
	expected_comp, err_ec := public_key_create_compressed(&ctx, key)
	testing.expect_value(t, err_ec, Error.None)
	expected_uncomp, err_eu := public_key_create_uncompressed(&ctx, key)
	testing.expect_value(t, err_eu, Error.None)
	expected_xy, err_ex := public_key_create_xy(&ctx, key)
	testing.expect_value(t, err_ex, Error.None)
	got_comp, err_gc := recover_compressed(&ctx, hash, rs)
	testing.expect_value(t, err_gc, Error.None)
	testing.expect_value(t, got_comp, expected_comp)
	got_uncomp, err_gu := recover_uncompressed(&ctx, hash, rs)
	testing.expect_value(t, err_gu, Error.None)
	testing.expect_value(t, got_uncomp, expected_uncomp)
	got_xy, err_gx := recover_xy(&ctx, hash, rs)
	testing.expect_value(t, err_gx, Error.None)
	testing.expect_value(t, got_xy, expected_xy)
	compact: Signature
	copy(compact[:32], rs.r[:])
	copy(compact[32:64], rs.s[:])
	testing.expect_value(t, verify(&ctx, hash, compact, got_comp[:]), true)
	bogus := rs
	bogus.recovery_id = 4
	_, err_id := recover_compressed(&ctx, hash, bogus)
	testing.expect_value(t, err_id, Error.Invalid_Recovery_Id)
	_, err_id2 := recover_xy(&ctx, hash, bogus)
	testing.expect_value(t, err_id2, Error.Invalid_Recovery_Id)
	// High-S malleation (r, n-s, recid^1): default recovery rejects it
	// with .High_S; only the explicit allow_high_s form recovers.
	n_bytes: [32]u8
	fill_hex(t, n_bytes[:], CURVE_ORDER_HEX)
	malleated := rs
	borrow: i32 = 0
	for i := 31; i >= 0; i -= 1 {
		diff := i32(n_bytes[i]) - i32(rs.s[i]) - borrow
		if diff < 0 {
			diff += 256
			borrow = 1
		} else {
			borrow = 0
		}
		malleated.s[i] = u8(diff)
	}
	malleated.recovery_id = rs.recovery_id ~ 1
	_, err_high := recover_compressed(&ctx, hash, malleated)
	testing.expect_value(t, err_high, Error.High_S)
	_, err_high_xy := recover_xy(&ctx, hash, malleated)
	testing.expect_value(t, err_high_xy, Error.High_S)
	_, err_high_uncomp := recover_uncompressed(&ctx, hash, malleated)
	testing.expect_value(t, err_high_uncomp, Error.High_S)
	got_high, err_allow := recover_compressed_allow_high_s(&ctx, hash, malleated)
	testing.expect_value(t, err_allow, Error.None)
	testing.expect_value(t, got_high, expected_comp)
	got_high_xy, err_allow_xy := recover_xy_allow_high_s(&ctx, hash, malleated)
	testing.expect_value(t, err_allow_xy, Error.None)
	testing.expect_value(t, got_high_xy, expected_xy)
	wrong_hash := hash
	wrong_hash[0] ~= 1
	wrong_comp, err_w := recover_compressed(&ctx, wrong_hash, rs)
	if err_w == .None {
		testing.expect(t, wrong_comp != expected_comp)
	}
}

@(test)
test_tweak_add_commutativity :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	base := key_from_byte(7)
	tweak := key_from_byte(11)
	tweaked, err_t := secret_key_tweak_add(&ctx, base, tweak)
	testing.expect_value(t, err_t, Error.None)
	testing.expect_value(t, tweaked, key_from_byte(18))
	pub_tweaked, err_p := public_key_create_compressed(&ctx, tweaked)
	testing.expect_value(t, err_p, Error.None)
	base_comp, err_bc := public_key_create_compressed(&ctx, base)
	testing.expect_value(t, err_bc, Error.None)
	pub_tweak, err_pt := public_key_tweak_add(&ctx, base_comp, tweak)
	testing.expect_value(t, err_pt, Error.None)
	testing.expect_value(t, pub_tweak, pub_tweaked)
	zero_tweak: [32]u8
	identity, err_i := secret_key_tweak_add(&ctx, base, zero_tweak)
	testing.expect_value(t, err_i, Error.None)
	testing.expect_value(t, identity, base)
	overflow_tweak: Secret_Key
	fill_hex(t, overflow_tweak[:], CURVE_ORDER_HEX)
	overflow_tweak[31] -= 1
	_, err_over := secret_key_tweak_add(&ctx, key_from_byte(1), overflow_tweak)
	testing.expect_value(t, err_over, Error.Invalid_Tweak)
	one_comp, err_1c := public_key_create_compressed(&ctx, key_from_byte(1))
	testing.expect_value(t, err_1c, Error.None)
	_, err_over_p := public_key_tweak_add(&ctx, one_comp, overflow_tweak)
	testing.expect_value(t, err_over_p, Error.Invalid_Tweak)
	n_tweak: Secret_Key
	fill_hex(t, n_tweak[:], CURVE_ORDER_HEX)
	_, err_n := secret_key_tweak_add(&ctx, base, n_tweak)
	testing.expect_value(t, err_n, Error.Invalid_Tweak)
	_, err_zero := secret_key_tweak_add(&ctx, Secret_Key{}, tweak)
	testing.expect_value(t, err_zero, Error.Invalid_Secret_Key)
}

@(test)
test_ecdh_commutativity :: proc(t: ^testing.T) {
	ctx, ok := test_context(t)
	if !ok {
		return
	}
	defer context_destroy(&ctx)
	key_a := key_from_byte(3)
	key_b := key_from_byte(5)
	pub_a, err_a := public_key_create_compressed(&ctx, key_a)
	testing.expect_value(t, err_a, Error.None)
	pub_b, err_b := public_key_create_compressed(&ctx, key_b)
	testing.expect_value(t, err_b, Error.None)
	secret_ab, err_ab := ecdh(&ctx, pub_b[:], key_a)
	testing.expect_value(t, err_ab, Error.None)
	secret_ba, err_ba := ecdh(&ctx, pub_a[:], key_b)
	testing.expect_value(t, err_ba, Error.None)
	testing.expect_value(t, secret_ab, secret_ba)
	empty: [32]u8
	testing.expect(t, secret_ab != empty)
	pub_a_u, err_au := public_key_create_uncompressed(&ctx, key_a)
	testing.expect_value(t, err_au, Error.None)
	secret_ba_u, err_bu := ecdh(&ctx, pub_a_u[:], key_b)
	testing.expect_value(t, err_bu, Error.None)
	testing.expect_value(t, secret_ba_u, secret_ab)
	_, err_bad_pub := ecdh(&ctx, pub_a[:32], key_b)
	testing.expect_value(t, err_bad_pub, Error.Invalid_Public_Key)
	_, err_bad_key := ecdh(&ctx, pub_a[:], Secret_Key{})
	testing.expect_value(t, err_bad_key, Error.Invalid_Secret_Key)
}

@(test)
test_zero_context_safety :: proc(t: ^testing.T) {
	if !SECP256K1_SUPPORTED {
		return
	}
	zero_ctx: Context
	context_destroy(&zero_ctx)
	context_destroy(&zero_ctx)
	context_destroy(nil)
	key := key_from_byte(1)
	hash := test_hash(0x07)
	testing.expect_value(t, secret_key_verify(&zero_ctx, key), false)
	testing.expect_value(t, public_key_verify(&zero_ctx, nil), false)
	_, err_gen := secret_key_generate(&zero_ctx)
	testing.expect_value(t, err_gen, Error.Context_Invalid)
	testing.expect_value(t, context_randomize(&zero_ctx, key), Error.Context_Invalid)
	_, err_create := public_key_create_compressed(&zero_ctx, key)
	testing.expect_value(t, err_create, Error.Context_Invalid)
	_, err_sign := sign(&zero_ctx, hash, key)
	testing.expect_value(t, err_sign, Error.Context_Invalid)
	testing.expect_value(t, verify(&zero_ctx, hash, Signature{}, nil), false)
	rs: Recoverable_Signature
	_, err_rs := sign_recoverable(&zero_ctx, hash, key)
	testing.expect_value(t, err_rs, Error.Context_Invalid)
	_, err_rec := recover_compressed(&zero_ctx, hash, rs)
	testing.expect_value(t, err_rec, Error.Context_Invalid)
	_, err_ecdh := ecdh(&zero_ctx, nil, key)
	testing.expect_value(t, err_ecdh, Error.Context_Invalid)
	_, err_tweak := secret_key_tweak_add(&zero_ctx, key, key)
	testing.expect_value(t, err_tweak, Error.Context_Invalid)
	_, err_comp := public_key_compress(&zero_ctx, nil)
	testing.expect_value(t, err_comp, Error.Context_Invalid)
}

@(test)
test_invalid_context_every_proc :: proc(t: ^testing.T) {
	zero_ctx: Context
	nil_ctx: ^Context
	key := key_from_byte(1)
	tweak := key_from_byte(3)
	hash := test_hash(0x33)
	compp: Public_Key_Compressed
	uncompp: Public_Key_Uncompressed
	recc: Recoverable_Signature
	// Destroy is safe on nil and on an untouched zero value.
	context_destroy(&zero_ctx)
	context_destroy(&zero_ctx)
	context_destroy(nil)
	context_destroy(nil_ctx)

	testing.expect_value(t, context_randomize(&zero_ctx, key), Error.Context_Invalid)
	testing.expect_value(t, context_randomize(&zero_ctx, tweak), Error.Context_Invalid)
	testing.expect_value(t, secret_key_verify(&zero_ctx, key), false)
	generated, gen_err := secret_key_generate(&zero_ctx)
	testing.expect_value(t, gen_err, Error.Context_Invalid)
	testing.expect_value(t, generated, Secret_Key{})

	c, e := public_key_create_compressed(&zero_ctx, key)
	testing.expect_value(t, e, Error.Context_Invalid)
	testing.expect_value(t, c, Public_Key_Compressed{})
	u, e2 := public_key_create_uncompressed(&zero_ctx, key)
	testing.expect_value(t, e2, Error.Context_Invalid)
	testing.expect_value(t, u, Public_Key_Uncompressed{})
	xy, e3 := public_key_create_xy(&zero_ctx, key)
	testing.expect_value(t, e3, Error.Context_Invalid)
	testing.expect_value(t, xy, Public_Key_XY{})

	cc, e4 := public_key_compress(&zero_ctx, compp[:])
	testing.expect_value(t, e4, Error.Context_Invalid)
	testing.expect_value(t, cc, Public_Key_Compressed{})
	cd, e5 := public_key_decompress(&zero_ctx, compp[:])
	testing.expect_value(t, e5, Error.Context_Invalid)
	testing.expect_value(t, cd, Public_Key_Uncompressed{})
	testing.expect_value(t, public_key_verify(&zero_ctx, compp[:]), false)
	testing.expect_value(t, public_key_verify(&zero_ctx, uncompp[:]), false)
	testing.expect_value(t, public_key_verify(&zero_ctx, nil), false)

	st, e6 := secret_key_tweak_add(&zero_ctx, key, tweak)
	testing.expect_value(t, e6, Error.Context_Invalid)
	testing.expect_value(t, st, Secret_Key{})
	pt, e7 := public_key_tweak_add(&zero_ctx, compp, tweak)
	testing.expect_value(t, e7, Error.Context_Invalid)
	testing.expect_value(t, pt, Public_Key_Compressed{})

	sig, e8 := sign(&zero_ctx, hash, key)
	testing.expect_value(t, e8, Error.Context_Invalid)
	testing.expect_value(t, sig, Signature{})
	testing.expect_value(t, verify(&zero_ctx, hash, sig, compp[:]), false)
	testing.expect_value(t, verify(&zero_ctx, hash, sig, uncompp[:]), false)
	testing.expect_value(t, verify(&zero_ctx, hash, sig, nil), false)
	rs, e9 := sign_recoverable(&zero_ctx, hash, key)
	testing.expect_value(t, e9, Error.Context_Invalid)
	testing.expect_value(t, rs, Recoverable_Signature{})

	rc, e10 := recover_compressed(&zero_ctx, hash, recc)
	testing.expect_value(t, e10, Error.Context_Invalid)
	testing.expect_value(t, rc, Public_Key_Compressed{})
	rch, e11 := recover_compressed_allow_high_s(&zero_ctx, hash, recc)
	testing.expect_value(t, e11, Error.Context_Invalid)
	testing.expect_value(t, rch, Public_Key_Compressed{})
	ru, e12 := recover_uncompressed(&zero_ctx, hash, recc)
	testing.expect_value(t, e12, Error.Context_Invalid)
	testing.expect_value(t, ru, Public_Key_Uncompressed{})
	ruh, e13 := recover_uncompressed_allow_high_s(&zero_ctx, hash, recc)
	testing.expect_value(t, e13, Error.Context_Invalid)
	testing.expect_value(t, ruh, Public_Key_Uncompressed{})
	rx, e14 := recover_xy(&zero_ctx, hash, recc)
	testing.expect_value(t, e14, Error.Context_Invalid)
	testing.expect_value(t, rx, Public_Key_XY{})
	rxh, e15 := recover_xy_allow_high_s(&zero_ctx, hash, recc)
	testing.expect_value(t, e15, Error.Context_Invalid)
	testing.expect_value(t, rxh, Public_Key_XY{})

	secret, e16 := ecdh(&zero_ctx, compp[:], key)
	testing.expect_value(t, e16, Error.Context_Invalid)
	testing.expect_value(t, secret, [32]u8{})

	// A nil context pointer is invalid rather than a crash.
	testing.expect_value(t, secret_key_verify(nil_ctx, key), false)
	testing.expect_value(t, public_key_verify(nil_ctx, compp[:]), false)
	_, ng := secret_key_generate(nil_ctx)
	testing.expect_value(t, ng, Error.Context_Invalid)
	_, ns := sign(nil_ctx, hash, key)
	testing.expect_value(t, ns, Error.Context_Invalid)
	_, ne := ecdh(nil_ctx, compp[:], key)
	testing.expect_value(t, ne, Error.Context_Invalid)
}

@(test)
test_context_create_randomized_and_reseed :: proc(t: ^testing.T) {
	ctx, err := context_create()
	testing.expect_value(t, err, Error.None)
	defer context_destroy(&ctx)
	key := key_from_byte(9)
	hash := test_hash(0x99)
	sig_a, err_a := sign(&ctx, hash, key)
	testing.expect_value(t, err_a, Error.None)
	seed: [32]u8
	for i in 0 ..< 32 {
		seed[i] = u8(i * 3 + 1)
	}
	testing.expect_value(t, context_randomize(&ctx, seed), Error.None)
	sig_b, err_b := sign(&ctx, hash, key)
	testing.expect_value(t, err_b, Error.None)
	// Blinding must not change deterministic signature results.
	testing.expect_value(t, sig_a, sig_b)
	comp, err_c := public_key_create_compressed(&ctx, key)
	testing.expect_value(t, err_c, Error.None)
	testing.expect_value(t, verify(&ctx, hash, sig_b, comp[:]), true)
}

@(test)
test_context_create_unrandomized :: proc(t: ^testing.T) {
	ctx, err := context_create(false)
	testing.expect_value(t, err, Error.None)
	defer context_destroy(&ctx)
	key := key_from_byte(5)
	hash := test_hash(0x55)
	sig, serr := sign(&ctx, hash, key)
	testing.expect_value(t, serr, Error.None)
	comp, cerr := public_key_create_compressed(&ctx, key)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, verify(&ctx, hash, sig, comp[:]), true)
}

@(private)
test_context :: proc(t: ^testing.T) -> (Context, bool) {
	if !SECP256K1_SUPPORTED {
		return {}, false
	}
	ctx, err := context_create()
	testing.expect_value(t, err, Error.None)
	return ctx, err == .None
}

@(private)
key_from_byte :: proc(v: u8) -> Secret_Key {
	key: Secret_Key
	key[31] = v
	return key
}

@(private)
test_hash :: proc(start: u8) -> [32]u8 {
	hash: [32]u8
	for i in 0 ..< 32 {
		hash[i] = start + u8(i)
	}
	return hash
}

@(private)
ethereum_address :: proc(xy: Public_Key_XY) -> [20]u8 {
	kctx: keccak.Context
	keccak.init_256(&kctx)
	xy_bytes := xy
	keccak.update(&kctx, xy_bytes[:])
	digest: [32]u8
	keccak.final(&kctx, digest[:])
	addr: [20]u8
	copy(addr[:], digest[12:32])
	return addr
}

@(private)
negate_mod_n :: proc(s: [32]u8) -> [32]u8 {
	n_bytes: [32]u8
	order_hex := CURVE_ORDER_HEX
	_ = parse_hex(n_bytes[:], order_hex)
	out: [32]u8
	borrow: int = 0
	for i := 31; i >= 0; i -= 1 {
		diff := int(n_bytes[i]) - int(s[i]) - borrow
		if diff < 0 {
			diff += 256
			borrow = 1
		} else {
			borrow = 0
		}
		out[i] = u8(diff)
	}
	return out
}

@(private)
fill_hex :: proc(t: ^testing.T, dst: []u8, s: string) {
	testing.expect_value(t, len(s), 2 * len(dst))
	testing.expect(t, parse_hex(dst, s))
}

@(private)
parse_hex :: proc(dst: []u8, s: string) -> bool {
	if len(s) != 2 * len(dst) {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_nibble(s[2 * i])
		lo, ok_lo := hex_nibble(s[2 * i + 1])
		if !ok_hi || !ok_lo {
			return false
		}
		dst[i] = hi << 4 | lo
	}
	return true
}

@(private)
hex_nibble :: proc(ch: u8) -> (u8, bool) {
	switch ch {
	case '0' ..= '9':
		return ch - '0', true
	case 'a' ..= 'f':
		return ch - 'a' + 10, true
	case 'A' ..= 'F':
		return ch - 'A' + 10, true
	case:
		return 0, false
	}
}
