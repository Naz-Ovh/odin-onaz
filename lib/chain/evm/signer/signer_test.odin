package signer

import "core:testing"
import "core:mem"
import types "onaz:chain/evm/types"
import tx "onaz:chain/evm/tx"
import eip712 "onaz:chain/evm/eip712"
import secp "onaz:crypto/secp256k1"
import vault "onaz:crypto/vault"

KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
PHRASE :: "test test test test test test test test test test test junk"
MAIL :: `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Mail":[{"name":"from","type":"Person"},{"name":"to","type":"Person"},{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"Ether Mail","version":"1","chainId":1,"verifyingContract":"0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},"message":{"from":{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},"to":{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},"contents":"Hello, Bob!"}}`

recover :: proc(ctx: ^secp.Context, hash: types.Hash, sig: types.Signature) -> (types.Address, bool) {
	rs := secp.Recoverable_Signature{r = types.u256_to_be_bytes(sig.r), s = types.u256_to_be_bytes(sig.s), recovery_id = sig.y_parity}
	pub, err := secp.recover_xy(ctx, hash, rs)
	return types.address_from_uncompressed_pubkey(pub), err == .None
}

callback :: proc(user: rawptr, hash: types.Hash) -> (types.Signature, Error) {
	return local_sign_hash(cast(^Local_Signer)user, hash)
}

@(test)
test_accounts_and_messages :: proc(t: ^testing.T) {
	local, err := from_hex(KEY)
	testing.expect_value(t, err, .None)
	defer local_destroy(&local)
	hd, herr := from_mnemonic(PHRASE, "")
	testing.expect_value(t, herr, .None)
	s: Signer = hd
	defer signer_destroy(&s)
	want, aerr := types.address_from_hex("0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266")
	testing.expect_value(t, aerr, .None)
	testing.expect(t, signer_address(&s) == want && local.address == want)
	msg := []u8{'h', 'e', 'l', 'l', 'o'}
	sig, serr := signer_sign_message(&s, msg)
	testing.expect_value(t, serr, .None)
	addr, ok := recover(&local.ctx, eip712.personal_sign_hash(msg), sig)
	testing.expect(t, ok && addr == want)
	ext: Signer = External_Signer{user = &local, address = want, sign_hash = callback}
	esig, eerr := signer_sign_message(&ext, msg)
	testing.expect(t, eerr == .None && esig == sig)
	td, terr := eip712.parse_typed_data_json(transmute([]u8)string(MAIL))
	testing.expect_value(t, terr, .None)
	defer eip712.typed_data_destroy(&td)
	ts, tserr := signer_sign_typed_data(&s, &td)
	hash, hasherr := eip712.typed_data_signing_hash(td)
	want_hash, wherr := types.hash_from_hex("0xbe609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2")
	testing.expect(t, wherr == .None && hash == want_hash)
	ext_typed, exerr := signer_sign_typed_data(&ext, &td)
	testing.expect(t, exerr == .None && ext_typed == ts)
	addr, ok = recover(&local.ctx, hash, ts)
	testing.expect(t, tserr == .None && hasherr == .None && ok && addr == want)
}

@(test)
test_transactions_and_authorization :: proc(t: ^testing.T) {
	local, err := from_hex(KEY)
	testing.expect_value(t, err, .None)
	s: Signer = local
	defer signer_destroy(&s)
	ext: Signer = External_Signer{user = &local, address = local.address, sign_hash = callback}
	ctx, cerr := secp.context_create()
	testing.expect_value(t, cerr, .None)
	defer secp.context_destroy(&ctx)
	for unsigned in ([]tx.Tx{tx.Legacy_Tx{chain_id = u64(1), gas_limit = 21000}, tx.Eip1559_Tx{chain_id = 1, gas_limit = 21000}}) {
		signed, serr := signer_sign_tx(&s, unsigned)
		testing.expect_value(t, serr, .None)
		external, exerr := signer_sign_tx(&ext, unsigned)
		testing.expect(t, exerr == .None && external.signature == signed.signature)
		raw, rerr := tx.signed_tx_encode(signed)
		testing.expect_value(t, rerr, .None)
		defer delete(raw)
		decoded, derr := tx.signed_tx_decode(raw)
		testing.expect_value(t, derr, .None)
		defer tx.signed_tx_destroy(&decoded)
		addr, aerr := tx.signed_tx_recover_sender(&ctx, decoded)
		testing.expect(t, aerr == .None && addr == signer_address(&s))
	}
	auth := tx.Authorization{chain_id = types.u256_from_u64(1), nonce = 3}
	sa, aerr := signer_sign_authorization(&s, auth)
	addr, rerr := tx.authorization_recover_authority(&ctx, sa)
	testing.expect(t, aerr == .None && rerr == .None && addr == signer_address(&s))
}

@(test)
test_keystore_and_wipe :: proc(t: ^testing.T) {
	local, err := from_hex(KEY)
	testing.expect_value(t, err, .None)
	defer local_destroy(&local)
	json, jerr := vault.keystore_encrypt(local.secret, "password", vault.KEYSTORE_LIGHT)
	testing.expect_value(t, jerr, .None)
	defer delete(json)
	other, oerr := from_keystore(json, "password")
	testing.expect(t, oerr == .None && other.address == local.address)
	local_destroy(&other)
	testing.expect(t, other.secret == [32]u8{})
	hd, herr := from_mnemonic(PHRASE, "")
	testing.expect_value(t, herr, .None)
	s: Signer = hd
	signer_destroy(&s)
	bytes := mem.slice_ptr(cast(^u8)&s, size_of(s))
	for b in bytes { testing.expect(t, b == 0) }
}
