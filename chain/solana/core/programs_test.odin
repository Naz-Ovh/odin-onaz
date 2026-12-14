package solana_core

import "core:testing"

@(test)
test_system_transfer_instruction :: proc(t: ^testing.T) {
	from := pubkey_with_prefix(0x11)
	to := pubkey_with_prefix(0x22)
	ix, err := system_transfer(from, to, 1_000_000)
	testing.expect_value(t, err, Error.None)
	defer instruction_destroy(&ix)
	testing.expect(t, ix.program_id == SYSTEM_PROGRAM_ID)
	testing.expect_value(t, len(ix.accounts), 2)
	testing.expect(t, ix.accounts[0].pubkey == from)
	testing.expect(t, ix.accounts[0].is_signer && ix.accounts[0].is_writable)
	testing.expect(t, ix.accounts[1].pubkey == to)
	testing.expect(t, !ix.accounts[1].is_signer && ix.accounts[1].is_writable)
	want := []u8{0x02, 0x00, 0x00, 0x00, 0x40, 0x42, 0x0f, 0x00, 0x00, 0x00, 0x00, 0x00}
	testing.expect(t, bytes_eq_test(ix.data, want))
	alias_ix, alias_err := transfer(from, to, 0)
	testing.expect_value(t, alias_err, Error.None)
	defer instruction_destroy(&alias_ix)
	testing.expect(t, bytes_eq_test(alias_ix.data[:4], []u8{0x02, 0x00, 0x00, 0x00}))
}

@(test)
test_system_create_account_and_nonce :: proc(t: ^testing.T) {
	from := pubkey_with_prefix(0x10)
	to := pubkey_with_prefix(0x20)
	owner := pubkey_with_prefix(0x30)
	ix, err := system_create_account(from, to, 1234, 165, owner)
	testing.expect_value(t, err, Error.None)
	defer instruction_destroy(&ix)
	testing.expect(t, ix.program_id == SYSTEM_PROGRAM_ID)
	testing.expect_value(t, len(ix.data), 52)
	testing.expect(t, bytes_eq_test(ix.data[:4], []u8{0, 0, 0, 0}))
	testing.expect_value(t, ix.data[4], u8(0xd2))
	testing.expect_value(t, ix.data[5], u8(0x04))
	testing.expect_value(t, ix.data[12], u8(165))
	owner_raw := ([32]u8)(owner)
	testing.expect(t, bytes_eq_test(ix.data[20:52], owner_raw[:]))
	testing.expect(t, ix.accounts[0].is_signer && ix.accounts[0].is_writable)
	testing.expect(t, ix.accounts[1].is_signer && ix.accounts[1].is_writable)

	nonce := pubkey_with_prefix(0x40)
	authority := pubkey_with_prefix(0x50)
	advance, aerr := system_advance_nonce_account(nonce, authority)
	testing.expect_value(t, aerr, Error.None)
	defer instruction_destroy(&advance)
	testing.expect_value(t, len(advance.data), 4)
	testing.expect(t, bytes_eq_test(advance.data, []u8{4, 0, 0, 0}))
	testing.expect_value(t, len(advance.accounts), 3)
	testing.expect(t, advance.accounts[0].pubkey == nonce && !advance.accounts[0].is_signer)
	testing.expect(t, advance.accounts[0].is_writable)
	testing.expect(t, advance.accounts[1].pubkey == RECENT_BLOCKHASHES_SYSVAR_ID)
	testing.expect(t, !advance.accounts[1].is_signer && !advance.accounts[1].is_writable)
	testing.expect(t, advance.accounts[2].pubkey == authority)
	testing.expect(t, advance.accounts[2].is_signer && !advance.accounts[2].is_writable)
}

@(test)
test_compute_budget_instructions :: proc(t: ^testing.T) {
	limit, lerr := set_compute_unit_limit(1_000_000)
	testing.expect_value(t, lerr, Error.None)
	defer instruction_destroy(&limit)
	testing.expect(t, limit.program_id == COMPUTE_BUDGET_PROGRAM_ID)
	testing.expect_value(t, len(limit.accounts), 0)
	testing.expect_value(t, len(limit.data), 5)
	testing.expect(t, bytes_eq_test(limit.data, []u8{2, 0x40, 0x42, 0x0f, 0x00}))

	price, perr := set_compute_unit_price(0x0102_0304_0506_0708)
	testing.expect_value(t, perr, Error.None)
	defer instruction_destroy(&price)
	testing.expect(t, price.program_id == COMPUTE_BUDGET_PROGRAM_ID)
	testing.expect_value(t, len(price.accounts), 0)
	want := []u8{3, 0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01}
	testing.expect(t, bytes_eq_test(price.data, want))
}

@(test)
test_memo_instruction :: proc(t: ^testing.T) {
	signer := pubkey_with_prefix(0x77)
	text := []u8{'h', 'i'}
	signers := [1]Pubkey{signer}
	ix, err := memo(text, signers[:])
	testing.expect_value(t, err, Error.None)
	defer instruction_destroy(&ix)
	testing.expect(t, ix.program_id == MEMO_PROGRAM_ID)
	testing.expect_value(t, len(ix.accounts), 1)
	testing.expect(t, ix.accounts[0].pubkey == signer)
	testing.expect(t, ix.accounts[0].is_signer && !ix.accounts[0].is_writable)
	testing.expect(t, bytes_eq_test(ix.data, text))
}

@(test)
test_spl_token_transfer_checked :: proc(t: ^testing.T) {
	source := pubkey_with_prefix(0x01)
	mint := pubkey_with_prefix(0x02)
	destination := pubkey_with_prefix(0x03)
	authority := pubkey_with_prefix(0x04)
	ix, err := spl_token_transfer_checked(source, mint, destination, authority, 1_234_567, 6)
	testing.expect_value(t, err, Error.None)
	defer instruction_destroy(&ix)
	testing.expect(t, ix.program_id == SPL_TOKEN_PROGRAM_ID)
	testing.expect_value(t, len(ix.accounts), 4)
	testing.expect(t, ix.accounts[0].pubkey == source && ix.accounts[0].is_writable)
	testing.expect(t, ix.accounts[1].pubkey == mint && !ix.accounts[1].is_writable)
	testing.expect(t, ix.accounts[2].pubkey == destination && ix.accounts[2].is_writable)
	testing.expect(t, ix.accounts[3].pubkey == authority && ix.accounts[3].is_signer)
	testing.expect(t, !ix.accounts[3].is_writable)
	want := []u8{12, 0x87, 0xd6, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 6}
	testing.expect(t, bytes_eq_test(ix.data, want))

	multisig_signer := pubkey_with_prefix(0x05)
	multisig := [1]Pubkey{multisig_signer}
	ms_ix, ms_err := spl_token_transfer_checked(
		source, mint, destination, authority, 1, 6, multisig[:],
	)
	testing.expect_value(t, ms_err, Error.None)
	defer instruction_destroy(&ms_ix)
	testing.expect_value(t, len(ms_ix.accounts), 5)
	testing.expect(t, !ms_ix.accounts[3].is_signer)
	testing.expect(t, ms_ix.accounts[4].pubkey == multisig_signer)
	testing.expect(t, ms_ix.accounts[4].is_signer && !ms_ix.accounts[4].is_writable)
}

@(test)
test_associated_token_address_vectors :: proc(t: ^testing.T) {
	// Vectors from @solana/spl-token token/js/test/unit/index.test.ts
	// (getAssociatedTokenAddress): arguments are (mint, owner); the Rust
	// derivation seeds are [owner, token_program, mint].
	owner, oerr := pubkey_from_base58("B8UwBUUnKwCyKuGMbFKWaG7exYdDk2ozZrPg72NyVbfj")
	testing.expect_value(t, oerr, Error.None)
	mint, merr := pubkey_from_base58("7o36UsWR1JQLpZ9PE2gn9L4SQ69CNNiWAXd4Jt7rqz9Z")
	testing.expect_value(t, merr, Error.None)
	ata, bump, aerr := get_associated_token_address_and_bump_with_program_id(
		owner, mint, SPL_TOKEN_PROGRAM_ID,
	)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, bump, u8(253))
	expect_pubkey_base58_test(t, ata, "DShWnroshVbeUp28oopA3Pu7oFPDBtC1DBmPECXXAQ9n")

	ata2, err2 := get_associated_token_address(owner, mint)
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, ata2 == ata)
	ata3, err3 := get_associated_token_address_with_program_id(
		ata, mint, SPL_TOKEN_PROGRAM_ID,
	)
	testing.expect_value(t, err3, Error.None)
	expect_pubkey_base58_test(t, ata3, "F3DmXZFqkfEWFA7MN2vDPs813GeEWPaT6nLk4PSGuWJd")
}
