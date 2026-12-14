// BIP-39 seed derivation: PBKDF2-HMAC-SHA512 with 2048 rounds and the salt
// "mnemonic" + passphrase.
//
// ASCII is NFKD-stable, so this implementation accepts only ASCII and rejects
// non-ASCII mnemonic or passphrase bytes with Error.Non_ASCII.
package bip39

import "core:crypto/pbkdf2"
import "core:mem"

@(private, require_results)
salt_prefix_bytes :: proc() -> []u8 {
	return transmute([]u8)string("mnemonic")
}

// to_seed validates the mnemonic (words, separators, count, checksum) and
// derives the 64-byte seed from the mnemonic and passphrase. The returned
// Seed is NOT wiped automatically: the caller must wipe it with
// mem.zero_explicit on every path after use.
@(require_results)
to_seed :: proc(mnemonic, passphrase: string) -> (Seed, Error) {
	if err := validate(mnemonic); err != .None {
		return {}, err
	}
	return seed_from_normalized(mnemonic, passphrase)
}

// seed_from_normalized derives the 64-byte seed from already-normalised
// (NFKD) inputs, without re-validating the mnemonic's checksum; use to_seed
// for the validated high-level path. This implementation accepts ASCII only
// and returns Non_ASCII for any non-ASCII byte. The returned Seed is NOT wiped
// automatically: the caller must wipe it with mem.zero_explicit after use.
@(require_results)
seed_from_normalized :: proc(
	mnemonic, passphrase: string,
	allocator := context.allocator,
) -> (Seed, Error) {
	if !is_ascii(mnemonic) || !is_ascii(passphrase) {
		return {}, .Non_ASCII
	}
	prefix_len := len("mnemonic")
	if len(passphrase) > max(int) - prefix_len {
		return {}, .Input_Too_Long
	}
	salt, aerr := make([]u8, prefix_len + len(passphrase), allocator)
	if aerr != nil {
		return {}, .Out_Of_Memory
	}
	defer {
		mem.zero_explicit(raw_data(salt), len(salt))
		delete(salt, allocator)
	}
	copy(salt, salt_prefix_bytes())
	copy(salt[prefix_len:], transmute([]u8)passphrase)

	seed: Seed
	pbkdf2.derive(.SHA512, transmute([]u8)mnemonic, salt, PBKDF2_ROUNDS, seed[:])
	return seed, .None
}
