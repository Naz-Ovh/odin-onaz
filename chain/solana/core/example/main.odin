package main

import "core:fmt"
import core "onaz:chain/solana/core"

main :: proc() {
	kp, kerr := core.keypair_from_mnemonic(
		"test test test test test test test test test test test junk", "", 0,
	)
	if kerr != .None {
		fmt.println("keypair derivation failed")
		return
	}
	defer core.keypair_destroy(&kp)
	recipient, rerr := core.pubkey_from_base58(
		"AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD",
	)
	if rerr != .None {
		fmt.println("recipient parse failed")
		return
	}
	blockhash_raw: core.Hash
	for i in 0 ..< 32 {
		blockhash_raw[i] = u8(i + 1)
	}

	// High level: build an instruction, compile, sign, serialize, verify.
	ix, ix_err := core.system_transfer(kp.pubkey, recipient, 1_000_000)
	if ix_err != .None {
		fmt.println("transfer instruction failed")
		return
	}
	defer core.instruction_destroy(&ix)
	instructions := [1]core.Instruction{ix}
	tx, tx_err := core.transaction_new(instructions[:], kp.pubkey, blockhash_raw)
	if tx_err != .None {
		fmt.println("transaction_new failed")
		return
	}
	defer core.transaction_destroy(&tx)
	keypairs := [1]core.Keypair{kp}
	defer core.keypair_destroy(&keypairs[0])
	if sign_err := core.transaction_sign(&tx, keypairs[:]); sign_err != .None {
		fmt.println("transaction_sign failed")
		return
	}
	raw, raw_err := core.transaction_serialize(tx)
	if raw_err != .None {
		fmt.println("transaction_serialize failed")
		return
	}
	defer delete(raw)
	decoded, derr := core.transaction_deserialize(raw)
	if derr != .None {
		fmt.println("transaction_deserialize failed")
		return
	}
	defer core.transaction_destroy(&decoded)
	verified := core.transaction_verify(decoded)
	pub_text := core.pubkey_to_base58(kp.pubkey)
	defer delete(pub_text)
	sig_text := core.signature_to_base58(tx.signatures[0])
	defer delete(sig_text)
	fmt.printfln(
		"high: payer=%s raw=%d verified=%v sig=%s",
		pub_text, len(raw), verified, sig_text,
	)

	// Low level: compile and serialize the message directly, then sign it
	// with raw Ed25519 and check it matches the transaction signature.
	msg, merr := core.message_compile(instructions[:], kp.pubkey, blockhash_raw)
	if merr != .None {
		fmt.println("message_compile failed")
		return
	}
	defer core.message_destroy_legacy(&msg)
	msg_bytes, ms_err := core.message_serialize(msg)
	if ms_err != .None {
		fmt.println("message_serialize failed")
		return
	}
	defer delete(msg_bytes)
	low_sig, sig_err := core.sign_message(&kp, msg_bytes)
	if sig_err != .None {
		fmt.println("sign_message failed")
		return
	}
	low_matches := low_sig == tx.signatures[0] && core.signature_verify(kp.pubkey, msg_bytes, low_sig)
	fmt.printfln(
		"low:  message=%d bytes matches_tx_signature=%v",
		len(msg_bytes), low_matches,
	)

	print_pda_and_ata(kp.pubkey, recipient)
}

print_pda_and_ata :: proc(payer, recipient: core.Pubkey) {
	pda, bump, pda_err := core.find_program_address(
		[]string{"vault"}, core.COMPUTE_BUDGET_PROGRAM_ID,
	)
	if pda_err != .None {
		fmt.println("find_program_address failed")
		return
	}
	pda_text := core.pubkey_to_base58(pda)
	defer delete(pda_text)
	ata, ata_err := core.get_associated_token_address(payer, recipient)
	if ata_err != .None {
		fmt.println("get_associated_token_address failed")
		return
	}
	ata_text := core.pubkey_to_base58(ata)
	defer delete(ata_text)
	fmt.printfln("pda=%s bump=%d ata=%s", pda_text, bump, ata_text)
}
