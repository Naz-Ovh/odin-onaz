package types

import keccak256 "onaz:crypto/keccak256"

// keccak256 returns the Ethereum Keccak-256 hash of data
// (original Keccak padding 0x01, NOT NIST SHA-3).
keccak256 :: proc(data: []u8) -> Hash {
	return keccak256.hash(data)
}

// keccak256_multi hashes the concatenation of parts in order; it is
// equivalent to keccak256 of the joined bytes.
keccak256_multi :: proc(parts: ..[]u8) -> Hash {
	return keccak256.hash_multi(..parts)
}
