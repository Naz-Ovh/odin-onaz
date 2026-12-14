// High-level wallet demo and the same results through the low-level procs.
// Uses light KDF parameters and only the temporary directory.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import wallet "onaz:chain/wallet"

main :: proc() {
	dir, dir_err := os.make_directory_temp("", "onaz-wallet-example-*", context.allocator)
	assert(dir_err == nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir, context.allocator)
	}
	path, path_err := strings.concatenate({dir, "/wallet.owal"}, context.allocator)
	assert(path_err == nil)
	defer delete(path, context.allocator)

	// High-level: create a wallet with light KDF params for a fast demo.
	w, phrase, create_err := wallet.wallet_create(
		"example password",
		.W12,
		context.allocator,
		wallet.LIGHT_KDF,
	)
	assert(create_err == .None)
	defer wallet.wallet_destroy(&w)
	mem.zero_explicit(raw_data(phrase), len(phrase))
	delete(phrase, context.allocator)

	chains := [5]wallet.Chain{
		.Evm,
		.Solana,
		.Sui,
		.Hedera_Ed25519,
		.Hedera_Ecdsa,
	}
	msg := transmute([]u8)string("hello onaz wallet")
	handles: [5]wallet.Account_Handle
	for chain, i in chains {
		handle, err := wallet.account_add(&w, chain, 0, fmt.tprintf("%v-0", chain))
		assert(err == .None)
		handles[i] = handle
		address, addr_err := wallet.account_address(&w, handle)
		assert(addr_err == .None)
		fmt.println("address", chain, address)

		high_sig, sign_err := wallet.sign_message(&w, handle, msg)
		assert(sign_err == .None)
		wallet.message_signature_destroy(&high_sig)

		// Low-level: derive the same secret/address/signature directly.
		secret, derive_err := wallet.derive_secret(w.seed[:], chain, 0)
		assert(derive_err == .None)
		low_address, low_addr_err := wallet.address_of(chain, secret)
		assert(low_addr_err == .None)
		fmt.println("  low-level address matches:", low_address == address)
		delete(low_address, context.allocator)

		low_sig, low_sign_err := wallet.sign_message_with_secret(chain, secret, msg)
		assert(low_sign_err == .None)
		wallet.message_signature_destroy(&low_sig)
		mem.zero_explicit(&secret, size_of(secret))
	}

	assert(wallet.wallet_save(&w, path) == .None)
	loaded, load_err := wallet.wallet_load(path, context.allocator)
	assert(load_err == .None)
	defer wallet.wallet_destroy(&loaded)
	fmt.println("saved and loaded accounts:", len(wallet.account_list(&loaded)))
	assert(wallet.wallet_unlock(&loaded, "example password") == .None)
	fmt.println("unlocked:", wallet.wallet_unlocked(&loaded))
	for chain, i in chains {
		address, err := wallet.account_address(&loaded, handles[i])
		assert(err == .None)
		fmt.println("  loaded", chain, address)
		sig, sign_err := wallet.sign_message(&loaded, handles[i], msg)
		assert(sign_err == .None)
		wallet.message_signature_destroy(&sig)
	}
}
