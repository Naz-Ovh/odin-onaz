package wallet

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import bip39 "onaz:crypto/bip39"
import vault "onaz:crypto/vault"
import secp "onaz:crypto/secp256k1"
import types "onaz:chain/evm/types"
import evm_tx "onaz:chain/evm/tx"
import eip712 "onaz:chain/evm/eip712"
import solana "onaz:chain/solana/core"
import sui "onaz:chain/sui/core"
import hedera "onaz:chain/hedera/core"

TEST_PHRASE :: "test test test test test test test test test test test junk"
TEST_PASSWORD :: "correct horse battery staple"

// Vectors for TEST_PHRASE account 0 (seed pinned in crypto/bip32 and
// crypto/slip10 tests; Hedera values computed independently with Python
// hashlib/cryptography and cross-checked with hedera_core's mnemonic proc).
EVM_ADDR_0 :: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"
SOLANA_ADDR_0 :: "oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96"
SUI_ADDR_0 :: "0xc88ef07b9b8b2fc3b7daad9478f4e1337f01792e2eab9c3794494e610636026e"
HEDERA_ED_ADDR_0 :: "474b972b2e23d4c1c95b4037daa7f4a75ffb0c7101403dbbd0c642c88897819d"
HEDERA_ECDSA_ADDR_0 :: "038318535b54105d4a7aae60c08fc45f9687181b4fdfc625bd1a753fa7397fed75"

ANVIL_SECRET_0_HEX :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

@(private)
to_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	digits := "0123456789abcdef"
	out, err := make([]u8, len(data) * 2, allocator)
	if err != nil {
		return ""
	}
	for b, i in data {
		out[2 * i] = digits[b >> 4]
		out[2 * i + 1] = digits[b & 0x0f]
	}
	return transmute(string)out
}

@(private)
decode_hex32 :: proc(s: string) -> [32]u8 {
	out: [32]u8
	for i in 0 ..< 32 {
		hi := hex_value(s[2 * i])
		lo := hex_value(s[2 * i + 1])
		out[i] = (hi << 4) | lo
	}
	return out
}

@(private)
hex_value :: proc(c: u8) -> u8 {
	if c >= '0' && c <= '9' {
		return c - '0'
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10
	}
	return 0
}

@(private)
all_zero :: proc(ptr: rawptr, size: int) -> bool {
	bytes := mem.slice_ptr(cast(^u8)ptr, size)
	for b in bytes {
		if b != 0 {
			return false
		}
	}
	return true
}

@(private)
temp_wallet_path :: proc(t: ^testing.T) -> (out_dir: string, out_path: string) {
	dir, derr := os.make_directory_temp("", "onaz-wallet-test-*", context.allocator)
	if derr != nil {
		testing.expect(t, false)
		return "", ""
	}
	path, cerr := strings.concatenate({dir, "/wallet.owal"}, context.allocator)
	if cerr != nil {
		testing.expect(t, false)
		return dir, ""
	}
	return dir, path
}

@(private)
cleanup_temp_path :: proc(dir, path: string) {
	delete(path, context.allocator)
	_ = os.remove_all(dir)
	delete(dir, context.allocator)
}

@(private)
recover_evm_message :: proc(msg: []u8, sig: types.Signature) -> (types.Address, bool) {
	ctx, cerr := secp.context_create()
	if cerr != .None {
		return {}, false
	}
	defer secp.context_destroy(&ctx)
	rs := secp.Recoverable_Signature{
		r = types.u256_to_be_bytes(sig.r),
		s = types.u256_to_be_bytes(sig.s),
		recovery_id = sig.y_parity,
	}
	xy, rerr := secp.recover_xy(&ctx, eip712.personal_sign_hash(msg), rs)
	if rerr != .None {
		return {}, false
	}
	return types.address_from_uncompressed_pubkey(xy), true
}

@(test)
test_mnemonic_vectors_all_chains :: proc(t: ^testing.T) {
	seed, serr := bip39.to_seed(TEST_PHRASE, "")
	testing.expect_value(t, serr, bip39.Error.None)
	defer mem.zero_explicit(&seed, size_of(seed))

	// Low-level derivation matches the pinned vectors for every chain.
	expected_secrets := [5]string{
		ANVIL_SECRET_0_HEX,
		"a01c67efb5cb8f62f15907a9fcf124c73d2695c8a9a31f21c05742a31ca1dc72",
		"e7df08d4e94c91bff2beb8ec2a737723c0eb97f9663512984f13720a5c00cfbb",
		"0d6b0ada2644e1d380943b33806c519d62cfd4aaffd8af40ba83b43e4ac98ee5",
		ANVIL_SECRET_0_HEX,
	}
	expected_addrs := [5]string{
		EVM_ADDR_0,
		SOLANA_ADDR_0,
		SUI_ADDR_0,
		HEDERA_ED_ADDR_0,
		HEDERA_ECDSA_ADDR_0,
	}
	for chain_int in 0 ..< 5 {
		chain := Chain(chain_int)
		secret, derr := derive_secret(seed[:], chain, 0)
		testing.expect_value(t, derr, Error.None)
		hex := to_hex(secret[:])
		testing.expectf(t, hex == expected_secrets[int(chain)], "chain %v secret mismatch", chain)
		delete(hex)
		addr, aerr := address_of(chain, secret)
		testing.expect_value(t, aerr, Error.None)
		testing.expectf(t, addr == expected_addrs[int(chain)], "chain %v address mismatch: %s", chain, addr)
		delete(addr)
		mem.zero_explicit(&secret, size_of(secret))
	}

	// Hedera's own published vector from chain/hedera/core keys_test.odin.
	hedera_phrase := "inmate flip alley wear offer often piece magnet surge toddler submit right radio absent pear floor belt raven price stove replace reduce plate home"
	hseed, hserr := bip39.to_seed(hedera_phrase, "")
	testing.expect_value(t, hserr, bip39.Error.None)
	defer mem.zero_explicit(&hseed, size_of(hseed))
	hsecret, hderr := derive_secret(hseed[:], .Hedera_Ed25519, 0)
	testing.expect_value(t, hderr, Error.None)
	defer mem.zero_explicit(&hsecret, size_of(hsecret))
	hhex := to_hex(hsecret[:])
	testing.expect_value(t, hhex, "f8dcc99a1ced1cc59bc2fee161c26ca6d6af657da9aa654da724441343ecd16f")
	delete(hhex)
	haddr, haerr := address_of(.Hedera_Ed25519, hsecret)
	testing.expect_value(t, haerr, Error.None)
	testing.expect_value(t, haddr, "2e42c9f5a5cdbde64afa65ce3dbaf013d5f9ff8d177f6ef4eb89fbe8c084ec0d")
	delete(haddr)
	// hedera_core's own mnemonic proc agrees with derive_secret.
	ref_key, rerr := hedera.ed25519_key_from_mnemonic(TEST_PHRASE, "", 0)
	testing.expect_value(t, rerr, hedera.Error.None)
	defer mem.zero_explicit(&ref_key, size_of(ref_key))
	testing.expect(t, ref_key.secret == decode_hex32("0d6b0ada2644e1d380943b33806c519d62cfd4aaffd8af40ba83b43e4ac98ee5"))

	// Wallet import produces the same account addresses.
	w, ierr := wallet_import_mnemonic(TEST_PHRASE, "", TEST_PASSWORD, context.allocator, LIGHT_KDF)
	testing.expect_value(t, ierr, Error.None)
	defer wallet_destroy(&w)
	for chain_int in 0 ..< 5 {
		chain := Chain(chain_int)
		handle, aerr := account_add(&w, chain, 0, "acct")
		testing.expect_value(t, aerr, Error.None)
		addr, gerr := account_address(&w, handle)
		testing.expect_value(t, gerr, Error.None)
		testing.expectf(t, addr == expected_addrs[int(chain)], "wallet chain %v address mismatch: %s", chain, addr)
	}
	_, dup_err := account_add(&w, .Evm, 0, "dup")
	testing.expect_value(t, dup_err, .Account_Exists)
	_, idx_err := account_add(&w, .Evm, 0x8000_0000, "bad")
	testing.expect_value(t, idx_err, .Invalid_Index)

	// Hedera account-id mapping overrides account_address for that account.
	hedera_handle := Account_Handle(3)
	testing.expect_value(t, hedera_id_set(&w, hedera_handle, "0.0.1234-vfmkw"), Error.None)
	mapped, merr := account_address(&w, hedera_handle)
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, mapped, "0.0.1234-vfmkw")
	got_id, has_id := hedera_id_get(&w, hedera_handle)
	testing.expect(t, has_id && got_id == "0.0.1234-vfmkw")
	testing.expect_value(t, hedera_id_set(&w, Account_Handle(0), "0.0.1"), .Invalid_Chain)
	besides, berr := account_address(&w, hedera_handle + 1)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, besides, HEDERA_ECDSA_ADDR_0)
}

@(test)
test_create_save_load_unlock_sign_roundtrip :: proc(t: ^testing.T) {
	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)

	w, phrase, cerr := wallet_create(TEST_PASSWORD, .W12, context.allocator, LIGHT_KDF)
	testing.expect_value(t, cerr, Error.None)
	testing.expect(t, len(phrase) > 0)
	defer {
		mem.zero_explicit(raw_data(phrase), len(phrase))
		delete(phrase, context.allocator)
	}
	defer wallet_destroy(&w)
	testing.expect(t, wallet_unlocked(&w))
	main_handle, main_err := account_add(&w, .Evm, 0, "main")
	testing.expect_value(t, main_err, Error.None)
	testing.expect_value(t, main_handle, 0)
	created_addr, created_addr_err := account_address(&w, main_handle)
	testing.expect_value(t, created_addr_err, Error.None)

	msg := transmute([]u8)string("round trip message")
	sig, serr := sign_message(&w, 0, msg)
	testing.expect_value(t, serr, Error.None)
	if v, ok := sig.(types.Signature); ok {
		addr, recovered := recover_evm_message(msg, v)
		want, _ := types.address_from_hex(created_addr)
		testing.expect(t, recovered && addr == want)
	} else {
		testing.expect(t, false)
	}
	message_signature_destroy(&sig)

	wallet_lock(&w)
	testing.expect(t, !wallet_unlocked(&w))
	testing.expect(t, all_zero(&w.seed, size_of(w.seed)))
	testing.expect(t, all_zero(&w.imported_key, size_of(w.imported_key)))
	_, locked_addr_err := account_add(&w, .Solana, 0, "locked")
	testing.expect_value(t, locked_addr_err, .Locked)
	_, locked_sign_err := sign_message(&w, 0, msg)
	testing.expect_value(t, locked_sign_err, .Locked)
	_, locked_tx_err := sign_transaction(&w, 0, Tx_Payload(Sui_Transaction_Data{bytes = msg}))
	testing.expect_value(t, locked_tx_err, .Locked)

	testing.expect_value(t, wallet_save(&w, path), Error.None)

	loaded, lerr := wallet_load(path, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer wallet_destroy(&loaded)
	testing.expect(t, !wallet_unlocked(&loaded))
	accounts := account_list(&loaded)
	testing.expect_value(t, len(accounts), 1)
	testing.expect_value(t, accounts[0].chain, Chain.Evm)
	testing.expect_value(t, accounts[0].label, "main")
	testing.expect_value(t, accounts[0].address_string, created_addr)
	_, still_locked := sign_message(&loaded, 0, msg)
	testing.expect_value(t, still_locked, .Locked)
	testing.expect_value(t, wallet_unlock(&loaded, "wrong password"), .Invalid_Password)
	testing.expect(t, !wallet_unlocked(&loaded))
	testing.expect(t, all_zero(&loaded.seed, size_of(loaded.seed)))
	testing.expect_value(t, wallet_unlock(&loaded, TEST_PASSWORD), Error.None)
	testing.expect(t, wallet_unlocked(&loaded))
	testing.expect(t, !all_zero(&loaded.seed, size_of(loaded.seed)))

	sig2, serr2 := sign_message(&loaded, 0, msg)
	testing.expect_value(t, serr2, Error.None)
	if v2, ok := sig2.(types.Signature); ok {
		addr, recovered := recover_evm_message(msg, v2)
		want, werr := types.address_from_hex(created_addr)
		testing.expect_value(t, werr, .None)
		testing.expect(t, recovered && addr == want)
	} else {
		testing.expect(t, false)
	}
	message_signature_destroy(&sig2)

	// Change password: wrong old password fails, correct one re-seals.
	testing.expect_value(t, wallet_change_password(&loaded, "nope", "new password"), .Invalid_Password)
	testing.expect_value(t, wallet_change_password(&loaded, TEST_PASSWORD, "new password"), Error.None)
	wallet_lock(&loaded)
	testing.expect_value(t, wallet_unlock(&loaded, TEST_PASSWORD), .Invalid_Password)
	testing.expect_value(t, wallet_unlock(&loaded, "new password"), Error.None)
	testing.expect_value(t, wallet_save(&loaded, path), Error.None)

	reloaded, rerr := wallet_load(path, context.allocator)
	testing.expect_value(t, rerr, Error.None)
	defer wallet_destroy(&reloaded)
	testing.expect_value(t, wallet_unlock(&reloaded, "new password"), Error.None)
	msg3 := transmute([]u8)string("after password change")
	sig3, serr3 := sign_message(&reloaded, 0, msg3)
	testing.expect_value(t, serr3, Error.None)
	if v3, ok := sig3.(types.Signature); ok {
		addr, recovered := recover_evm_message(msg3, v3)
		want, _ := types.address_from_hex(created_addr)
		testing.expect(t, recovered && addr == want)
	} else {
		testing.expect(t, false)
	}
	message_signature_destroy(&sig3)
}

@(test)
test_tampered_file_is_corrupt :: proc(t: ^testing.T) {
	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)
	w, ierr := wallet_import_mnemonic(TEST_PHRASE, "", TEST_PASSWORD, context.allocator, LIGHT_KDF)
	testing.expect_value(t, ierr, Error.None)
	defer wallet_destroy(&w)
	testing.expect_value(t, wallet_save(&w, path), Error.None)
	original, oerr := vault.load_file(path, context.allocator)
	testing.expect_value(t, oerr, vault.Error.None)
	defer delete(original, context.allocator)

	// Flip a byte in the vault ciphertext region and rewrite the checksum-
	// invalid file: wallet_load must reject it as .Corrupt.
	tampered, terr := make([]u8, len(original), context.allocator)
	testing.expect(t, terr == nil)
	defer delete(tampered, context.allocator)
	copy(tampered, original)
	tampered[len(tampered) / 2] ~= 0xff
	testing.expect_value(t, vault.save_file(path, tampered), vault.Error.None)
	_, lerr := wallet_load(path, context.allocator)
	testing.expect_value(t, lerr, .Corrupt)

	// Flip a metadata byte; the trailing checksum catches it too.
	copy(tampered, original)
	tampered[FILE_PREFIX_SIZE] ~= 0x01
	testing.expect_value(t, vault.save_file(path, tampered), vault.Error.None)
	_, lerr2 := wallet_load(path, context.allocator)
	testing.expect_value(t, lerr2, .Corrupt)

	// Truncation is corrupt as well.
	testing.expect_value(t, vault.save_file(path, tampered[:len(tampered) - 10]), vault.Error.None)
	_, lerr3 := wallet_load(path, context.allocator)
	testing.expect_value(t, lerr3, .Corrupt)
}

@(test)
test_imported_key_wallet :: proc(t: ^testing.T) {
	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)
	secret := decode_hex32(ANVIL_SECRET_0_HEX)
	defer mem.zero_explicit(&secret, size_of(secret))
	w, ierr := wallet_import_key(.Evm, secret, TEST_PASSWORD, context.allocator, LIGHT_KDF)
	testing.expect_value(t, ierr, Error.None)
	defer wallet_destroy(&w)
	accounts := account_list(&w)
	testing.expect_value(t, len(accounts), 1)
	testing.expect_value(t, accounts[0].label, IMPORTED_LABEL)
	testing.expect_value(t, accounts[0].address_string, EVM_ADDR_0)
	_, no_seed := account_add(&w, .Evm, 1, "more")
	testing.expect_value(t, no_seed, .No_Seed)

	msg := transmute([]u8)string("imported key message")
	sig, serr := sign_message(&w, 0, msg)
	testing.expect_value(t, serr, Error.None)
	if v, ok := sig.(types.Signature); ok {
		addr, recovered := recover_evm_message(msg, v)
		want, _ := types.address_from_hex(EVM_ADDR_0)
		testing.expect(t, recovered && addr == want)
	} else {
		testing.expect(t, false)
	}
	message_signature_destroy(&sig)

	wallet_lock(&w)
	testing.expect(t, all_zero(&w.imported_key, size_of(w.imported_key)))
	testing.expect(t, all_zero(&w.seed, size_of(w.seed)))
	testing.expect_value(t, wallet_save(&w, path), Error.None)
	loaded, lerr := wallet_load(path, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer wallet_destroy(&loaded)
	testing.expect_value(t, wallet_unlock(&loaded, TEST_PASSWORD), Error.None)
	sig2, serr2 := sign_message(&loaded, 0, msg)
	testing.expect_value(t, serr2, Error.None)
	message_signature_destroy(&sig2)

	bad_secret: [32]u8
	_, bad_err := wallet_import_key(.Evm, bad_secret, TEST_PASSWORD, context.allocator, LIGHT_KDF)
	testing.expect_value(t, bad_err, .Invalid_Secret)
}

@(test)
test_per_chain_message_signatures_verify :: proc(t: ^testing.T) {
	w, ierr := wallet_import_mnemonic(TEST_PHRASE, "", TEST_PASSWORD, context.allocator, LIGHT_KDF)
	testing.expect_value(t, ierr, Error.None)
	defer wallet_destroy(&w)
	handles: [5]Account_Handle
	for chain_int in 0 ..< 5 {
		chain := Chain(chain_int)
		h, aerr := account_add(&w, chain, 0, "verify")
		testing.expect_value(t, aerr, Error.None)
		handles[int(chain)] = h
	}
	msg := transmute([]u8)string("verify me on every chain")

	// EVM: EIP-191 personal_sign, recover to the account address.
	evm_sig, evm_err := sign_message(&w, handles[int(Chain.Evm)], msg)
	testing.expect_value(t, evm_err, Error.None)
	switch v in evm_sig {
	case types.Signature:
		addr, ok := recover_evm_message(msg, v)
		want, _ := types.address_from_hex(EVM_ADDR_0)
		testing.expect(t, ok && addr == want)
		_, bad := recover_evm_message(transmute([]u8)string("other"), v)
		_ = bad
	case solana.Signature, string, hedera.Signature:
		testing.expect(t, false)
	}
	message_signature_destroy(&evm_sig)

	// Solana: raw Ed25519.
	sol_handle := handles[int(Chain.Solana)]
	sol_addr, _ := account_address(&w, sol_handle)
	sol_pub, pub_err := solana.pubkey_from_base58(sol_addr)
	testing.expect_value(t, pub_err, solana.Error.None)
	sol_sig, sol_err := sign_message(&w, sol_handle, msg)
	testing.expect_value(t, sol_err, Error.None)
	switch v in sol_sig {
	case solana.Signature:
		testing.expect(t, solana.signature_verify(sol_pub, msg, v))
		testing.expect(t, !solana.signature_verify(sol_pub, transmute([]u8)string("other"), v))
	case types.Signature, string, hedera.Signature:
		testing.expect(t, false)
	}
	message_signature_destroy(&sol_sig)

	// Sui: personal-message intent, base64 serialized signature.
	sui_kp, kp_err := sui.keypair_from_mnemonic(TEST_PHRASE, "", 0)
	testing.expect_value(t, kp_err, sui.Error.None)
	defer sui.keypair_wipe(&sui_kp)
	sui_sig, sui_err := sign_message(&w, handles[int(Chain.Sui)], msg)
	testing.expect_value(t, sui_err, Error.None)
	switch v in sui_sig {
	case string:
		ok, verr := sui.verify_personal_message_signature(sui_kp.public_key, msg, v)
		testing.expect(t, verr == sui.Error.None && ok)
		ok2, verr2 := sui.verify_personal_message_signature(sui_kp.public_key, transmute([]u8)string("other"), v)
		testing.expect(t, verr2 == sui.Error.None && !ok2)
	case types.Signature, solana.Signature, hedera.Signature:
		testing.expect(t, false)
	}
	message_signature_destroy(&sui_sig)

	// Hedera Ed25519: raw EdDSA.
	hed_ed_key, hed_ed_err := hedera.ed25519_key_from_mnemonic(TEST_PHRASE, "", 0)
	testing.expect_value(t, hed_ed_err, hedera.Error.None)
	hed_ed_pub := hedera.ed25519_public_key(hed_ed_key)
	hed_ed_sig, hed_ed_sign_err := sign_message(&w, handles[int(Chain.Hedera_Ed25519)], msg)
	testing.expect_value(t, hed_ed_sign_err, Error.None)
	switch v in hed_ed_sig {
	case hedera.Signature:
		testing.expect(t, hedera.ed25519_verify(hed_ed_pub, msg, v))
		testing.expect(t, !hedera.ed25519_verify(hed_ed_pub, transmute([]u8)string("other"), v))
	case types.Signature, solana.Signature, string:
		testing.expect(t, false)
	}
	message_signature_destroy(&hed_ed_sig)

	// Hedera ECDSA: secp256k1 over keccak256(msg).
	hed_ec_secret := decode_hex32(ANVIL_SECRET_0_HEX)
	defer mem.zero_explicit(&hed_ec_secret, size_of(hed_ec_secret))
	hed_ec_key, hed_ec_err := hedera.key_from_ecdsa_secret(hed_ec_secret)
	testing.expect_value(t, hed_ec_err, hedera.Error.None)
	defer hedera.key_wipe(&hed_ec_key)
	hed_ec_pub, pub_ec_err := hedera.key_public_key(hed_ec_key)
	testing.expect_value(t, pub_ec_err, hedera.Error.None)
	hed_ec_sig, hed_ec_sign_err := sign_message(&w, handles[int(Chain.Hedera_Ecdsa)], msg)
	testing.expect_value(t, hed_ec_sign_err, Error.None)
	switch v in hed_ec_sig {
	case hedera.Signature:
		testing.expect(t, hedera.key_verify(hed_ec_pub, msg, v))
		testing.expect(t, !hedera.key_verify(hed_ec_pub, transmute([]u8)string("other"), v))
	case types.Signature, solana.Signature, string:
		testing.expect(t, false)
	}
	message_signature_destroy(&hed_ec_sig)
}

@(test)
test_transaction_signing_dispatch :: proc(t: ^testing.T) {
	w, ierr := wallet_import_mnemonic(TEST_PHRASE, "", TEST_PASSWORD, context.allocator, LIGHT_KDF)
	testing.expect_value(t, ierr, Error.None)
	defer wallet_destroy(&w)
	evm_h, _ := account_add(&w, .Evm, 0, "evm")
	sol_h, _ := account_add(&w, .Solana, 0, "sol")
	sui_h, _ := account_add(&w, .Sui, 0, "sui")
	hed_h, _ := account_add(&w, .Hedera_Ed25519, 0, "hed")

	// EVM legacy transaction sign + decode + recover sender.
	unsigned := evm_tx.Tx(evm_tx.Legacy_Tx{chain_id = u64(1), gas_limit = 21000})
	signed, serr := sign_transaction(&w, evm_h, Tx_Payload(unsigned))
	testing.expect_value(t, serr, Error.None)
	switch &v in signed {
	case Evm_Signed_Tx:
		ctx, cerr := secp.context_create()
		testing.expect_value(t, cerr, secp.Error.None)
		defer secp.context_destroy(&ctx)
		decoded, derr := evm_tx.signed_tx_decode(v.bytes)
		testing.expect_value(t, derr, evm_tx.Error.None)
		defer evm_tx.signed_tx_destroy(&decoded)
		recovered, rerr := evm_tx.signed_tx_recover_sender(&ctx, decoded)
		testing.expect_value(t, rerr, evm_tx.Error.None)
		want, _ := types.address_from_hex(EVM_ADDR_0)
		testing.expect(t, recovered == want)
	case Solana_Signed_Tx, Sui_Tx_Signature, Hedera_Signed_Tx:
		testing.expect(t, false)
	}
	signed_transaction_destroy(&signed)

	// Solana transaction sign + deserialize + verify.
	seed, seed_err := bip39.to_seed(TEST_PHRASE, "")
	testing.expect_value(t, seed_err, bip39.Error.None)
	defer mem.zero_explicit(&seed, size_of(seed))
	sol_kp, kp_err := solana.keypair_from_solana_account(seed[:], 0)
	testing.expect_value(t, kp_err, solana.Error.None)
	defer solana.keypair_destroy(&sol_kp)
	memo_ix, ix_err := solana.memo(transmute([]u8)string("hello"))
	testing.expect_value(t, ix_err, solana.Error.None)
	defer solana.instruction_destroy(&memo_ix)
	instructions := [1]solana.Instruction{memo_ix}
	sol_tx, tx_err := solana.transaction_new(instructions[:], sol_kp.pubkey, solana.Hash{})
	testing.expect_value(t, tx_err, solana.Error.None)
	signed_sol, sol_sign_err := sign_transaction(&w, sol_h, Tx_Payload(sol_tx))
	testing.expect_value(t, sol_sign_err, Error.None)
	switch &v in signed_sol {
	case Solana_Signed_Tx:
		decoded_tx, sol_decode_err := solana.transaction_deserialize(v.bytes)
		testing.expect_value(t, sol_decode_err, solana.Error.None)
		testing.expect(t, solana.transaction_verify(decoded_tx))
		solana.transaction_destroy(&decoded_tx)
	case Evm_Signed_Tx, Sui_Tx_Signature, Hedera_Signed_Tx:
		testing.expect(t, false)
	}
	signed_transaction_destroy(&signed_sol)
	// Signing a Versioned_Message payload returns the raw 64-byte signature.
	switch m in sol_tx.message {
	case solana.Message:
		signed_msg, msg_err := sign_transaction(&w, sol_h, Tx_Payload(sol_tx.message))
		testing.expect_value(t, msg_err, Error.None)
		switch &v in signed_msg {
		case Solana_Signed_Tx:
			testing.expect_value(t, len(v.bytes), solana.SIGNATURE_BYTES)
		case Evm_Signed_Tx, Sui_Tx_Signature, Hedera_Signed_Tx:
			testing.expect(t, false)
		}
		signed_transaction_destroy(&signed_msg)
	case solana.Message_V0:
		_ = m
	}
	solana.transaction_destroy(&sol_tx)

	// Sui TransactionData bytes -> base64 signature verified by sui.core.
	sui_tx_bytes := []u8{1, 2, 3, 4, 5}
	signed_sui, sui_sign_err := sign_transaction(&w, sui_h, Tx_Payload(Sui_Transaction_Data{bytes = sui_tx_bytes}))
	testing.expect_value(t, sui_sign_err, Error.None)
	switch &v in signed_sui {
	case Sui_Tx_Signature:
		sui_kp, kerr := sui.keypair_from_mnemonic(TEST_PHRASE, "", 0)
		testing.expect_value(t, kerr, sui.Error.None)
		defer sui.keypair_wipe(&sui_kp)
		ok, verr := sui.verify_transaction_signature(sui_kp.public_key, sui_tx_bytes, v.signature)
		testing.expect(t, verr == sui.Error.None && ok)
	case Evm_Signed_Tx, Solana_Signed_Tx, Hedera_Signed_Tx:
		testing.expect(t, false)
	}
	signed_transaction_destroy(&signed_sui)

	// Hedera TransactionBody bytes -> outer Transaction verified by hedera.core.
	body, body_err := hedera.transfer_hbar(
		hedera.Account_Id{num = 1001},
		hedera.Account_Id{num = 1002},
		1000,
		hedera.Account_Id{num = 3},
		hedera.Timestamp{seconds = 1700000000},
		100000,
		"hi",
		context.allocator,
	)
	testing.expect_value(t, body_err, hedera.Error.None)
	defer hedera.transaction_body_destroy(&body, context.allocator)
	body_bytes, bytes_err := hedera.body_to_bytes(body, context.allocator)
	testing.expect_value(t, bytes_err, hedera.Error.None)
	defer delete(body_bytes, context.allocator)
	signed_hed, hed_sign_err := sign_transaction(&w, hed_h, Tx_Payload(Hedera_Body{bytes = body_bytes}))
	testing.expect_value(t, hed_sign_err, Error.None)
	switch &v in signed_hed {
	case Hedera_Signed_Tx:
		testing.expect(t, hedera.transaction_verify(v.bytes, context.allocator))
	case Evm_Signed_Tx, Solana_Signed_Tx, Sui_Tx_Signature:
		testing.expect(t, false)
	}
	signed_transaction_destroy(&signed_hed)

	// Payload/account chain mismatches fail.
	_, mismatch := sign_transaction(&w, evm_h, Tx_Payload(Hedera_Body{bytes = body_bytes}))
	testing.expect_value(t, mismatch, .Payload_Mismatch)
}

@(test)
test_derive_secret_rejects_bad_index_and_secret :: proc(t: ^testing.T) {
	seed, serr := bip39.to_seed(TEST_PHRASE, "")
	testing.expect_value(t, serr, bip39.Error.None)
	defer mem.zero_explicit(&seed, size_of(seed))
	_, idx_err := derive_secret(seed[:], .Evm, 0x8000_0000)
	testing.expect_value(t, idx_err, .Invalid_Index)
	_, short_err := derive_secret(seed[:3], .Solana, 0)
	testing.expect_value(t, short_err, .Derivation_Failed)
	_, bad_pub := address_from_public(.Solana, seed[:16])
	testing.expect_value(t, bad_pub, .Invalid_Public_Key)
	zero: [32]u8
	_, bad_secret := address_of(.Evm, zero)
	testing.expect_value(t, bad_secret, .Invalid_Secret)
}

@(test)
test_u32_length_bound_rejects_oversize :: proc(t: ^testing.T) {
	testing.expect(t, fits_u32(0))
	testing.expect(t, fits_u32(u64(max(u32))))
	testing.expect(t, !fits_u32(u64(max(u32)) + 1))
	data := []u8{0, 0}
	pos := 0
	_, ok := read_bytes(data, &pos, max(u32))
	testing.expect(t, !ok)
	testing.expect_value(t, pos, 0)
}
