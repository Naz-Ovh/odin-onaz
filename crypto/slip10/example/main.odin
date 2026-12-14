package main

import slip10 "onaz:crypto/slip10"

import "core:fmt"
import "core:mem"

// print_pub prints a raw public key as hex (public data only; secrets
// are never printed).
print_pub :: proc(label: string, pub: [32]u8) {
	fmt.print(label)
	for b in pub {
		fmt.printf("%02x", b)
	}
	fmt.println("")
}

// High level: seed -> path -> public key, plus the Solana shortcut.
// Low level: master_from_seed plus parse_path and derive_child by
// hand, giving the same key. Uses the SLIP-0010 test-vector seed
// (public test data, not a real wallet).
main :: proc() {
	seed := []u8{0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f}
	// High level: one call from seed and path to the key.
	account, derr := slip10.derive_path(seed, "m/44'/501'/0'/0'")
	if derr != .None {
		fmt.println("derive_path failed")
		return
	}
	print_pub("high: ", slip10.public_key(account))
	slip_pub := slip10.public_key_slip10(account)
	fmt.printfln("high slip10 form: %d bytes, prefix 0x%02x", len(slip_pub), slip_pub[0])
	slip10.key_wipe(&account)
	// Low level: same account by explicit child derivation.
	master, merr := slip10.master_from_seed(seed)
	if merr != .None {
		fmt.println("master failed")
		return
	}
	indices: [4]u32
	n, perr := slip10.parse_path("m/44'/501'/0'/0'", indices[:])
	if perr != .None {
		slip10.key_wipe(&master)
		fmt.println("parse_path failed")
		return
	}
	current := master
	for i in 0 ..< n {
		next, cerr := slip10.derive_child(current, indices[i])
		slip10.key_wipe(&current)
		if cerr != .None {
			fmt.println("derive_child failed")
			return
		}
		current = next
	}
	print_pub("low:  ", slip10.public_key(current))
	slip10.key_wipe(&current)
	// Solana shortcut (secret stays in memory only; shown as wiped length).
	secret, pub, serr := slip10.solana_account(seed, 0)
	if serr == .None {
		print_pub("solana: ", pub)
		mem.zero_explicit(raw_data(&secret), size_of(secret))
	}
	// Sui shortcut.
	sui_secret, sui_pub, suierr := slip10.sui_account(seed, 0)
	if suierr == .None {
		print_pub("sui: ", sui_pub)
		mem.zero_explicit(raw_data(&sui_secret), size_of(sui_secret))
	}
}
