// BIP-32 hierarchical deterministic keys (with BIP-44 paths) over
// onaz:crypto/secp256k1 and HMAC-SHA-512 from core:crypto.
//
// High level: master_from_seed, derive_path, evm_account_key, to_string /
// from_string. Low level: derive_child, neuter, fingerprint,
// parse_path, serialize / deserialize. Extended keys holding private
// material are plain values: wipe them with key_wipe when done, and note
// every proc here wipes its own intermediate copies (HMAC output, tweak
// inputs, parent secrets) with mem.zero_explicit on all exit paths.
package bip32

import secp "onaz:crypto/secp256k1"

import "core:crypto/hash"
import "core:crypto/hmac"
import "core:crypto/sha2"
import "core:mem"

// Extended_Key is one node of the BIP-32 tree. For a private key, key is
// 0x00 || secret (32 bytes); for a public key, key is the 33-byte
// compressed public key. The zero value is not a valid key.
Extended_Key :: struct {
	key:               [33]u8,
	chain_code:        [32]u8,
	depth:             u8,
	parent_fingerprint: [4]u8,
	child_number:      u32,
	is_private:        bool,
}

// HARDENED is the bit set on a hardened child index (index >= HARDENED).
HARDENED :: 0x8000_0000

// Error is the result code of every fallible BIP-32 operation.
Error :: enum {
	None,
	Invalid_Seed_Length,
	Invalid_Key,
	Invalid_Path,
	Hardened_From_Public,
	Depth_Overflow,
	Invalid_Serialization,
	Invalid_Checksum,
	Buffer_Too_Small,
	Crypto_Failed,
}

// Mainnet version bytes (the only versions this package reads or writes).
VERSION_PRIVATE :: [4]u8{0x04, 0x88, 0xAD, 0xE4}
VERSION_PUBLIC :: [4]u8{0x04, 0x88, 0xB2, 0x1E}

// SERIALIZED_LEN is the length of the binary extended-key payload.
SERIALIZED_LEN :: 78

// key_wipe zeroes an extended key (private or public) in place. Call it on
// every private Extended_Key copy when it is no longer needed.
key_wipe :: proc(key: ^Extended_Key) {
	if key == nil {
		return
	}
	mem.zero_explicit(raw_data(&key.key), size_of(key.key))
	mem.zero_explicit(raw_data(&key.chain_code), size_of(key.chain_code))
	mem.zero_explicit(raw_data(&key.parent_fingerprint), size_of(key.parent_fingerprint))
	key.depth = 0
	key.child_number = 0
	key.is_private = false
}

// secret_of returns the 32-byte secret of a private extended key.
// For a public key it returns zeroes; check is_private first.
@(require_results)
secret_of :: proc "contextless" (key: Extended_Key) -> [32]u8 {
	out: [32]u8
	if !key.is_private {
		return out
	}
	k := key
	copy(out[:], k.key[1:33])
	return out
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

// sha256_of writes SHA-256(data) into out.
@(private = "package")
sha256_of :: proc(data: []u8, out: ^[32]u8) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, out[:])
}

// hash160_of_pubkey returns RIPEMD-160(SHA-256(pubkey)) (20 bytes).
@(private = "package", require_results)
hash160_of_pubkey :: proc(pubkey: [33]u8) -> [20]u8 {
	pk := pubkey
	digest: [32]u8
	sha256_of(pk[:], &digest)
	out: [20]u8
	ripemd160_hash(digest[:], &out)
	mem.zero_explicit(raw_data(&digest), size_of(digest))
	return out
}

// fingerprint_of_pubkey returns the first 4 bytes of HASH160(pubkey):
// the BIP-32 fingerprint of the holder of pubkey.
@(require_results)
fingerprint_of_pubkey :: proc(pubkey: [33]u8) -> [4]u8 {
	h := hash160_of_pubkey(pubkey)
	out: [4]u8
	copy(out[:], h[:4])
	return out
}

// public_key_of returns the compressed public key of an extended key:
// the key bytes themselves for a public key, or the public key derived
// from the secret for a private key.
@(require_results)
public_key_of :: proc(ctx: ^secp.Context, key: Extended_Key) -> ([33]u8, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	if !key.is_private {
		return key.key, .None
	}
	if key.key[0] != 0 {
		return {}, .Invalid_Key
	}
	secret := secret_of(key)
	defer mem.zero_explicit(raw_data(&secret), size_of(secret))
	pub, err := secp.public_key_create_compressed(ctx, secret)
	if err != .None {
		if err == .Context_Invalid {
			return {}, .Crypto_Failed
		}
		return {}, .Invalid_Key
	}
	return pub, .None
}

// fingerprint returns the BIP-32 fingerprint of an extended key: the
// first 4 bytes of HASH160 of its compressed public key.
@(require_results)
fingerprint :: proc(ctx: ^secp.Context, key: Extended_Key) -> ([4]u8, Error) {
	pub, err := public_key_of(ctx, key)
	if err != .None {
		return {}, err
	}
	return fingerprint_of_pubkey(pub), .None
}

// neuter converts a private extended key to its public form (same chain
// code, depth, parent fingerprint and child number). A public key is
// returned unchanged.
@(require_results)
neuter :: proc(ctx: ^secp.Context, key: Extended_Key) -> (Extended_Key, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	if !key.is_private {
		return key, .None
	}
	pub, err := public_key_of(ctx, key)
	if err != .None {
		return {}, err
	}
	out := key
	out.key = pub
	out.is_private = false
	return out, .None
}

// master_from_seed derives the master extended private key from a seed of
// 16..64 bytes: I = HMAC-SHA512(key = "Bitcoin seed", data = seed), the
// secret is I_L and the chain code is I_R. A seed outside that range is
// .Invalid_Seed_Length; an out-of-range I_L is .Invalid_Key.
@(require_results)
master_from_seed :: proc(ctx: ^secp.Context, seed: []u8) -> (Extended_Key, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	if len(seed) < 16 || len(seed) > 64 {
		return {}, .Invalid_Seed_Length
	}
	i_bytes: [64]u8
	defer mem.zero_explicit(raw_data(&i_bytes), size_of(i_bytes))
	hmac_sha512(transmute([]u8)string("Bitcoin seed"), seed, &i_bytes)
	secret: secp.Secret_Key
	copy(secret[:], i_bytes[:32])
	defer mem.zero_explicit(raw_data(&secret), size_of(secret))
	if !secp.secret_key_verify(ctx, secret) {
		return {}, .Invalid_Key
	}
	out: Extended_Key
	out.key[0] = 0
	copy(out.key[1:33], secret[:])
	copy(out.chain_code[:], i_bytes[32:64])
	out.depth = 0
	out.parent_fingerprint = {}
	out.child_number = 0
	out.is_private = true
	return out, .None
}

// derive_child derives the child key for index from a private or public
// parent (BIP-32 CKDpriv / CKDpub). Hardened derivation from a public
// parent is .Hardened_From_Public. Per the spec, a child is invalid when
// I_L >= n or the resulting key is zero; those cases are .Invalid_Key
// (callers should move to the next index). Depth 255 cannot derive.
@(require_results)
derive_child :: proc(ctx: ^secp.Context, key: Extended_Key, index: u32) -> (Extended_Key, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	if key.depth == 255 {
		return {}, .Depth_Overflow
	}
	hardened := is_hardened(index)
	if hardened && !key.is_private {
		return {}, .Hardened_From_Public
	}
	data: [37]u8
	defer mem.zero_explicit(raw_data(&data), size_of(data))
	index_be: [4]u8
	index_be[0] = u8(index >> 24)
	index_be[1] = u8(index >> 16)
	index_be[2] = u8(index >> 8)
	index_be[3] = u8(index)
	if hardened {
		if key.key[0] != 0 {
			return {}, .Invalid_Key
		}
		k := key
		copy(data[:33], k.key[:])
	} else {
		pub, perr := public_key_of(ctx, key)
		if perr != .None {
			return {}, perr
		}
		copy(data[:33], pub[:])
	}
	copy(data[33:37], index_be[:])
	i_bytes: [64]u8
	defer mem.zero_explicit(raw_data(&i_bytes), size_of(i_bytes))
	chain_code := key.chain_code
	hmac_sha512(chain_code[:], data[:], &i_bytes)
	tweak: [32]u8
	copy(tweak[:], i_bytes[:32])
	defer mem.zero_explicit(raw_data(&tweak), size_of(tweak))
	parent_fp, ferr := fingerprint(ctx, key)
	if ferr != .None {
		return {}, ferr
	}
	out: Extended_Key
	out.depth = key.depth + 1
	out.parent_fingerprint = parent_fp
	out.child_number = index
	copy(out.chain_code[:], i_bytes[32:64])
	if key.is_private {
		if key.key[0] != 0 {
			return {}, .Invalid_Key
		}
		parent_secret := secret_of(key)
		defer mem.zero_explicit(raw_data(&parent_secret), size_of(parent_secret))
		child_secret, terr := secp.secret_key_tweak_add(ctx, parent_secret, tweak)
		if terr != .None {
			if terr == .Context_Invalid {
				return {}, .Crypto_Failed
			}
			return {}, .Invalid_Key
		}
		out.key[0] = 0
		copy(out.key[1:33], child_secret[:])
		mem.zero_explicit(raw_data(&child_secret), size_of(child_secret))
		out.is_private = true
	} else {
		child_pub, terr := secp.public_key_tweak_add(ctx, key.key, tweak)
		if terr != .None {
			if terr == .Context_Invalid {
				return {}, .Crypto_Failed
			}
			return {}, .Invalid_Key
		}
		out.key = child_pub
		out.is_private = false
	}
	return out, .None
}
