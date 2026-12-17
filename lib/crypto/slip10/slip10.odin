// SLIP-0010 hierarchical deterministic keys for the Ed25519 curve, over
// HMAC-SHA-512 from core:crypto and core:crypto/ed25519 for public keys.
//
// High level: master_from_seed, derive_path (seed + path in one call),
// solana_account and sui_account. Low level: derive_child, public_key,
// public_key_slip10, fingerprint, parse_path. Keys are plain values:
// wipe them with key_wipe when done, and note every proc here wipes its
// own intermediate copies (HMAC output, child-derivation data holding a
// secret) with mem.zero_explicit on all exit paths.
//
// SLIP-0010 has no non-hardened derivation for Ed25519. Fingerprints
// are HASH160 (first 4 bytes) of the 33-byte SLIP-10 public key form,
// through the shared onaz:crypto/ripemd160 package, exactly as the
// official vectors list them. The secp256k1 curve of SLIP-0010 is
// identical to BIP-32 for that curve, so it lives in crypto/bip32;
// NIST P-256 is not supported.
package slip10

import ripemd160 "onaz:crypto/ripemd160"

import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:mem"

// Key is one node of the SLIP-0010 Ed25519 tree. The zero value is not a
// meaningful key (its secret is the all-zero Ed25519 seed); master keys
// come from master_from_seed.
Key :: struct {
	secret:             [32]u8,
	chain_code:         [32]u8,
	depth:              u8,
	parent_fingerprint: [4]u8,
	child_number:       u32,
}

// HARDENED is the bit set on a hardened child index (index >= HARDENED).
// Ed25519 derivation is hardened-only, so every valid index has it set.
HARDENED :: 0x8000_0000

// Error is the result code of every fallible SLIP-0010 operation.
Error :: enum {
	None,
	Invalid_Seed_Length,
	Invalid_Path,
	Invalid_Index,
	Not_Hardened,
	Depth_Overflow,
	Buffer_Too_Small,
	Crypto_Failed,
}

// key_wipe zeroes a key (secret, chain code, parent fingerprint) in
// place. Call it on every Key copy when it is no longer needed.
key_wipe :: proc(key: ^Key) {
	if key == nil {
		return
	}
	mem.zero_explicit(raw_data(&key.secret), size_of(key.secret))
	mem.zero_explicit(raw_data(&key.chain_code), size_of(key.chain_code))
	mem.zero_explicit(raw_data(&key.parent_fingerprint), size_of(key.parent_fingerprint))
	key.depth = 0
	key.child_number = 0
}

// is_hardened reports whether a child index is a hardened index.
is_hardened :: proc "contextless" (index: u32) -> bool {
	return index & HARDENED != 0
}

// hmac_sha512 computes HMAC-SHA-512(key, msg) into out.
@(private = "package")
hmac_sha512 :: proc(key: []u8, msg: []u8, out: ^[64]u8) {
	hmac.sum(hash.Algorithm.SHA512, out[:], msg, key)
}

// fingerprint_of_pubkey returns the first 4 bytes of HASH160 of the
// 33-byte SLIP-10 public key form (0x00 || raw public key): the
// SLIP-0010 fingerprint of the holder of pubkey32.
@(require_results)
fingerprint_of_pubkey :: proc(pubkey: [33]u8) -> [4]u8 {
	pk := pubkey
	h := ripemd160.hash160(pk[:])
	out: [4]u8
	copy(out[:], h[:4])
	return out
}

// fingerprint returns the fingerprint of a key: the first 4 bytes of
// HASH160 of its 33-byte SLIP-10 public key form.
@(require_results)
fingerprint :: proc(key: Key) -> [4]u8 {
	return fingerprint_of_pubkey(public_key_slip10(key))
}

// public_key derives the raw 32-byte Ed25519 public key of key through
// core:crypto/ed25519. Any 32-byte secret is a valid Ed25519 seed, so
// this always succeeds and returns zeroes only if the stdlib rejects
// the input length (unreachable for a [32]u8 secret).
@(require_results)
public_key :: proc(key: Key) -> [32]u8 {
	out: [32]u8
	secret := key.secret
	defer mem.zero_explicit(raw_data(&secret), size_of(secret))
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, secret[:]) {
		return out
	}
	ed25519.private_key_public_bytes(&priv, out[:])
	return out
}

// public_key_slip10 returns the public key in the 33-byte SLIP-10
// form: a 0x00 prefix byte followed by the raw 32-byte public key.
@(require_results)
public_key_slip10 :: proc(key: Key) -> [33]u8 {
	raw := public_key(key)
	out: [33]u8
	out[0] = 0x00
	copy(out[1:33], raw[:])
	return out
}

// master_from_seed derives the master key from a seed of 16..64 bytes
// (the BIP-39 seed is 64 bytes): I = HMAC-SHA512(key = "ed25519 seed",
// data = seed), the secret is I_L and the chain code is I_R. A seed
// outside that range is .Invalid_Seed_Length.
@(require_results)
master_from_seed :: proc(seed: []u8) -> (Key, Error) {
	if len(seed) < 16 || len(seed) > 64 {
		return {}, .Invalid_Seed_Length
	}
	i_bytes: [64]u8
	defer mem.zero_explicit(raw_data(&i_bytes), size_of(i_bytes))
	hmac_sha512(transmute([]u8)string("ed25519 seed"), seed, &i_bytes)
	out: Key
	copy(out.secret[:], i_bytes[:32])
	copy(out.chain_code[:], i_bytes[32:64])
	out.depth = 0
	out.parent_fingerprint = {}
	out.child_number = 0
	return out, .None
}

// derive_child derives the hardened child key for index from key:
// I = HMAC-SHA512(key = parent chain code,
//                 data = 0x00 || parent secret || index (big-endian)),
// the child secret is I_L and the child chain code is I_R. SLIP-0010
// Ed25519 derivation is hardened-only: a non-hardened index is
// .Not_Hardened. Depth 255 cannot derive (.Depth_Overflow).
@(require_results)
derive_child :: proc(key: Key, index: u32) -> (Key, Error) {
	if !is_hardened(index) {
		return {}, .Not_Hardened
	}
	if key.depth == 255 {
		return {}, .Depth_Overflow
	}
	data: [37]u8
	defer mem.zero_explicit(raw_data(&data), size_of(data))
	data[0] = 0x00
	for i in 0 ..< 32 {
		data[1 + i] = key.secret[i]
	}
	data[33] = u8(index >> 24)
	data[34] = u8(index >> 16)
	data[35] = u8(index >> 8)
	data[36] = u8(index)
	parent_fp := fingerprint(key)
	i_bytes: [64]u8
	defer mem.zero_explicit(raw_data(&i_bytes), size_of(i_bytes))
	chain_code := key.chain_code
	defer mem.zero_explicit(raw_data(&chain_code), size_of(chain_code))
	hmac_sha512(chain_code[:], data[:], &i_bytes)
	out: Key
	copy(out.secret[:], i_bytes[:32])
	copy(out.chain_code[:], i_bytes[32:64])
	out.depth = key.depth + 1
	out.parent_fingerprint = parent_fp
	out.child_number = index
	return out, .None
}
