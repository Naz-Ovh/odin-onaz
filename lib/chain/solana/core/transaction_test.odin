package solana_core

import "core:mem"
import "core:testing"

EXPECTED_TRANSFER_TX_HEX :: "01448f800e31ddd317b47e7f9f7a226d8baf4fde82e82717ddef8adbae96a5ff45695a084b4dffd73baae81895c1dbba6dc415d567462cd65d47064c22c30cde02010001030bf32b9f0db09672038fea36139b18f98a5f0149ef4ce0332e44b9a77e83c22d9245441f4a752ea6328c6d8d2d2afcb36d131db998a47ca04d6d5d8587d0b01200000000000000000000000000000000000000000000000000000000000000000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f2001020200010c0200000040420f0000000000"

@(private = "package", require_results)
fixed_blockhash_test :: proc() -> Hash {
	raw: [32]u8
	for i in 0 ..< 32 {
		raw[i] = u8(i + 1)
	}
	return Hash(raw)
}

@(test)
test_transfer_transaction_serialized_vectors :: proc(t: ^testing.T) {
	kp, kerr := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, kerr, Error.None)
	defer keypair_destroy(&kp)
	recipient, rerr := pubkey_from_base58("AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD")
	testing.expect_value(t, rerr, Error.None)
	ix, ix_err := system_transfer(kp.pubkey, recipient, 1_000_000)
	testing.expect_value(t, ix_err, Error.None)
	defer instruction_destroy(&ix)
	instructions := [1]Instruction{ix}
	blockhash := fixed_blockhash_test()
	tx, terr := transaction_new(instructions[:], kp.pubkey, blockhash)
	testing.expect_value(t, terr, Error.None)
	defer transaction_destroy(&tx)

	// Serialized layout (215 bytes):
	//   0        shortvec signature count = 1
	//   1..65    Ed25519 signature over the 150-byte message
	//   65..68   header = [1 required, 0 readonly signed, 1 readonly unsigned]
	//   68       shortvec account key count = 3
	//   69..165  keys: payer, recipient, System program (32 bytes each)
	//   165..197 recent blockhash
	//   197      shortvec instruction count = 1
	//   198      program_id_index = 2
	//   199      02 00 01  -> accounts [0, 1]
	//   202      0c        -> data length 12
	//   203..215 System Transfer data: u32 tag 2, u64 lamports 1000000
	testing.expect_value(t, len(tx.signatures), 1)
	testing.expect(t, tx.signatures[0] == Signature{})
	testing.expect(t, !transaction_verify(tx))

	keypairs := [1]Keypair{kp}
	defer keypair_destroy(&keypairs[0])
	sign_err := transaction_sign(&tx, keypairs[:])
	testing.expect_value(t, sign_err, Error.None)
	testing.expect(t, transaction_verify(tx))
	expected_sig, wserr := signature_from_base58(
		"2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5",
	)
	testing.expect_value(t, wserr, Error.None)
	testing.expect(t, tx.signatures[0] == expected_sig)

	// Endianness cross-check: a little-endian u64 and the published vector
	// computed independently (Python cryptography Ed25519 + the Solana wire
	// format described above).
	raw, serr := transaction_serialize(tx)
	testing.expect_value(t, serr, Error.None)
	defer delete(raw)
	testing.expect_value(t, len(raw), 215)
	hex := hex_encode_test(raw)
	defer delete(hex)
	testing.expect_value(t, hex, EXPECTED_TRANSFER_TX_HEX)
	// The expected signature in hex.
	sig_hex := hex_encode_test(tx.signatures[0][:])
	defer delete(sig_hex)
	testing.expect_value(
		t,
		sig_hex,
		"448f800e31ddd317b47e7f9f7a226d8baf4fde82e82717ddef8adbae96a5ff45695a084b4dffd73baae81895c1dbba6dc415d567462cd65d47064c22c30cde02",
	)

	decoded, derr := transaction_deserialize(raw)
	testing.expect_value(t, derr, Error.None)
	defer transaction_destroy(&decoded)
	testing.expect(t, transaction_verify(decoded))
	testing.expect(t, decoded.signatures[0] == tx.signatures[0])
	raw_again, serr2 := transaction_serialize(decoded)
	testing.expect_value(t, serr2, Error.None)
	defer delete(raw_again)
	testing.expect(t, bytes_eq_test(raw_again, raw))

	// Tampering with the signature fails verification after decoding.
	tampered, aerr := make([]u8, len(raw))
	testing.expect_value(t, aerr, nil)
	defer delete(tampered)
	copy(tampered, raw)
	tampered[1] ~= 0x01
	tampered_tx, terr2 := transaction_deserialize(tampered)
	testing.expect_value(t, terr2, Error.None)
	defer transaction_destroy(&tampered_tx)
	testing.expect(t, !transaction_verify(tampered_tx))

	// Trailing bytes and non-canonical shortvec are rejected.
	trailing, taerr := make([]u8, len(raw) + 1)
	testing.expect_value(t, taerr, nil)
	defer delete(trailing)
	copy(trailing, raw)
	trailing[len(raw)] = 0
	_, trail_err := transaction_deserialize(trailing)
	testing.expect_value(t, trail_err, Error.Trailing_Bytes)
	_, noncanon_err := transaction_deserialize([]u8{0x81, 0x00})
	testing.expect_value(t, noncanon_err, Error.Invalid_Shortvec)
}

@(test)
test_transaction_sign_missing_signer :: proc(t: ^testing.T) {
	kp, kerr := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, kerr, Error.None)
	defer keypair_destroy(&kp)
	recipient, rerr := pubkey_from_base58("AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD")
	testing.expect_value(t, rerr, Error.None)
	ix, ix_err := system_transfer(kp.pubkey, recipient, 1)
	testing.expect_value(t, ix_err, Error.None)
	defer instruction_destroy(&ix)
	instructions := [1]Instruction{ix}
	tx, terr := transaction_new(instructions[:], kp.pubkey, fixed_blockhash_test())
	testing.expect_value(t, terr, Error.None)
	defer transaction_destroy(&tx)
	wrong_seed: [32]u8
	wrong_seed[0] = 7
	wrong, werr := keypair_from_seed(wrong_seed)
	testing.expect_value(t, werr, Error.None)
	defer keypair_destroy(&wrong)
	wrongs := [1]Keypair{wrong}
	defer keypair_destroy(&wrongs[0])
	sign_err := transaction_sign(&tx, wrongs[:])
	testing.expect_value(t, sign_err, Error.Missing_Signer)
	testing.expect(t, !transaction_verify(tx))
	testing.expect_value(t, transaction_sign(nil, wrongs[:]), Error.Invalid_Transaction)
}

@(test)
test_transaction_v0_roundtrip :: proc(t: ^testing.T) {
	kp, kerr := keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, kerr, Error.None)
	defer keypair_destroy(&kp)
	recipient, rerr := pubkey_from_base58("AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD")
	testing.expect_value(t, rerr, Error.None)
	ix, ix_err := system_transfer(kp.pubkey, recipient, 42)
	testing.expect_value(t, ix_err, Error.None)
	defer instruction_destroy(&ix)
	instructions := [1]Instruction{ix}
	table_key := pubkey_with_prefix(0x99)
	addresses := []Pubkey{recipient}
	tables := [1]Address_Lookup_Table{{key = table_key, addresses = addresses}}
	tx, terr := transaction_new_v0(
		instructions[:], kp.pubkey, fixed_blockhash_test(), tables[:],
	)
	testing.expect_value(t, terr, Error.None)
	defer transaction_destroy(&tx)
	switch &v0 in tx.message {
	case Message:
		testing.expect(t, false)
	case Message_V0:
		testing.expect_value(t, len(v0.address_table_lookups), 1)
		testing.expect(t, v0.address_table_lookups[0].account_key == table_key)
		testing.expect(t, bytes_eq_test(v0.address_table_lookups[0].writable_indexes, []u8{0}))
		testing.expect_value(t, len(v0.address_table_lookups[0].readonly_indexes), 0)
		testing.expect_value(t, len(v0.account_keys), 2)
		testing.expect(t, bytes_eq_test(v0.instructions[0].accounts, []u8{0, 2}))
		testing.expect_value(t, v0.instructions[0].program_id_index, u8(1))
	}
	keypairs := [1]Keypair{kp}
	defer keypair_destroy(&keypairs[0])
	testing.expect_value(t, transaction_sign(&tx, keypairs[:]), Error.None)
	testing.expect(t, transaction_verify(tx))
	raw, serr := transaction_serialize(tx)
	testing.expect_value(t, serr, Error.None)
	defer delete(raw)
	// 1-byte signature count + 64-byte signature, then the 0x80 v0 prefix.
	testing.expect_value(t, raw[65], MESSAGE_VERSION_PREFIX)
	decoded, derr := transaction_deserialize(raw)
	testing.expect_value(t, derr, Error.None)
	defer transaction_destroy(&decoded)
	testing.expect(t, transaction_verify(decoded))
	raw_again, serr2 := transaction_serialize(decoded)
	testing.expect_value(t, serr2, Error.None)
	defer delete(raw_again)
	testing.expect(t, bytes_eq_test(raw, raw_again))
}

@(test)
test_transaction_cleanup_zero_keypair :: proc(t: ^testing.T) {
	// keypair_from_seed / keypair_to_bytes wiping sanity under tracking.
	raw_seed: [32]u8
	kp, err := keypair_from_seed(raw_seed)
	testing.expect_value(t, err, Error.None)
	bytes := keypair_to_bytes(&kp)
	defer mem.zero_explicit(&bytes, size_of(bytes))
	testing.expect_value(t, len(bytes), 64)
	keypair_destroy(&kp)
	testing.expect(t, kp.secret == [32]u8{})
}
