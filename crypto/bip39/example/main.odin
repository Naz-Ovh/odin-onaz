// BIP-39 example: generate a mnemonic and derive its seed through both the
// high-level API and the low-level building blocks.
package main

import "core:crypto"
import "core:fmt"
import "core:mem"
import "onaz:crypto/bip39"

wipe_free_string :: proc(s: string) {
	if len(s) == 0 {
		return
	}
	buf := transmute([]u8)s
	mem.zero_explicit(raw_data(buf), len(buf))
	delete(buf)
}

wipe_free_bytes :: proc(buf: []u8) {
	if len(buf) > 0 {
		mem.zero_explicit(raw_data(buf), len(buf))
	}
	delete(buf)
}

main :: proc() {
	mnemonic, err := bip39.generate(.W12, context.allocator)
	if err != .None {
		fmt.eprintln("generate failed:", err)
		return
	}
	defer wipe_free_string(mnemonic)

	if err = bip39.validate(mnemonic); err != .None {
		fmt.eprintln("validate failed:", err)
		return
	}

	// High-level: validate + mnemonic/passphrase -> 64-byte seed.
	high_seed, seed_err := bip39.to_seed(mnemonic, "example passphrase")
	if seed_err != .None {
		fmt.eprintln("to_seed failed:", seed_err)
		return
	}
	defer mem.zero_explicit(&high_seed, size_of(high_seed))

	// Low-level: mnemonic -> entropy -> mnemonic -> seed. This reproduces the
	// same mnemonic and the same seed without the high-level wrapper.
	entropy, entropy_err := bip39.mnemonic_to_entropy(mnemonic, context.allocator)
	if entropy_err != .None {
		fmt.eprintln("mnemonic_to_entropy failed:", entropy_err)
		return
	}
	defer wipe_free_bytes(entropy)

	low_mnemonic, encode_err := bip39.entropy_to_mnemonic(entropy, context.allocator)
	if encode_err != .None {
		fmt.eprintln("entropy_to_mnemonic failed:", encode_err)
		return
	}
	defer wipe_free_string(low_mnemonic)

	low_seed, low_err := bip39.seed_from_normalized(low_mnemonic, "example passphrase")
	if low_err != .None {
		fmt.eprintln("seed_from_normalized failed:", low_err)
		return
	}
	defer mem.zero_explicit(&low_seed, size_of(low_seed))

	fmt.println("generated 12-word mnemonic is valid")
	fmt.println("low-level mnemonic roundtrip matches:", low_mnemonic == mnemonic)
	fmt.println("high-level and low-level seeds match:", high_seed == low_seed)
	fmt.println("seed size:", len(high_seed))
}
