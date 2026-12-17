// HASH160: RIPEMD-160 of SHA-256, the fingerprint hash of BIP-32 and
// SLIP-0010 (first 4 bytes are a key's fingerprint).
package ripemd160

import "core:crypto/sha2"
import "core:mem"

// hash160 returns RIPEMD-160(SHA-256(data)) (20 bytes).
@(require_results)
hash160 :: proc(data: []u8) -> Digest {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	digest: [32]u8
	sha2.final(&ctx, digest[:])
	out := hash(digest[:])
	mem.zero_explicit(raw_data(&digest), size_of(digest))
	return out
}
