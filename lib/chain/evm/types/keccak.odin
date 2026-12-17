package types

import "core:crypto/legacy/keccak"

// keccak256 returns the Ethereum Keccak-256 hash of data
// (original Keccak padding 0x01, NOT NIST SHA-3).
keccak256 :: proc(data: []u8) -> Hash {
	ctx: keccak.Context
	keccak.init_256(&ctx)
	keccak.update(&ctx, data)
	h: Hash
	keccak.final(&ctx, h[:])
	return h
}

// keccak256_multi hashes the concatenation of parts in order; it is
// equivalent to keccak256 of the joined bytes.
keccak256_multi :: proc(parts: ..[]u8) -> Hash {
	ctx: keccak.Context
	keccak.init_256(&ctx)
	for part in parts {
		keccak.update(&ctx, part)
	}
	h: Hash
	keccak.final(&ctx, h[:])
	return h
}
