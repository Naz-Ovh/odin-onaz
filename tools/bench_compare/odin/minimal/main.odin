package main

import "core:fmt"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"

main :: proc() {
	ctx, cerr := secp256k1.context_create()
	assert(cerr == .None)
	defer secp256k1.context_destroy(&ctx)
	to, aerr := types.address_from_hex("0x70997970c51812dc3a010c7d01b50e0d17dc79c8")
	assert(aerr == .None)
	priv: secp256k1.Secret_Key
	_, derr := types.hex_decode_buf(
		"ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80",
		priv[:],
	)
	assert(derr == .None)
	t := tx.Eip1559_Tx{
		chain_id                 = 1,
		nonce                    = 0,
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(20_000_000_000),
		gas_limit                = 21000,
		to                       = to,
		value                    = types.u256_from_u64(1),
	}
	signed, serr := tx.tx_sign(&ctx, t, priv)
	assert(serr == .None)
	raw, eerr := tx.signed_tx_encode(signed)
	assert(eerr == .None)
	defer delete(raw)
	fmt.println(len(raw))
}
