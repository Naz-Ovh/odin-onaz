package main

import "core:fmt"
import "core:mem"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import eip712 "onaz:chain/evm/eip712"

main :: proc() {
	hd, err := signer.from_mnemonic("test test test test test test test test test test test junk", "")
	if err != .None { return }
	local, le := signer.hd_account(&hd, 0)
	if le != .None {
		s: signer.Signer = hd
		signer.signer_destroy(&s)
		mem.zero_explicit(&hd, size_of(hd))
		return
	}
	defer signer.local_destroy(&local)
	s: signer.Signer = hd
	mem.zero_explicit(&hd, size_of(hd))
	defer signer.signer_destroy(&s)
	message := []u8{'h', 'e', 'l', 'l', 'o'}
	unsigned: tx.Tx = tx.Eip1559_Tx{chain_id = 1, gas_limit = 21000}
	message_sig, me := signer.signer_sign_message(&s, message)
	signed, te := signer.signer_sign_tx(&s, unsigned)
	if me != .None || te != .None { return }
	message_hash := eip712.personal_sign_hash(message)
	low_message, lme := signer.sign_digest_recoverable(&local.ctx, local.secret, message_hash)
	tx_hash, he := tx.tx_signing_hash(unsigned)
	low_tx, lte := signer.sign_digest_recoverable(&local.ctx, local.secret, tx_hash)
	if lme != .None || he != .None || lte != .None { return }
	fmt.println("Message and transaction signatures match:", message_sig == low_message, signed.signature == low_tx)
}
