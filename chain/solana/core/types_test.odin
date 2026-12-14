package solana_core

import "core:testing"

@(test)
test_pubkey_base58_roundtrip :: proc(t: ^testing.T) {
	raw := hex_bytes_test(
		t,
		"0bf32b9f0db09672038fea36139b18f98a5f0149ef4ce0332e44b9a77e83c22d",
	)
	defer delete(raw)
	pubkey, err := pubkey_from_base58("oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96")
	testing.expect_value(t, err, Error.None)
	got_raw := ([32]u8)(pubkey)
	testing.expect(t, bytes_eq_test(got_raw[:], raw))
	encoded := pubkey_to_base58(pubkey)
	defer delete(encoded)
	testing.expect_value(t, encoded, "oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96")
	buf: [PUBKEY_BASE58_MAX]u8
	s := pubkey_to_string_buf(pubkey, &buf)
	testing.expect_value(t, s, encoded)
	s2 := pubkey_to_base58_buf(pubkey, &buf)
	testing.expect_value(t, s2, encoded)
}

@(test)
test_system_program_id_base58 :: proc(t: ^testing.T) {
	system, err := pubkey_from_base58("11111111111111111111111111111111")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, system == SYSTEM_PROGRAM_ID)
	raw := ([32]u8)(SYSTEM_PROGRAM_ID)
	for b in raw {
		testing.expect_value(t, b, u8(0))
	}
	encoded := pubkey_to_base58(SYSTEM_PROGRAM_ID)
	defer delete(encoded)
	testing.expect_value(t, encoded, "11111111111111111111111111111111")
}

@(test)
test_pubkey_base58_errors :: proc(t: ^testing.T) {
	_, err_short := pubkey_from_base58("1111")
	testing.expect_value(t, err_short, Error.Invalid_Length)
	_, err_char := pubkey_from_base58("0OIl1111")
	testing.expect_value(t, err_char, Error.Invalid_Base58)
	_, err_long := pubkey_from_base58("111111111111111111111111111111111111111111111")
	testing.expect_value(t, err_long, Error.Invalid_Length)
	// 44 characters decoding to more than 32 bytes is also a length error.
	_, err_big := pubkey_from_base58("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	testing.expect_value(t, err_big, Error.Invalid_Length)
}

@(test)
test_signature_base58_roundtrip :: proc(t: ^testing.T) {
	raw := hex_bytes_test(
		t,
		"448f800e31ddd317b47e7f9f7a226d8baf4fde82e82717ddef8adbae96a5ff45695a084b4dffd73baae81895c1dbba6dc415d567462cd65d47064c22c30cde02",
	)
	defer delete(raw)
	sig: Signature
	copy(sig[:], raw)
	encoded := signature_to_base58(sig)
	defer delete(encoded)
	testing.expect_value(t, encoded, "2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5")
	parsed, err := signature_from_base58(encoded)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, parsed == sig)
	buf: [SIGNATURE_BASE58_MAX]u8
	testing.expect_value(t, signature_to_string_buf(sig, &buf), encoded)
	_, short_err := signature_from_base58("1111")
	testing.expect_value(t, short_err, Error.Invalid_Length)
}

@(test)
test_hash_base58_roundtrip :: proc(t: ^testing.T) {
	raw: [32]u8
	for i in 0 ..< 32 {
		raw[i] = u8(i + 1)
	}
	h := Hash(raw)
	encoded := hash_to_base58(h)
	defer delete(encoded)
	testing.expect_value(t, encoded, "4wBqpZM9xaSheZzJSMawUKKwhdpChKbZ5eu5ky4Vigw")
	parsed, err := hash_from_base58(encoded)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, parsed == h)
	buf: [PUBKEY_BASE58_MAX]u8
	testing.expect_value(t, hash_to_string_buf(h, &buf), encoded)
}

@(test)
test_program_id_constants_base58 :: proc(t: ^testing.T) {
	checks := []struct {
		id:   Pubkey,
		text: string,
	}{
		{COMPUTE_BUDGET_PROGRAM_ID, "ComputeBudget111111111111111111111111111111"},
		{MEMO_PROGRAM_ID, "MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr"},
		{SPL_TOKEN_PROGRAM_ID, "TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA"},
		{ASSOCIATED_TOKEN_PROGRAM_ID, "ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL"},
		{RECENT_BLOCKHASHES_SYSVAR_ID, "SysvarRecentB1ockHashes11111111111111111111"},
	}
	for check in checks {
		encoded := pubkey_to_base58(check.id)
		testing.expect_value(t, encoded, check.text)
		delete(encoded)
		parsed, err := pubkey_from_base58(check.text)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, parsed == check.id)
	}
}
