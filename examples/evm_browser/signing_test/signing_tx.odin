#+build js
package main

import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp "onaz:crypto/secp256k1"

// Sender address for the EIP-155 spec test key 0x4646...46, derived
// independently with Node secp256k1 ECDH + OpenSSL KECCAK-256.
EIP155_SENDER_HEX :: "0x9d8a62f656a8d1615c1294fd71e9cfb3e4855a4f"

addr_byte :: proc(b: u8) -> types.Address {
	addr: types.Address
	for i in 0 ..< 20 {
		addr[i] = b
	}
	return addr
}

hash_byte :: proc(b: u8) -> types.Hash {
	h: types.Hash
	for i in 0 ..< 32 {
		h[i] = b + u8(i)
	}
	return h
}

bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(export, link_name="signing_test_legacy_eip155_vector")
test_legacy_eip155_vector :: proc() -> i32 {
	t := tx.Legacy_Tx{
		chain_id  = 1,
		nonce     = 9,
		gas_price = types.u256_from_u64(20_000_000_000),
		gas_limit = 21000,
		to        = addr_byte(0x35),
		value     = types.u256_from_u64(1_000_000_000_000_000_000),
	}
	unsig, uerr := tx.tx_encode_unsigned(t, context.allocator)
	if uerr != .None {
		return 1
	}
	report_bytes(401, 0, unsig)
	delete(unsig, context.allocator)

	hash, herr := tx.tx_signing_hash(t, context.allocator)
	if herr != .None {
		return 2
	}
	report_bytes(402, 0, hash[:])

	key, key_ok := key_from_hex(EIP155_KEY_HEX)
	if !key_ok {
		return 3
	}
	ctx, cerr := secp.context_create()
	if cerr != secp.Error.None {
		return 4
	}
	defer secp.context_destroy(&ctx)
	signed, serr := tx.tx_sign(&ctx, t, key, context.allocator)
	if serr != .None {
		report_error(403, 20 + i32(serr))
		return 5
	}
	raw, rerr := tx.signed_tx_encode(signed, context.allocator)
	if rerr != .None {
		return 6
	}
	report_bytes(403, 0, raw)
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	if derr != .None {
		delete(raw, context.allocator)
		return 7
	}
	defer tx.signed_tx_destroy(&decoded, context.allocator)
	delete(raw, context.allocator)
	sender, snerr := tx.signed_tx_recover_sender(&ctx, decoded, context.allocator)
	if snerr != .None {
		return 8
	}
	report_bytes(404, 0, sender[:])
	return 0
}

@(export, link_name="signing_test_legacy_roundtrip")
test_legacy_roundtrip :: proc() -> i32 {
	recipient := addr_from_hex("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")
	want_sender := addr_from_hex(ANVIL_ADDR_HEX)
	input := [4]u8{0xde, 0xad, 0xbe, 0xef}
	t := tx.Legacy_Tx{
		chain_id  = 31337,
		nonce     = 5,
		gas_price = types.u256_from_u64(3_000_000_000),
		gas_limit = 21000,
		to        = recipient,
		value     = types.u256_from_u64(12345),
		input     = input[:],
	}
	key, key_ok := key_from_hex(ANVIL_KEY_HEX)
	if !key_ok {
		return 1
	}
	ctx, cerr := secp.context_create()
	if cerr != secp.Error.None {
		return 2
	}
	defer secp.context_destroy(&ctx)
	signed, serr := tx.tx_sign(&ctx, t, key, context.allocator)
	if serr != .None {
		return 3
	}
	raw, rerr := tx.signed_tx_encode(signed, context.allocator)
	if rerr != .None {
		return 4
	}
	defer delete(raw, context.allocator)
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	if derr != .None {
		return 5
	}
	defer tx.signed_tx_destroy(&decoded, context.allocator)
	if tx.tx_type(decoded.tx) != .Legacy {
		return 6
	}
	lt, is_legacy := decoded.tx.(tx.Legacy_Tx)
	if !is_legacy {
		return 7
	}
	chain_id, has_chain := lt.chain_id.?
	to, has_to := lt.to.?
	if !has_chain || chain_id != 31337 || !has_to || to != recipient {
		return 8
	}
	if lt.nonce != 5 || lt.gas_limit != 21000 || !bytes_equal(lt.input, input[:]) {
		return 9
	}
	sender, snerr := tx.signed_tx_recover_sender(&ctx, decoded, context.allocator)
	if snerr != .None || sender != want_sender {
		return 10
	}
	reencoded, reerr := tx.signed_tx_encode(decoded, context.allocator)
	if reerr != .None {
		return 11
	}
	defer delete(reencoded, context.allocator)
	if !bytes_equal(reencoded, raw) {
		return 12
	}
	return 0
}

@(export, link_name="signing_test_eip2930_kat")
test_eip2930_kat :: proc() -> i32 {
	t := tx.Eip2930_Tx{chain_id = 1, gas_limit = 21000}
	unsig, uerr := tx.tx_encode_unsigned(t, context.allocator)
	if uerr != .None {
		return 1
	}
	report_bytes(411, 0, unsig)
	delete(unsig, context.allocator)

	hash, herr := tx.tx_signing_hash(t, context.allocator)
	if herr != .None {
		return 2
	}
	report_bytes(412, 0, hash[:])

	local, lerr := signer.from_hex(ANVIL_KEY_HEX)
	if lerr != signer.Error.None {
		return 3
	}
	s: signer.Signer = local
	defer signer.signer_destroy(&s)
	signed, serr := signer.signer_sign_tx(&s, t, context.allocator)
	if serr != signer.Error.None || !signature_canonical(signed.signature) {
		return 4
	}
	report_signature(413, signed.signature)
	return 0
}

@(export, link_name="signing_test_eip2930_roundtrip")
test_eip2930_roundtrip :: proc() -> i32 {
	recipient := addr_byte(0x22)
	key1 := hash_byte(0xa0)
	key2 := hash_byte(0xb0)
	access := []tx.Access_List_Item{
		{address = addr_byte(0x33), storage_keys = []types.Hash{key1, key2}},
		{address = addr_byte(0x44)},
	}
	input := [3]u8{0x01, 0xff, 0x80}
	t := tx.Eip2930_Tx{
		chain_id    = 31337,
		nonce       = 2,
		gas_price   = types.u256_from_u64(2_000_000_000),
		gas_limit   = 50000,
		to          = recipient,
		value       = types.u256_from_u64(12345),
		input       = input[:],
		access_list = access,
	}
	key, key_ok := key_from_hex(ANVIL_KEY_HEX)
	if !key_ok {
		return 1
	}
	ctx, cerr := secp.context_create()
	if cerr != secp.Error.None {
		return 2
	}
	defer secp.context_destroy(&ctx)
	signed, serr := tx.tx_sign(&ctx, t, key, context.allocator)
	if serr != .None {
		return 3
	}
	raw, rerr := tx.signed_tx_encode(signed, context.allocator)
	if rerr != .None {
		return 4
	}
	defer delete(raw, context.allocator)
	if raw[0] != 0x01 {
		return 5
	}
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	if derr != .None {
		return 6
	}
	defer tx.signed_tx_destroy(&decoded, context.allocator)
	if tx.tx_type(decoded.tx) != .Eip_2930 {
		return 7
	}
	et, is_2930 := decoded.tx.(tx.Eip2930_Tx)
	if !is_2930 {
		return 8
	}
	if et.chain_id != 31337 || et.nonce != 2 || et.gas_limit != 50000 {
		return 9
	}
	to, has_to := et.to.?
	if !has_to || to != recipient || !bytes_equal(et.input, input[:]) {
		return 10
	}
	if len(et.access_list) != 2 || len(et.access_list[0].storage_keys) != 2 {
		return 11
	}
	if et.access_list[0].address != addr_byte(0x33) ||
		et.access_list[0].storage_keys[0] != key1 ||
		et.access_list[0].storage_keys[1] != key2 {
		return 12
	}
	if et.access_list[1].address != addr_byte(0x44) ||
		len(et.access_list[1].storage_keys) != 0 {
		return 13
	}
	sender, snerr := tx.signed_tx_recover_sender(&ctx, decoded, context.allocator)
	if snerr != .None || sender != addr_from_hex(ANVIL_ADDR_HEX) {
		return 14
	}
	reencoded, reerr := tx.signed_tx_encode(decoded, context.allocator)
	if reerr != .None {
		return 15
	}
	defer delete(reencoded, context.allocator)
	if !bytes_equal(reencoded, raw) {
		return 16
	}
	return 0
}

@(export, link_name="signing_test_eip7702_kat")
test_eip7702_kat :: proc() -> i32 {
	zero_addr: types.Address
	auth := tx.Signed_Authorization{
		auth = tx.Authorization{
			chain_id = types.U256_ZERO,
			address  = zero_addr,
			nonce    = 0,
		},
		signature = types.Signature{
			r        = types.u256_from_u64(1),
			s        = types.u256_from_u64(2),
			y_parity = 0,
		},
	}
	auth_list := []tx.Signed_Authorization{auth}
	t := tx.Eip7702_Tx{
		chain_id           = 1,
		gas_limit          = 21000,
		to                 = zero_addr,
		authorization_list = auth_list,
	}
	unsig, uerr := tx.tx_encode_unsigned(t, context.allocator)
	if uerr != .None {
		return 1
	}
	report_bytes(421, 0, unsig)
	delete(unsig, context.allocator)

	hash, herr := tx.tx_signing_hash(t, context.allocator)
	if herr != .None {
		return 2
	}
	report_bytes(422, 0, hash[:])

	key, key_ok := key_from_hex(ANVIL_KEY_HEX)
	if !key_ok {
		return 3
	}
	ctx, cerr := secp.context_create()
	if cerr != secp.Error.None {
		return 4
	}
	defer secp.context_destroy(&ctx)
	signed, serr := tx.tx_sign(&ctx, t, key, context.allocator)
	if serr != .None || !signature_canonical(signed.signature) {
		return 5
	}
	report_signature(423, signed.signature)
	raw, rerr := tx.signed_tx_encode(signed, context.allocator)
	if rerr != .None {
		return 6
	}
	defer delete(raw, context.allocator)
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	if derr != .None {
		return 7
	}
	defer tx.signed_tx_destroy(&decoded, context.allocator)
	if tx.tx_type(decoded.tx) != .Eip_7702 {
		return 8
	}
	sender, snerr := tx.signed_tx_recover_sender(&ctx, decoded, context.allocator)
	if snerr != .None {
		return 9
	}
	report_bytes(424, 0, sender[:])
	return 0
}

@(export, link_name="signing_test_eip7702_auth_kat")
test_eip7702_auth_kat :: proc() -> i32 {
	auth := tx.Authorization{
		chain_id = types.u256_from_u64(31337),
		address  = addr_byte(0x11),
		nonce    = 7,
	}
	hash, herr := tx.authorization_signing_hash(auth, context.allocator)
	if herr != .None {
		return 1
	}
	report_bytes(431, 0, hash[:])

	key, key_ok := key_from_hex(ANVIL_KEY_HEX)
	if !key_ok {
		return 2
	}
	ctx, cerr := secp.context_create()
	if cerr != secp.Error.None {
		return 3
	}
	defer secp.context_destroy(&ctx)
	sa, serr := tx.authorization_sign(&ctx, auth, key, context.allocator)
	if serr != .None || !signature_canonical(sa.signature) {
		return 4
	}
	report_signature(432, sa.signature)
	authority, aerr := tx.authorization_recover_authority(&ctx, sa, context.allocator)
	if aerr != .None {
		return 5
	}
	report_bytes(433, 0, authority[:])
	return 0
}

@(export, link_name="signing_test_eip7702_roundtrip")
test_eip7702_roundtrip :: proc() -> i32 {
	dep_addr := addr_byte(0x11)
	recipient := addr_byte(0x22)
	auth := tx.Authorization{
		chain_id = types.u256_from_u64(31337),
		address  = dep_addr,
		nonce    = 7,
	}
	key, key_ok := key_from_hex(ANVIL_KEY_HEX)
	if !key_ok {
		return 1
	}
	ctx, cerr := secp.context_create()
	if cerr != secp.Error.None {
		return 2
	}
	defer secp.context_destroy(&ctx)
	sa, saerr := tx.authorization_sign(&ctx, auth, key, context.allocator)
	if saerr != .None {
		return 3
	}
	auth_list := []tx.Signed_Authorization{sa}
	access := []tx.Access_List_Item{
		{address = addr_byte(0x77), storage_keys = []types.Hash{hash_byte(0xd0)}},
	}
	input := [1]u8{0x01}
	t := tx.Eip7702_Tx{
		chain_id                 = 31337,
		nonce                    = 1,
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(20_000_000_000),
		gas_limit                = 80000,
		to                       = recipient,
		value                    = types.u256_from_u64(42),
		input                    = input[:],
		access_list              = access,
		authorization_list       = auth_list,
	}
	signed, serr := tx.tx_sign(&ctx, t, key, context.allocator)
	if serr != .None {
		return 4
	}
	raw, rerr := tx.signed_tx_encode(signed, context.allocator)
	if rerr != .None {
		return 5
	}
	defer delete(raw, context.allocator)
	if raw[0] != 0x04 {
		return 6
	}
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	if derr != .None {
		return 7
	}
	defer tx.signed_tx_destroy(&decoded, context.allocator)
	if tx.tx_type(decoded.tx) != .Eip_7702 {
		return 8
	}
	et, is_7702 := decoded.tx.(tx.Eip7702_Tx)
	if !is_7702 {
		return 9
	}
	if et.to != recipient || len(et.authorization_list) != 1 {
		return 10
	}
	da := et.authorization_list[0]
	if da.auth.chain_id != auth.chain_id || da.auth.address != dep_addr ||
		da.auth.nonce != 7 || da.signature != sa.signature {
		return 11
	}
	want := addr_from_hex(ANVIL_ADDR_HEX)
	sender, snerr := tx.signed_tx_recover_sender(&ctx, decoded, context.allocator)
	if snerr != .None || sender != want {
		return 12
	}
	authority, aerr := tx.authorization_recover_authority(&ctx, da, context.allocator)
	if aerr != .None || authority != want {
		return 13
	}
	reencoded, reerr := tx.signed_tx_encode(decoded, context.allocator)
	if reerr != .None {
		return 14
	}
	defer delete(reencoded, context.allocator)
	if !bytes_equal(reencoded, raw) {
		return 15
	}
	return 0
}
