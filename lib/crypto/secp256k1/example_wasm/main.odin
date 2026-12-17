package main

import "core:fmt"
import "onaz:crypto/secp256k1"

// Known Foundry/Anvil account #0 key and its compressed public key (the
// uncompressed key and Ethereum address are covered in secp256k1_test.odin).
ANVIL_KEY_HEX :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
ANVIL_COMPRESSED_PUB_HEX :: "038318535b54105d4a7aae60c08fc45f9687181b4fdfc625bd1a753fa7397fed75"

// Runs both natively and under -target:js_wasm32, printing the deterministic
// vector results so the two outputs can be compared. See README.md.
main :: proc() {
	ctx, ctx_err := secp256k1.context_create()
	if ctx_err != .None {
		fmt.eprintln("context_create failed:", ctx_err)
		return
	}
	defer secp256k1.context_destroy(&ctx)

	key: secp256k1.Secret_Key
	if !parse_hex(key[:], ANVIL_KEY_HEX) {
		fmt.eprintln("invalid key hex")
		return
	}
	defer secp256k1.secret_key_zero(&key)

	expected_pub: secp256k1.Public_Key_Compressed
	if !parse_hex(expected_pub[:], ANVIL_COMPRESSED_PUB_HEX) {
		fmt.eprintln("invalid public key hex")
		return
	}

	hash: [32]u8
	for i in 0 ..< 32 {
		hash[i] = 0x42 + u8(i)
	}

	comp, comp_err := secp256k1.public_key_create_compressed(&ctx, key)
	if comp_err != .None {
		fmt.eprintln("public_key_create_compressed failed:", comp_err)
		return
	}
	print_hex("pubkey=", comp[:])

	sig, sig_err := secp256k1.sign(&ctx, hash, key)
	if sig_err != .None {
		fmt.eprintln("sign failed:", sig_err)
		return
	}
	print_hex("signature=", sig[:])
	fmt.printfln("verify=%v", secp256k1.verify(&ctx, hash, sig, comp[:]))

	rsig, rs_err := secp256k1.sign_recoverable(&ctx, hash, key)
	if rs_err != .None {
		fmt.eprintln("sign_recoverable failed:", rs_err)
		return
	}
	compact: secp256k1.Signature
	copy(compact[:32], rsig.r[:])
	copy(compact[32:], rsig.s[:])
	print_hex("recoverable_rs=", compact[:])
	fmt.printfln("recovery_id=%d", rsig.recovery_id)

	recovered, rec_err := secp256k1.recover_compressed(&ctx, hash, rsig)
	if rec_err != .None {
		fmt.eprintln("recover_compressed failed:", rec_err)
		return
	}
	print_hex("recovered_pubkey=", recovered[:])
	fmt.printfln("pubkey_vector_ok=%v", comp == expected_pub)
	fmt.printfln("recovered_vector_ok=%v", recovered == expected_pub)
}

@(private)
print_hex :: proc(label: string, bytes: []u8) {
	fmt.print(label)
	for b in bytes {
		fmt.printf("%02x", b)
	}
	fmt.println("")
}

@(private, require_results)
parse_hex :: proc(dst: []u8, s: string) -> bool {
	if len(s) != 2 * len(dst) {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_nibble(s[2 * i])
		lo, ok_lo := hex_nibble(s[2 * i + 1])
		if !ok_hi || !ok_lo {
			return false
		}
		dst[i] = hi << 4 | lo
	}
	return true
}

@(private, require_results)
hex_nibble :: proc(ch: u8) -> (u8, bool) {
	switch ch {
	case '0' ..= '9':
		return ch - '0', true
	case 'a' ..= 'f':
		return ch - 'a' + 10, true
	case 'A' ..= 'F':
		return ch - 'A' + 10, true
	case:
		return 0, false
	}
}
