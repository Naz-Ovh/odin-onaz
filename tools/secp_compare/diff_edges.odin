package main

@(private)
mark :: proc(ok: ^bool, result: bool) {
	if !result {
		ok^ = false
	}
}

@(private)
check_bad_point :: proc(d: ^Diff_State, pub: []u8, key: Secret_Key) -> bool {
	ok := true
	_, cok := check_compress(d, pub, .Invalid_Public_Key, true)
	mark(&ok, cok)
	_, dok := check_decompress(d, pub, .Invalid_Public_Key, true)
	mark(&ok, dok)
	mark(&ok, check_public_key_verify(d, pub, false, true))
	_, eok := check_ecdh(d, pub, key, .Invalid_Public_Key, true)
	mark(&ok, eok)
	if len(pub) == 33 {
		pk: Public_Key_Compressed
		copy(pk[:], pub)
		_, tok := check_pubkey_tweak(d, pk, [32]u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2}, .Invalid_Public_Key, true)
		mark(&ok, tok)
	}
	return ok
}

@(private)
check_key_boundaries :: proc(d: ^Diff_State, gr: [32]u8) -> bool {
	ok := true
	zero: Secret_Key
	n_plus_one := bytes_add_one(CURVE_N)
	minus_one := CURVE_N
	minus_one[31] -= 1
	all_ff: Secret_Key
	for i in 0 ..< 32 {
		all_ff[i] = 0xff
	}
	keys := [6]Secret_Key{zero, CURVE_N, n_plus_one, all_ff, minus_one, gr}
	valid := [6]bool{false, false, false, false, true, true}
	one: Secret_Key
	one[31] = 1
	gen_pub := GENERATOR_COMPRESSED
	for k, i in keys {
		mark(&ok, check_secret_key_verify(d, k, valid[i], true))
		expected: Side_Error = .None if valid[i] else .Invalid_Secret_Key
		_, cok := check_create_compressed(d, k, expected, true)
		mark(&ok, cok)
		_, uok := check_create_uncompressed(d, k, expected, true)
		mark(&ok, uok)
		_, xok := check_create_xy(d, k, expected, true)
		mark(&ok, xok)
		hash: [32]u8
		_, sok := check_sign(d, hash, k, expected, true)
		mark(&ok, sok)
		_, rok := check_sign_recoverable(d, hash, k, expected, true)
		mark(&ok, rok)
		if !valid[i] {
			_, tok := check_seckey_tweak(d, k, one, .Invalid_Secret_Key, true)
			mark(&ok, tok)
			_, eok := check_ecdh(d, gen_pub[:], k, .Invalid_Secret_Key, true)
			mark(&ok, eok)
		}
	}
	return ok
}

@(private)
check_tweak_edges :: proc(d: ^Diff_State, gr: [32]u8) -> bool {
	ok := true
	one: Secret_Key
	one[31] = 1
	zero_tweak: [32]u8
	minus_one := CURVE_N
	minus_one[31] -= 1
	n_plus_one := bytes_add_one(CURVE_N)
	all_ff: [32]u8
	for i in 0 ..< 32 {
		all_ff[i] = 0xff
	}
	// key 1 + N-1 = 0, so both the scalar and point tweak must fail.
	tweaks := [7][32]u8{zero_tweak, one, minus_one, CURVE_N, n_plus_one, all_ff, minus_one}
	expect_tweak_err := [7]bool{false, false, true, true, true, true, true}
	for t, i in tweaks {
		expected: Side_Error = .Invalid_Tweak if expect_tweak_err[i] else .None
		_, sok := check_seckey_tweak(d, one, t, expected, true)
		mark(&ok, sok)
		gen_pub := GENERATOR_COMPRESSED
		_, pok := check_pubkey_tweak(d, gen_pub, t, expected, true)
		mark(&ok, pok)
	}
	// Tweak that cancels key N-1 leaves zero.
	_, zok := check_seckey_tweak(d, minus_one, one, .Invalid_Tweak, true)
	mark(&ok, zok)
	// Invalid secret key wins over tweak validation.
	zero_key: Secret_Key
	_, iok := check_seckey_tweak(d, zero_key, CURVE_N, .Invalid_Secret_Key, true)
	mark(&ok, iok)
	// Invalid public key wins over tweak validation.
	bad_pub := GENERATOR_COMPRESSED
	bad_pub[0] = 0x05
	_, bok := check_pubkey_tweak(d, bad_pub, one, .Invalid_Public_Key, true)
	mark(&ok, bok)
	_ = gr
	return ok
}

@(private)
check_point_edges :: proc(d: ^Diff_State, one: Secret_Key, pub_comp: Public_Key_Compressed, pub_uncomp: Public_Key_Uncompressed) -> bool {
	ok := true
	pc := pub_comp
	pu := pub_uncomp
	gen := GENERATOR_COMPRESSED
	mark(&ok, check_public_key_verify(d, gen[:], true, true))
	_, cok := check_compress(d, pu[:], .None, true)
	mark(&ok, cok)
	_, cok2 := check_compress(d, pc[:], .None, true)
	mark(&ok, cok2)
	_, dok := check_decompress(d, pc[:], .None, true)
	mark(&ok, dok)
	_, dok2 := check_decompress(d, pu[:], .None, true)
	mark(&ok, dok2)
	_, e1 := check_ecdh(d, pc[:], one, .None, true)
	mark(&ok, e1)
	_, e2 := check_ecdh(d, pu[:], one, .None, true)
	mark(&ok, e2)
	// Bad lengths.
	lengths := [10]int{0, 1, 2, 31, 32, 33, 34, 64, 65, 66}
	buf: [66]u8
	for i in 0 ..< len(buf) {
		buf[i] = u8((i * 13 + 7) & 0xff)
	}
	buf[0] = 0x04
	for l in lengths {
		slice := buf[:l]
		_, bc := check_compress(d, slice, .Invalid_Public_Key, true)
		mark(&ok, bc)
		_, bd := check_decompress(d, slice, .Invalid_Public_Key, true)
		mark(&ok, bd)
		mark(&ok, check_public_key_verify(d, slice, false, true))
		_, be := check_ecdh(d, slice, one, .Invalid_Public_Key, true)
		mark(&ok, be)
	}
	// Bad prefixes with an otherwise valid point body.
	bad_prefixes_33 := [6]u8{0x00, 0x01, 0x04, 0x05, 0x08, 0xff}
	for prefix in bad_prefixes_33 {
		p := GENERATOR_COMPRESSED
		p[0] = prefix
		mark(&ok, check_bad_point(d, p[:], one))
	}
	bad_prefixes_65 := [8]u8{0x00, 0x01, 0x02, 0x03, 0x05, 0x07, 0x08, 0xff}
	for prefix in bad_prefixes_65 {
		p := pu
		p[0] = prefix
		mark(&ok, check_bad_point(d, p[:], one))
	}
	// Off-curve and out-of-field points.
	off_comp_zero: [33]u8
	off_comp_zero[0] = 0x02
	mark(&ok, check_bad_point(d, off_comp_zero[:], one))
	off_comp_five: [33]u8
	off_comp_five[0] = 0x02
	off_comp_five[32] = 0x05
	mark(&ok, check_bad_point(d, off_comp_five[:], one))
	off_comp_p: [33]u8
	off_comp_p[0] = 0x02
	copy(off_comp_p[1:], CURVE_P[:])
	mark(&ok, check_bad_point(d, off_comp_p[:], one))
	off_uncomp_zero: [65]u8
	off_uncomp_zero[0] = 0x04
	mark(&ok, check_bad_point(d, off_uncomp_zero[:], one))
	off_uncomp_one: [65]u8
	off_uncomp_one[0] = 0x04
	off_uncomp_one[32] = 1
	off_uncomp_one[64] = 1
	mark(&ok, check_bad_point(d, off_uncomp_one[:], one))
	off_uncomp_p: [65]u8
	off_uncomp_p[0] = 0x04
	copy(off_uncomp_p[1:33], CURVE_P[:])
	off_uncomp_p[64] = 1
	mark(&ok, check_bad_point(d, off_uncomp_p[:], one))
	off_uncomp_y := pu
	off_uncomp_y[64] ~= 1
	mark(&ok, check_bad_point(d, off_uncomp_y[:], one))
	return ok
}

@(private)
check_signature_edges :: proc(d: ^Diff_State, one: Secret_Key, pub_comp: Public_Key_Compressed, pub_uncomp: Public_Key_Uncompressed) -> bool {
	ok := true
	pc := pub_comp
	pu := pub_uncomp
	hash: [32]u8
	for i in 0 ..< 32 {
		hash[i] = u8((i * 7 + 3) & 0xff)
	}
	sig, sok := check_sign(d, hash, one, .None, true)
	mark(&ok, sok)
	rec, rok := check_sign_recoverable(d, hash, one, .None, true)
	mark(&ok, rok)
	// Boundary hashes.
	zero_hash: [32]u8
	ff_hash: [32]u8
	for i in 0 ..< 32 {
		ff_hash[i] = 0xff
	}
	for h in ([2][32]u8{zero_hash, ff_hash}) {
		s, shok := check_sign(d, h, one, .None, true)
		mark(&ok, shok)
		mark(&ok, check_verify(d, h, s, pc[:], true, true))
		_, rhok := check_sign_recoverable(d, h, one, .None, true)
		mark(&ok, rhok)
	}
	mark(&ok, check_verify(d, hash, sig, pc[:], true, true))
	mark(&ok, check_verify(d, hash, sig, pu[:], true, true))
	// Invalid compact signatures: r or s zero or >= n, and high s.
	zero_sig: Signature
	zero_r := sig
	for i in 0 ..< 32 {
		zero_r[i] = 0
	}
	zero_s := sig
	for i in 32 ..< 64 {
		zero_s[i] = 0
	}
	r_n := sig
	copy(r_n[:32], CURVE_N[:])
	s_n := sig
	copy(s_n[32:], CURVE_N[:])
	all_ff: Signature
	for i in 0 ..< 64 {
		all_ff[i] = 0xff
	}
	r_n_plus_one := sig
	n1 := bytes_add_one(CURVE_N)
	copy(r_n_plus_one[:32], n1[:])
	s_n_plus_one := sig
	copy(s_n_plus_one[32:], n1[:])
	high_s := sig
	neg_s := bytes_sub(CURVE_N, slice_32(sig[32:64]))
	copy(high_s[32:], neg_s[:])
	invalid_sigs := [9]Signature{zero_sig, zero_r, zero_s, r_n, s_n, r_n_plus_one, s_n_plus_one, all_ff, high_s}
	for isig in invalid_sigs {
		current := isig
		mark(&ok, check_verify(d, hash, current, pc[:], false, true))
		rec_bad := Recoverable_Signature{
			r = slice_32(current[:32]),
			s = slice_32(current[32:64]),
			recovery_id = 0,
		}
		expected: Side_Error = .High_S if is_high_s(rec_bad.s) else .Recover_Failed
		_, cr := check_recover_compressed(d, hash, rec_bad, expected, true)
		mark(&ok, cr)
		_, cu := check_recover_uncompressed(d, hash, rec_bad, expected, true)
		mark(&ok, cu)
		_, cx := check_recover_xy(d, hash, rec_bad, expected, true)
		mark(&ok, cx)
	}
	// High-s recovery is accepted only by the allow_high_s forms.
	rec_high := rec
	rec_high.s = bytes_sub(CURVE_N, rec.s)
	_, ch := check_recover_compressed_high(d, hash, rec_high, .None, true)
	mark(&ok, ch)
	_, uh := check_recover_uncompressed_high(d, hash, rec_high, .None, true)
	mark(&ok, uh)
	_, xh := check_recover_xy_high(d, hash, rec_high, .None, true)
	mark(&ok, xh)
	// Valid signature with each single bit flipped.
	for bit in 0 ..< 512 {
		flipped := sig
		flip_bit(flipped[:], bit)
		mark(&ok, check_verify(d, hash, flipped, pc[:], false, true))
		frec := Recoverable_Signature{
			r = slice_32(flipped[:32]),
			s = slice_32(flipped[32:64]),
			recovery_id = rec.recovery_id,
		}
		_, fr := check_recover_compressed(d, hash, frec, .None, false)
		mark(&ok, fr)
	}
	// Hash bit flip also invalidates a valid signature.
	flipped_hash := hash
	flip_bit(flipped_hash[:], 7)
	mark(&ok, check_verify(d, flipped_hash, sig, pc[:], false, true))
	// Every recovery id outside 0..3 is rejected before recovery math.
	for rid in 4 ..= 255 {
		bad_rec := rec
		bad_rec.recovery_id = u8(rid)
		_, rr := check_recover_compressed(d, hash, bad_rec, .Invalid_Recovery_Id, true)
		mark(&ok, rr)
		_, rh := check_recover_compressed_high(d, hash, bad_rec, .Invalid_Recovery_Id, true)
		mark(&ok, rh)
	}
	// Recovery ids 0..3 are compared without assuming which ones recover.
	for rid in 0 ..< 4 {
		alt := rec
		alt.recovery_id = u8(rid)
		_, ar := check_recover_compressed(d, hash, alt, .None, false)
		mark(&ok, ar)
	}
	return ok
}

@(private)
check_ecdh_edges :: proc(d: ^Diff_State, one: Secret_Key, key_two: Secret_Key, pub_comp: Public_Key_Compressed, pub_two: Public_Key_Compressed) -> bool {
	ok := true
	pc := pub_comp
	p2 := pub_two
	out_c, cok := check_ecdh(d, p2[:], one, .None, true)
	mark(&ok, cok)
	out_u, uok := check_ecdh(d, pc[:], key_two, .None, true)
	mark(&ok, uok)
	if cok && uok && !bytes_equal(out_c[:], out_u[:]) {
		report_mismatch(d, "ecdh", nil, "commutativity mismatch on valid inputs")
		ok = false
	}
	return ok
}

run_edges :: proc(d: ^Diff_State) -> bool {
	start := d.mismatches
	ok := true
	one: Secret_Key
	one[31] = 1
	two: Secret_Key
	two[31] = 2
	gr := ([32]u8)(one)
	mark(&ok, check_key_boundaries(d, gr))
	pub_comp, cok := check_create_compressed(d, one, .None, true)
	mark(&ok, cok)
	pub_uncomp, uok := check_create_uncompressed(d, one, .None, true)
	mark(&ok, uok)
	_, xok := check_create_xy(d, one, .None, true)
	mark(&ok, xok)
	mark(&ok, check_tweak_edges(d, gr))
	mark(&ok, check_point_edges(d, one, pub_comp, pub_uncomp))
	mark(&ok, check_signature_edges(d, one, pub_comp, pub_uncomp))
	pub_two, t_ok := check_create_compressed(d, two, .None, true)
	mark(&ok, t_ok)
	mark(&ok, check_ecdh_edges(d, one, two, pub_comp, pub_two))
	return ok && d.mismatches == start
}
