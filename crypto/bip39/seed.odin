// BIP-39 seed derivation: PBKDF2-HMAC-SHA512 with 2048 rounds and the salt
// "mnemonic" + passphrase.
//
// Both the mnemonic and passphrase are NFKD-normalised before derivation.
// ASCII input is already NFKD and takes the allocation-free fast path; other
// valid UTF-8 input is normalised through onaz:text/unicode_norm.nfkd.
package bip39

import "base:runtime"
import "core:crypto/pbkdf2"
import "core:mem"

@(private, require_results)
salt_prefix_bytes :: proc() -> []u8 {
	return transmute([]u8)string("mnemonic")
}

// to_seed validates the mnemonic (words, separators, count, checksum),
// NFKD-normalises both inputs, and derives the 64-byte seed from the mnemonic
// and passphrase. The returned Seed is NOT wiped automatically: the caller
// must wipe it with mem.zero_explicit on every path after use.
@(require_results)
to_seed :: proc(
	mnemonic, passphrase: string,
	allocator := context.allocator,
) -> (Seed, Error) {
	normalized_mnemonic, mnemonic_owned, mnerr := nfkd_fast_path(mnemonic, allocator)
	if mnerr != .None {
		return {}, mnerr
	}
	defer wipe_free_owned_string(normalized_mnemonic, mnemonic_owned, allocator)

	if err := validate_normalized(normalized_mnemonic); err != .None {
		return {}, err
	}

	normalized_passphrase, passphrase_owned, pnerr := nfkd_fast_path(passphrase, allocator)
	if pnerr != .None {
		return {}, pnerr
	}
	defer wipe_free_owned_string(normalized_passphrase, passphrase_owned, allocator)

	return seed_derive(normalized_mnemonic, normalized_passphrase, allocator)
}

@(private, require_results)
seed_derive :: proc(
	normalized_mnemonic, normalized_passphrase: string,
	allocator: runtime.Allocator,
) -> (Seed, Error) {
	prefix_len := len("mnemonic")
	if len(normalized_passphrase) > max(int) - prefix_len {
		return {}, .Input_Too_Long
	}
	salt, aerr := make([]u8, prefix_len + len(normalized_passphrase), allocator)
	if aerr != nil {
		return {}, .Out_Of_Memory
	}
	defer {
		mem.zero_explicit(raw_data(salt), len(salt))
		delete(salt, allocator)
	}
	copy(salt, salt_prefix_bytes())
	copy(salt[prefix_len:], transmute([]u8)normalized_passphrase)

	seed: Seed
	pbkdf2.derive(.SHA512, transmute([]u8)normalized_mnemonic, salt, PBKDF2_ROUNDS, seed[:])
	return seed, .None
}

// seed_from_normalized NFKD-normalises both UTF-8 inputs (an idempotent fast
// path for already-normalised input, allocation-free for ASCII) and derives
// the 64-byte seed without re-validating the mnemonic's checksum; use to_seed
// for the validated high-level path. Invalid UTF-8 yields Invalid_UTF8. The
// returned Seed is NOT wiped automatically: the caller must wipe it with
// mem.zero_explicit after use.
@(require_results)
seed_from_normalized :: proc(
	mnemonic, passphrase: string,
	allocator := context.allocator,
) -> (Seed, Error) {
	normalized_mnemonic, mnemonic_owned, mnerr := nfkd_fast_path(mnemonic, allocator)
	if mnerr != .None {
		return {}, mnerr
	}
	defer wipe_free_owned_string(normalized_mnemonic, mnemonic_owned, allocator)

	normalized_passphrase, passphrase_owned, pnerr := nfkd_fast_path(passphrase, allocator)
	if pnerr != .None {
		return {}, pnerr
	}
	defer wipe_free_owned_string(normalized_passphrase, passphrase_owned, allocator)

	return seed_derive(normalized_mnemonic, normalized_passphrase, allocator)
}
