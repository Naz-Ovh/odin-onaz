package solana_core

import "core:testing"

@(private = "package")
expect_pubkey_base58_test :: proc(t: ^testing.T, p: Pubkey, expected: string) {
	s := pubkey_to_base58(p)
	defer delete(s)
	testing.expect_value(t, s, expected)
}

@(test)
test_create_program_address_official_vectors :: proc(t: ^testing.T) {
	// Vectors from solana-program's pubkey.rs
	// test_create_program_address (BPFLoaderUpgradeab1e... program id).
	program_id, perr := pubkey_from_base58("BPFLoaderUpgradeab1e11111111111111111111111")
	testing.expect_value(t, perr, Error.None)
	one := [1]u8{1}
	talking_squirrels := []string{"Talking", "Squirrels"}
	address, err := create_program_address(talking_squirrels, program_id)
	testing.expect_value(t, err, Error.None)
	expect_pubkey_base58_test(t, address, "2fnQrngrQT4SeLcdToJAD96phoEjNL2man2kfRLCASVk")

	empty_and_one := []string{"", string(one[:])}
	address2, err2 := create_program_address(empty_and_one, program_id)
	testing.expect_value(t, err2, Error.None)
	expect_pubkey_base58_test(t, address2, "BwqrghZA2htAcqq8dzP1WDAhTXYTYWj7CHxF5j7TDBAe")

	seed_pubkey, serr := pubkey_from_base58("SeedPubey1111111111111111111111111111111111")
	testing.expect_value(t, serr, Error.None)
	seed_bytes := ([32]u8)(seed_pubkey)
	pubkey_seeds := []string{string(seed_bytes[:]), string(one[:])}
	address3, err3 := create_program_address(pubkey_seeds, program_id)
	testing.expect_value(t, err3, Error.None)
	expect_pubkey_base58_test(t, address3, "976ymqVnfE32QFe6NfGDctSvVa36LWnvYxhU6G2232YL")
}

@(test)
test_create_program_address_rejects_on_curve :: proc(t: ^testing.T) {
	program_id, perr := pubkey_from_base58("BPFLoaderUpgradeab1e11111111111111111111111")
	testing.expect_value(t, perr, Error.None)
	zero_byte := [1]u8{0}
	// sha256(0x00 || program_id || "ProgramDerivedAddress") decompresses to an
	// Ed25519 point, so this seed is rejected.
	_, err := create_program_address([]string{string(zero_byte[:])}, program_id)
	testing.expect_value(t, err, Error.Invalid_Seeds)
}

@(test)
test_program_address_seed_limits :: proc(t: ^testing.T) {
	program_id, perr := pubkey_from_base58("BPFLoaderUpgradeab1e11111111111111111111111")
	testing.expect_value(t, perr, Error.None)
	long_seed := [33]u8{}
	_, err_long := create_program_address([]string{string(long_seed[:])}, program_id)
	testing.expect_value(t, err_long, Error.Max_Seed_Length_Exceeded)

	max_seed := [32]u8{}
	_, err_max := create_program_address([]string{string(max_seed[:])}, program_id)
	testing.expect_value(t, err_max, Error.None)

	seeds16: [16]string
	seed_bytes: [16][1]u8
	for i in 0 ..< 16 {
		seed_bytes[i][0] = u8(i + 1)
		seeds16[i] = string(seed_bytes[i][:])
	}
	_, err16 := create_program_address(seeds16[:], program_id)
	testing.expect_value(t, err16, Error.None)
	seeds17: [17]string
	seed_bytes17: [17][1]u8
	for i in 0 ..< 17 {
		seed_bytes17[i][0] = u8(i + 1)
		seeds17[i] = string(seed_bytes17[i][:])
	}
	_, err17 := create_program_address(seeds17[:], program_id)
	testing.expect_value(t, err17, Error.Max_Seed_Length_Exceeded)
	_, _, ferr := find_program_address(seeds16[:], program_id)
	testing.expect_value(t, ferr, Error.Max_Seed_Length_Exceeded)
}

@(test)
test_find_program_address :: proc(t: ^testing.T) {
	program_id, perr := pubkey_from_base58("BPFLoaderUpgradeab1e11111111111111111111111")
	testing.expect_value(t, perr, Error.None)
	address, bump, err := find_program_address([]string{"vault"}, program_id)
	testing.expect_value(t, err, Error.None)
	// Independently computed with the solana-program find_program_address
	// algorithm (bump search 255 down to 1).
	testing.expect_value(t, bump, u8(254))
	expect_pubkey_base58_test(t, address, "HbSEsJZ7N5uN1mEBaVuFVMXDARHcq4e4AmPoWDQbgrzq")
	one_bump := [1]u8{bump}
	recomputed, rerr := create_program_address([]string{"vault", string(one_bump[:])}, program_id)
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, recomputed == address)
}
