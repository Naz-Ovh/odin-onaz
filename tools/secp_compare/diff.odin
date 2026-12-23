package main

import "core:fmt"

// Shared operation comparisons used by diff, edges and the self-test.

Diff_State :: struct {
	ref:        Reference,
	cand:       Candidate,
	seed:       u64,
	mismatches: int,
	suppress:   bool,
}

@(private)
report_mismatch :: proc(d: ^Diff_State, op: string, parts: []Hex_Part, detail: string) {
	d.mismatches += 1
	if d.suppress {
		return
	}
	fmt.eprintfln("MISMATCH op=%s seed=%d %s", op, d.seed, detail)
	for p in parts {
		text := hex_encode(p.data)
		fmt.eprintfln("  %s=%s", p.label, text)
		delete(text)
	}
}

compare_result :: proc(
	d: ^Diff_State,
	op: string,
	parts: []Hex_Part,
	ref_err: Side_Error,
	cand_err: Side_Error,
	ref_data: []u8,
	cand_data: []u8,
	expected: Side_Error,
	expect_error: bool,
) -> bool {
	if expect_error && ref_err != expected {
		report_mismatch(d, op, parts, fmt.tprintf("expected error %s, reference returned %s", error_name(expected), error_name(ref_err)))
		return false
	}
	if expect_error && cand_err != expected {
		report_mismatch(d, op, parts, fmt.tprintf("expected error %s, candidate returned %s", error_name(expected), error_name(cand_err)))
		return false
	}
	if ref_err != cand_err {
		report_mismatch(d, op, parts, fmt.tprintf("error mismatch: reference=%s candidate=%s", error_name(ref_err), error_name(cand_err)))
		return false
	}
	if ref_err == .None && !bytes_equal(ref_data, cand_data) {
		report_mismatch(d, op, parts, fmt.tprintf("output mismatch: reference_len=%d candidate_len=%d", len(ref_data), len(cand_data)))
		return false
	}
	return true
}

compare_bool :: proc(
	d: ^Diff_State,
	op: string,
	parts: []Hex_Part,
	ref_ok: bool,
	cand_ok: bool,
	expected: bool,
	expect_value: bool,
) -> bool {
	if expect_value && ref_ok != expected {
		report_mismatch(d, op, parts, fmt.tprintf("expected %v, reference returned %v", expected, ref_ok))
		return false
	}
	if expect_value && cand_ok != expected {
		report_mismatch(d, op, parts, fmt.tprintf("expected %v, candidate returned %v", expected, cand_ok))
		return false
	}
	if ref_ok != cand_ok {
		report_mismatch(d, op, parts, fmt.tprintf("result mismatch: reference=%v candidate=%v", ref_ok, cand_ok))
		return false
	}
	return true
}

check_secret_key_verify :: proc(d: ^Diff_State, key: Secret_Key, expected: bool, expect_value: bool) -> bool {
	kb := key
	parts := [1]Hex_Part{{label = "key", data = kb[:]}}
	ref_ok := ref_secret_key_verify(&d.ref, key)
	cand_ok := cand_secret_key_verify(&d.cand, key)
	return compare_bool(d, "secret_key_verify", parts[:], ref_ok, cand_ok, expected, expect_value)
}

check_create_compressed :: proc(d: ^Diff_State, key: Secret_Key, expected: Side_Error, expect_error: bool) -> (Public_Key_Compressed, bool) {
	kb := key
	parts := [1]Hex_Part{{label = "key", data = kb[:]}}
	ref_out, ref_err := ref_public_key_create_compressed(&d.ref, key)
	cand_out, cand_err := cand_public_key_create_compressed(&d.cand, key)
	ok := compare_result(d, "public_key_create_compressed", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_create_uncompressed :: proc(d: ^Diff_State, key: Secret_Key, expected: Side_Error, expect_error: bool) -> (Public_Key_Uncompressed, bool) {
	kb := key
	parts := [1]Hex_Part{{label = "key", data = kb[:]}}
	ref_out, ref_err := ref_public_key_create_uncompressed(&d.ref, key)
	cand_out, cand_err := cand_public_key_create_uncompressed(&d.cand, key)
	ok := compare_result(d, "public_key_create_uncompressed", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_create_xy :: proc(d: ^Diff_State, key: Secret_Key, expected: Side_Error, expect_error: bool) -> (Public_Key_XY, bool) {
	kb := key
	parts := [1]Hex_Part{{label = "key", data = kb[:]}}
	ref_out, ref_err := ref_public_key_create_xy(&d.ref, key)
	cand_out, cand_err := cand_public_key_create_xy(&d.cand, key)
	ok := compare_result(d, "public_key_create_xy", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_compress :: proc(d: ^Diff_State, pub: []u8, expected: Side_Error, expect_error: bool) -> (Public_Key_Compressed, bool) {
	parts := [1]Hex_Part{{label = "pub", data = pub}}
	ref_out, ref_err := ref_public_key_compress(&d.ref, pub)
	cand_out, cand_err := cand_public_key_compress(&d.cand, pub)
	ok := compare_result(d, "public_key_compress", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_decompress :: proc(d: ^Diff_State, pub: []u8, expected: Side_Error, expect_error: bool) -> (Public_Key_Uncompressed, bool) {
	parts := [1]Hex_Part{{label = "pub", data = pub}}
	ref_out, ref_err := ref_public_key_decompress(&d.ref, pub)
	cand_out, cand_err := cand_public_key_decompress(&d.cand, pub)
	ok := compare_result(d, "public_key_decompress", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_public_key_verify :: proc(d: ^Diff_State, pub: []u8, expected: bool, expect_value: bool) -> bool {
	parts := [1]Hex_Part{{label = "pub", data = pub}}
	ref_ok := ref_public_key_verify(&d.ref, pub)
	cand_ok := cand_public_key_verify(&d.cand, pub)
	return compare_bool(d, "public_key_verify", parts[:], ref_ok, cand_ok, expected, expect_value)
}

check_seckey_tweak :: proc(d: ^Diff_State, key: Secret_Key, tweak: [32]u8, expected: Side_Error, expect_error: bool) -> (Secret_Key, bool) {
	kb := key
	tb := tweak
	parts := [2]Hex_Part{
		{label = "key", data = kb[:]},
		{label = "tweak", data = tb[:]},
	}
	ref_out, ref_err := ref_secret_key_tweak_add(&d.ref, key, tweak)
	cand_out, cand_err := cand_secret_key_tweak_add(&d.cand, key, tweak)
	ok := compare_result(d, "secret_key_tweak_add", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_pubkey_tweak :: proc(d: ^Diff_State, pub: Public_Key_Compressed, tweak: [32]u8, expected: Side_Error, expect_error: bool) -> (Public_Key_Compressed, bool) {
	pb := pub
	tb := tweak
	parts := [2]Hex_Part{
		{label = "pub", data = pb[:]},
		{label = "tweak", data = tb[:]},
	}
	ref_out, ref_err := ref_public_key_tweak_add(&d.ref, pub, tweak)
	cand_out, cand_err := cand_public_key_tweak_add(&d.cand, pub, tweak)
	ok := compare_result(d, "public_key_tweak_add", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_sign :: proc(d: ^Diff_State, hash: [32]u8, key: Secret_Key, expected: Side_Error, expect_error: bool) -> (Signature, bool) {
	hb := hash
	kb := key
	parts := [2]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "key", data = kb[:]},
	}
	ref_out, ref_err := ref_sign(&d.ref, hash, key)
	cand_out, cand_err := cand_sign(&d.cand, hash, key)
	ok := compare_result(d, "sign", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_verify :: proc(d: ^Diff_State, hash: [32]u8, sig: Signature, pub: []u8, expected: bool, expect_value: bool) -> bool {
	hb := hash
	sb := sig
	parts := [3]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "sig", data = sb[:]},
		{label = "pub", data = pub},
	}
	ref_ok := ref_verify(&d.ref, hash, sig, pub)
	cand_ok := cand_verify(&d.cand, hash, sig, pub)
	return compare_bool(d, "verify", parts[:], ref_ok, cand_ok, expected, expect_value)
}

check_sign_recoverable :: proc(d: ^Diff_State, hash: [32]u8, key: Secret_Key, expected: Side_Error, expect_error: bool) -> (Recoverable_Signature, bool) {
	hb := hash
	kb := key
	parts := [2]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "key", data = kb[:]},
	}
	ref_out, ref_err := ref_sign_recoverable(&d.ref, hash, key)
	cand_out, cand_err := cand_sign_recoverable(&d.cand, hash, key)
	rb := recoverable_bytes(ref_out)
	cb := recoverable_bytes(cand_out)
	ok := compare_result(d, "sign_recoverable", parts[:], ref_err, cand_err, rb[:], cb[:], expected, expect_error)
	return ref_out, ok
}

check_recover_compressed :: proc(d: ^Diff_State, hash: [32]u8, sig: Recoverable_Signature, expected: Side_Error, expect_error: bool) -> (Public_Key_Compressed, bool) {
	hb := hash
	rb := sig.r
	sb := sig.s
	ib := [1]u8{sig.recovery_id}
	parts := [4]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "r", data = rb[:]},
		{label = "s", data = sb[:]},
		{label = "recovery_id", data = ib[:]},
	}
	ref_out, ref_err := ref_recover_compressed(&d.ref, hash, sig)
	cand_out, cand_err := cand_recover_compressed(&d.cand, hash, sig)
	ok := compare_result(d, "recover_compressed", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_recover_compressed_high :: proc(d: ^Diff_State, hash: [32]u8, sig: Recoverable_Signature, expected: Side_Error, expect_error: bool) -> (Public_Key_Compressed, bool) {
	hb := hash
	rb := sig.r
	sb := sig.s
	ib := [1]u8{sig.recovery_id}
	parts := [4]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "r", data = rb[:]},
		{label = "s", data = sb[:]},
		{label = "recovery_id", data = ib[:]},
	}
	ref_out, ref_err := ref_recover_compressed_allow_high_s(&d.ref, hash, sig)
	cand_out, cand_err := cand_recover_compressed_allow_high_s(&d.cand, hash, sig)
	ok := compare_result(d, "recover_compressed_allow_high_s", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_recover_uncompressed :: proc(d: ^Diff_State, hash: [32]u8, sig: Recoverable_Signature, expected: Side_Error, expect_error: bool) -> (Public_Key_Uncompressed, bool) {
	hb := hash
	rb := sig.r
	sb := sig.s
	ib := [1]u8{sig.recovery_id}
	parts := [4]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "r", data = rb[:]},
		{label = "s", data = sb[:]},
		{label = "recovery_id", data = ib[:]},
	}
	ref_out, ref_err := ref_recover_uncompressed(&d.ref, hash, sig)
	cand_out, cand_err := cand_recover_uncompressed(&d.cand, hash, sig)
	ok := compare_result(d, "recover_uncompressed", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_recover_uncompressed_high :: proc(d: ^Diff_State, hash: [32]u8, sig: Recoverable_Signature, expected: Side_Error, expect_error: bool) -> (Public_Key_Uncompressed, bool) {
	hb := hash
	rb := sig.r
	sb := sig.s
	ib := [1]u8{sig.recovery_id}
	parts := [4]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "r", data = rb[:]},
		{label = "s", data = sb[:]},
		{label = "recovery_id", data = ib[:]},
	}
	ref_out, ref_err := ref_recover_uncompressed_allow_high_s(&d.ref, hash, sig)
	cand_out, cand_err := cand_recover_uncompressed_allow_high_s(&d.cand, hash, sig)
	ok := compare_result(d, "recover_uncompressed_allow_high_s", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_recover_xy :: proc(d: ^Diff_State, hash: [32]u8, sig: Recoverable_Signature, expected: Side_Error, expect_error: bool) -> (Public_Key_XY, bool) {
	hb := hash
	rb := sig.r
	sb := sig.s
	ib := [1]u8{sig.recovery_id}
	parts := [4]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "r", data = rb[:]},
		{label = "s", data = sb[:]},
		{label = "recovery_id", data = ib[:]},
	}
	ref_out, ref_err := ref_recover_xy(&d.ref, hash, sig)
	cand_out, cand_err := cand_recover_xy(&d.cand, hash, sig)
	ok := compare_result(d, "recover_xy", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_recover_xy_high :: proc(d: ^Diff_State, hash: [32]u8, sig: Recoverable_Signature, expected: Side_Error, expect_error: bool) -> (Public_Key_XY, bool) {
	hb := hash
	rb := sig.r
	sb := sig.s
	ib := [1]u8{sig.recovery_id}
	parts := [4]Hex_Part{
		{label = "hash", data = hb[:]},
		{label = "r", data = rb[:]},
		{label = "s", data = sb[:]},
		{label = "recovery_id", data = ib[:]},
	}
	ref_out, ref_err := ref_recover_xy_allow_high_s(&d.ref, hash, sig)
	cand_out, cand_err := cand_recover_xy_allow_high_s(&d.cand, hash, sig)
	ok := compare_result(d, "recover_xy_allow_high_s", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}

check_ecdh :: proc(d: ^Diff_State, pub: []u8, key: Secret_Key, expected: Side_Error, expect_error: bool) -> ([32]u8, bool) {
	kb := key
	parts := [2]Hex_Part{
		{label = "pub", data = pub},
		{label = "key", data = kb[:]},
	}
	ref_out, ref_err := ref_ecdh(&d.ref, pub, key)
	cand_out, cand_err := cand_ecdh(&d.cand, pub, key)
	ok := compare_result(d, "ecdh", parts[:], ref_err, cand_err, ref_out[:], cand_out[:], expected, expect_error)
	return ref_out, ok
}
