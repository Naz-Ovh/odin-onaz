package main

import "core:fmt"
import "core:mem"
import bcs "onaz:encoding/bcs"
import bip39 "onaz:crypto/bip39"
import slip10 "onaz:crypto/slip10"
import sui "onaz:chain/sui/core"

// Public test mnemonic from the @mysten/sui Ed25519 test vectors; never a
// real wallet.
TEST_MNEMONIC :: "film crazy soon outside stand loop subway crumble thrive popular green nuclear struggle pistol arm wife phrase warfare march wheat nephew ask sunny firm"

print_public :: proc(label: string, value: string) {
	fmt.printfln("%s: %s", label, value)
}

main :: proc() {
	// High level: mnemonic -> keypair -> address and Base58 tx digest.
	kp, kerr := sui.keypair_from_mnemonic(TEST_MNEMONIC, "")
	if kerr != .None {
		fmt.printfln("keypair_from_mnemonic failed: %v", kerr)
		return
	}
	defer sui.keypair_wipe(&kp)

	addr_buf: [66]u8
	print_public("address", sui.address_to_hex_buf(kp.address, &addr_buf))

	// Low level: the same address through BIP-39 seed + SLIP-0010 path.
	seed, serr := bip39.to_seed(TEST_MNEMONIC, "")
	defer mem.zero_explicit(&seed, size_of(seed))
	if serr != .None {
		fmt.println("bip39.to_seed failed")
		return
	}
	secret, pub, derr := slip10.sui_account(seed[:], 0)
	defer mem.zero_explicit(&secret, size_of(secret))
	if derr != .None {
		fmt.println("slip10.sui_account failed")
		return
	}
	low_kp, lerr := sui.keypair_from_seed(secret)
	defer sui.keypair_wipe(&low_kp)
	low_buf: [66]u8
	fmt.printfln("low-level keypair matches: %v", sui.address_to_hex_buf(sui.address_from_pubkey(pub), &low_buf) ==
		sui.address_to_hex_buf(kp.address, &addr_buf))
	_ = lerr

	// High level: build a pay_sui transaction, encode it, sign it.
	sender, _ := sui.address_from_hex("0x1")
	recipient, _ := sui.address_from_hex("0x2")
	coin_id, _ := sui.address_from_hex("0x3")
	digest_raw: [32]u8
	digest_raw[31] = 9
	gas := [1]sui.Object_Ref{{
		object_id = coin_id,
		version = 7,
		digest = sui.object_digest_from_bytes(digest_raw),
	}}
	tx, txerr := sui.pay_sui(sender, recipient, 1000, gas[:], 1000, 1_000_000)
	if txerr != .None {
		fmt.printfln("pay_sui failed: %v", txerr)
		return
	}
	defer sui.transaction_data_destroy(&tx)

	tx_bytes, berr := sui.transaction_bytes(tx)
	if berr != .None {
		fmt.printfln("transaction_bytes failed: %v", berr)
		return
	}
	defer delete(tx_bytes)
	tx_digest, digerr := sui.transaction_digest(tx)
	if digerr != .None {
		fmt.printfln("transaction_digest failed: %v", digerr)
		return
	}
	defer delete(tx_digest)
	print_public("transaction digest", tx_digest)

	// Low level: the same BCS bytes through bcs.Encoder + transaction_data_encode.
	e: bcs.Encoder
	if eerr := bcs.encoder_init(&e); eerr != .None {
		fmt.println("bcs.encoder_init failed")
		return
	}
	defer bcs.encoder_destroy(&e)
	if enc_err := sui.transaction_data_encode(&e, tx); enc_err != .None {
		fmt.printfln("transaction_data_encode failed: %v", enc_err)
		return
	}
	low_bytes := bcs.encoder_bytes(&e)
	fmt.printfln("low-level transaction bytes match: %v", string(low_bytes) == string(tx_bytes))

	// High level: sign the transaction with scope 0.
	sig, sig_err := sui.sign_transaction(kp, tx_bytes)
	if sig_err != .None {
		fmt.printfln("sign_transaction failed: %v", sig_err)
		return
	}
	defer delete(sig)
	verified, verr := sui.verify_transaction_signature(kp.public_key, tx_bytes, sig)
	fmt.printfln("signature verifies: %v", verr == .None && verified)

	// Low level: digest -> ed25519 sign -> serialized base64 signature.
	tx_digest_bytes := sui.transaction_message_digest(tx_bytes)
	raw_sig, rs_err := sui.sign_digest(kp, tx_digest_bytes)
	if rs_err != .None {
		fmt.println("sign_digest failed")
		return
	}
	low_sig, ls_err := sui.serialized_signature_encode(kp, raw_sig)
	if ls_err != .None {
		fmt.println("serialized_signature_encode failed")
		return
	}
	defer delete(low_sig)
	fmt.printfln("low-level signature matches: %v", low_sig == sig)
}
