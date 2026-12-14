package solana_core

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

TEST_MNEMONIC :: "test test test test test test test test test test test junk"
TEST_SEED_HEX :: "9dfc3c64c2f8bede1533b6a79f8570e5943e0b8fd1cf77107adf7b72cef42185d564a3aee24cab43f80e3c4538087d70fc824eabbad596a23c97b6ee8322ccc0"
SOLANA_PRIV0_HEX :: "a01c67efb5cb8f62f15907a9fcf124c73d2695c8a9a31f21c05742a31ca1dc72"
SOLANA_PUB0_HEX :: "0bf32b9f0db09672038fea36139b18f98a5f0149ef4ce0332e44b9a77e83c22d"
SOLANA_PUB0_BASE58 :: "oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96"

@(private = "package")
expect_keypair_matches_test :: proc(t: ^testing.T, kp: ^Keypair) {
	priv_want := hex_bytes_test(t, SOLANA_PRIV0_HEX)
	defer delete(priv_want)
	pub_want := hex_bytes_test(t, SOLANA_PUB0_HEX)
	defer delete(pub_want)
	testing.expect(t, bytes_eq_test(kp.secret[:], priv_want))
	pub_raw := ([32]u8)(kp.pubkey)
	testing.expect(t, bytes_eq_test(pub_raw[:], pub_want))
	expect_pubkey_base58_test(t, kp.pubkey, SOLANA_PUB0_BASE58)
}

@(private = "package")
build_cli_json_test :: proc(bytes: []u8, builder: ^strings.Builder) {
	strings.write_byte(builder, '[')
	for b, i in bytes {
		if i > 0 {
			strings.write_byte(builder, ',')
		}
		fmt.sbprintf(builder, "%d", b)
	}
	strings.write_byte(builder, ']')
}

@(test)
test_keypair_from_mnemonic_matches_slip10_vector :: proc(t: ^testing.T) {
	kp, err := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, err, Error.None)
	defer keypair_destroy(&kp)
	expect_keypair_matches_test(t, &kp)
	testing.expect(t, keypair_public(kp) == kp.pubkey)
	testing.expect(t, keypair_public(&kp) == kp.pubkey)

	seed_bytes := hex_bytes_test(t, TEST_SEED_HEX)
	defer delete(seed_bytes)
	from_slip, slip_err := keypair_from_slip10(seed_bytes, 0)
	testing.expect_value(t, slip_err, Error.None)
	defer keypair_destroy(&from_slip)
	expect_keypair_matches_test(t, &from_slip)

	priv_bytes := hex_bytes_test(t, SOLANA_PRIV0_HEX)
	defer {
		mem.zero_explicit(raw_data(priv_bytes), len(priv_bytes))
		delete(priv_bytes)
	}
	from_seed, seed_err := keypair_from_seed(priv_bytes)
	testing.expect_value(t, seed_err, Error.None)
	defer keypair_destroy(&from_seed)
	expect_keypair_matches_test(t, &from_seed)

	priv_arr: [32]u8
	copy(priv_arr[:], priv_bytes)
	defer mem.zero_explicit(&priv_arr, size_of(priv_arr))
	from_array, arr_err := keypair_from_seed(priv_arr)
	testing.expect_value(t, arr_err, Error.None)
	defer keypair_destroy(&from_array)
	expect_keypair_matches_test(t, &from_array)
}

@(test)
test_keypair_cli_json_and_bytes :: proc(t: ^testing.T) {
	kp, err := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, err, Error.None)
	defer keypair_destroy(&kp)
	raw := keypair_to_bytes(&kp)
	defer mem.zero_explicit(&raw, size_of(raw))
	testing.expect(t, bytes_eq_test(raw[:32], kp.secret[:]))
	pub_raw := ([32]u8)(kp.pubkey)
	testing.expect(t, bytes_eq_test(raw[32:], pub_raw[:]))

	from_bytes, berr := keypair_from_bytes(raw[:])
	testing.expect_value(t, berr, Error.None)
	defer keypair_destroy(&from_bytes)
	expect_keypair_matches_test(t, &from_bytes)

	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	build_cli_json_test(raw[:], &sb)
	json := strings.to_string(sb)
	from_json, jerr := keypair_from_cli_json(json)
	testing.expect_value(t, jerr, Error.None)
	defer keypair_destroy(&from_json)
	expect_keypair_matches_test(t, &from_json)

	bad := raw
	defer mem.zero_explicit(&bad, size_of(bad))
	bad[63] ~= 0x01
	_, mismatch_err := keypair_from_bytes(bad[:])
	testing.expect_value(t, mismatch_err, Error.Invalid_Keypair)
	_, length_err := keypair_from_bytes(raw[:32])
	testing.expect_value(t, length_err, Error.Invalid_Length)

	_, bad_json_err := keypair_from_cli_json("[1,2,3]")
	testing.expect_value(t, bad_json_err, Error.Invalid_Length)
	trailing, trailing_aerr := strings.concatenate([]string{json, ",]"})
	testing.expect_value(t, trailing_aerr, nil)
	defer delete(trailing)
	_, trailing_err := keypair_from_cli_json(trailing)
	testing.expect_value(t, trailing_err, Error.Invalid_Json)
	_, too_big_err := keypair_from_cli_json("[256]")
	testing.expect_value(t, too_big_err, Error.Invalid_Json)
	_, neg_err := keypair_from_cli_json("[-1]")
	testing.expect_value(t, neg_err, Error.Invalid_Json)
	_, lead_zero_err := keypair_from_cli_json("[01]")
	testing.expect_value(t, lead_zero_err, Error.Invalid_Json)
	garbage, garbage_aerr := strings.concatenate([]string{json, "x"})
	testing.expect_value(t, garbage_aerr, nil)
	defer delete(garbage)
	_, garbage_err := keypair_from_cli_json(garbage)
	testing.expect_value(t, garbage_err, Error.Invalid_Json)
}

@(test)
test_keypair_json_truncated_length :: proc(t: ^testing.T) {
	kp, err := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, err, Error.None)
	defer keypair_destroy(&kp)
	raw := keypair_to_bytes(&kp)
	defer mem.zero_explicit(&raw, size_of(raw))
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	build_cli_json_test(raw[:63], &sb)
	_, jerr := keypair_from_cli_json(strings.to_string(sb))
	testing.expect_value(t, jerr, Error.Invalid_Length)
}

@(test)
test_keypair_json_whitespace :: proc(t: ^testing.T) {
	kp, err := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, err, Error.None)
	defer keypair_destroy(&kp)
	raw := keypair_to_bytes(&kp)
	defer mem.zero_explicit(&raw, size_of(raw))
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	build_cli_json_test(raw[:], &sb)
	json := strings.to_string(sb)
	spaced := fmt.aprintf(" \n [ %s ] \t", json[1:len(json) - 1])
	defer delete(spaced)
	from_json, jerr := keypair_from_cli_json(spaced)
	testing.expect_value(t, jerr, Error.None)
	defer keypair_destroy(&from_json)
	expect_keypair_matches_test(t, &from_json)
}

@(test)
test_keypair_sign_message_and_destroy :: proc(t: ^testing.T) {
	kp, err := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, err, Error.None)
	defer keypair_destroy(&kp)
	message := transmute([]u8)string("solana")
	sig, sig_err := sign_message(kp, message)
	testing.expect_value(t, sig_err, Error.None)
	sig_hex := hex_encode_test(sig[:])
	defer delete(sig_hex)
	testing.expect_value(
		t,
		sig_hex,
		"685f63acf59685a5417a246eab225ed7fcd6fd80096c5054a72a57572e61915516eaad5aa2d301774004f505fc3a8288d12ddcbe91171f25ccf426f4343d1404",
	)
	testing.expect(t, signature_verify(kp.pubkey, message, sig))
	tampered := []u8{'s', 'o', 'l', 'a', 'n', 'b'}
	testing.expect(t, !signature_verify(kp.pubkey, tampered, sig))
	ptr_sig, ptr_err := sign_message(&kp, message)
	testing.expect_value(t, ptr_err, Error.None)
	testing.expect(t, ptr_sig == sig)

	keypair_destroy(&kp)
	testing.expect(t, kp.secret == [32]u8{})
	testing.expect(t, kp.pubkey == Pubkey{})
	keypair_destroy(nil)
}

@(test)
test_keypair_errors :: proc(t: ^testing.T) {
	_, err_mnemonic := keypair_from_mnemonic("not a valid mnemonic", "", 0)
	testing.expect_value(t, err_mnemonic, Error.Mnemonic_Failed)
	short_seed: [15]u8
	_, err_seed := keypair_from_slip10(short_seed[:], 0)
	testing.expect_value(t, err_seed, Error.Invalid_Seed_Length)
	seed: [64]u8
	_, err_account := keypair_from_slip10(seed[:], 0x8000_0000)
	testing.expect_value(t, err_account, Error.Invalid_Account)
	_, err_len := keypair_from_seed(short_seed[:])
	testing.expect_value(t, err_len, Error.Invalid_Seed_Length)
}
