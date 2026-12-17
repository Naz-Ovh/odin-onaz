package main

import secp "onaz:crypto/secp256k1"
import bip32 "onaz:crypto/bip32"

import "core:fmt"
import "core:mem"

// High level: seed -> master -> path -> xpub. Low level: parse_path plus
// derive_child by hand, then neuter. Uses the BIP-32 test-vector seed
// (public test data, not a real wallet).
main :: proc() {
	ctx, err := secp.context_create(false)
	if err != .None {
		fmt.println("secp context failed")
		return
	}
	defer secp.context_destroy(&ctx)
	seed := []u8{0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f}
	// High level.
	master, merr := bip32.master_from_seed(&ctx, seed)
	if merr != .None {
		fmt.println("master failed")
		return
	}
	account, aerr := bip32.derive_path(&ctx, master, "m/44'/60'/0'/0/0")
	if aerr != .None {
		bip32.key_wipe(&master)
		fmt.println("derive_path failed")
		return
	}
	pub, nerr := bip32.neuter(&ctx, account)
	bip32.key_wipe(&account)
	bip32.key_wipe(&master)
	if nerr != .None {
		fmt.println("neuter failed")
		return
	}
	xpub := bip32.to_string(pub)
	defer delete(xpub)
	fmt.printfln("high: %s", xpub)
	// Low level: same account by explicit child derivation.
	master2, merr2 := bip32.master_from_seed(&ctx, seed)
	if merr2 != .None {
		fmt.println("master failed")
		return
	}
	indices: [5]u32
	n, perr := bip32.parse_path("m/44'/60'/0'/0/0", indices[:])
	if perr != .None {
		bip32.key_wipe(&master2)
		fmt.println("parse_path failed")
		return
	}
	current := master2
	for i in 0 ..< n {
		next, derr := bip32.derive_child(&ctx, current, indices[i])
		bip32.key_wipe(&current)
		if derr != .None {
			fmt.println("derive_child failed")
			return
		}
		current = next
	}
	pub2, nerr2 := bip32.neuter(&ctx, current)
	bip32.key_wipe(&current)
	if nerr2 != .None {
		fmt.println("neuter failed")
		return
	}
	buf: [112]u8
	wn, werr := bip32.to_string_buf(buf[:], pub2)
	if werr != .None {
		fmt.println("to_string_buf failed")
		return
	}
	fmt.printfln("low:  %s", string(buf[:wn]))
	// EVM shortcut (secret stays in memory only; shown as wiped length).
	secret, serr := bip32.evm_account_key(&ctx, seed, 0)
	if serr == .None {
		fmt.printfln("evm account secret: %d bytes (wipe with mem.zero_explicit)", len(secret))
		mem.zero_explicit(raw_data(&secret), size_of(secret))
	}
}
