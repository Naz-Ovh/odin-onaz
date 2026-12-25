#+build js
package main

import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import wallet "onaz:chain/wallet"

WALLET_PASSWORD :: "correct horse battery staple"

@(private, require_results)
open_test_wallet :: proc() -> (wallet.Wallet, bool) {
	key, key_ok := key_from_hex(ANVIL_KEY_HEX)
	if !key_ok {
		return {}, false
	}
	w, err := wallet.wallet_import_key(
		.Evm,
		key,
		WALLET_PASSWORD,
		context.allocator,
		wallet.LIGHT_KDF,
	)
	if err != wallet.Error.None {
		return {}, false
	}
	if !wallet.wallet_unlocked(&w) {
		wallet.wallet_destroy(&w)
		return {}, false
	}
	accounts := wallet.account_list(&w)
	if len(accounts) != 1 || accounts[0].chain != .Evm ||
		accounts[0].address_string != ANVIL_ADDR_HEX {
		wallet.wallet_destroy(&w)
		return {}, false
	}
	return w, true
}

@(export, link_name="signing_test_wallet_sign_message")
test_wallet_sign_message :: proc() -> i32 {
	w, ok := open_test_wallet()
	if !ok {
		report_error(601, 10)
		return 1
	}
	defer wallet.wallet_destroy(&w)

	msg := transmute([]u8)string("hello world")
	maybe_sig, serr := wallet.sign_message(&w, 0, msg, context.allocator)
	if serr != wallet.Error.None {
		report_error(601, 11)
		return 2
	}
	defer wallet.message_signature_destroy(&maybe_sig, context.allocator)
	sig, is_sig := maybe_sig.(types.Signature)
	if !is_sig || !signature_canonical(sig) {
		report_error(601, 12)
		return 3
	}
	report_signature(601, sig)
	return 0
}

@(export, link_name="signing_test_wallet_sign_transaction")
test_wallet_sign_transaction :: proc() -> i32 {
	w, ok := open_test_wallet()
	if !ok {
		report_error(602, 10)
		return 1
	}
	defer wallet.wallet_destroy(&w)

	t := tx.Eip1559_Tx{
		chain_id                 = 31337,
		nonce                    = 42,
		max_priority_fee_per_gas = types.u256_from_u64(2_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(4_000_000_000),
		gas_limit                = 21000,
		to                       = addr_from_hex("0x70997970C51812dc3A010C7d01b50e0d17dc79C8"),
		value                    = types.u256_from_u64(1),
	}
	maybe_signed, serr := wallet.sign_transaction(
		&w, 0, wallet.Tx_Payload(tx.Tx(t)), context.allocator,
	)
	if serr != wallet.Error.None {
		report_error(602, 11)
		return 2
	}
	defer wallet.signed_transaction_destroy(&maybe_signed, context.allocator)
	signed, is_evm := maybe_signed.(wallet.Evm_Signed_Tx)
	if !is_evm {
		report_error(602, 12)
		return 3
	}
	report_bytes(602, 0, signed.bytes)
	return 0
}
