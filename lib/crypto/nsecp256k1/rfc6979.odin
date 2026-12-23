// RFC 6979 HMAC-SHA256 nonce derivation, built on Odin's core:crypto/sha2.
// Port of the RFC 6979 PRNG part of hash_impl.h and the default nonce
// function in secp256k1.c.
package nsecp256k1

import "base:runtime"
import "core:crypto"
import "core:crypto/sha2"

// HMAC-SHA256 state (outer and inner SHA-256 contexts).
Hmac_Sha256 :: struct {
	outer: sha2.Context_256,
	inner: sha2.Context_256,
}

// HMAC-SHA256 with a zeroized key buffer; arbitrary key lengths as in C.
hmac_sha256_initialize :: proc "contextless" (hash: ^Hmac_Sha256, key: []u8) {
	// core:crypto/sha2 takes an implicit context; give this helper an empty one.
	context = runtime.Context{}
	rkey: [64]u8
	if len(key) <= len(rkey) {
		copy(rkey[:], key)
	} else {
		sha: sha2.Context_256
		sha2.init_256(&sha)
		sha2.update(&sha, key)
		sha2.final(&sha, rkey[:32])
		crypto.zero_explicit(&sha, size_of(sha))
	}

	sha2.init_256(&hash.outer)
	for i in 0 ..< len(rkey) {
		rkey[i] ~= 0x5c
	}
	sha2.update(&hash.outer, rkey[:])

	sha2.init_256(&hash.inner)
	for i in 0 ..< len(rkey) {
		rkey[i] ~= 0x5c ~ 0x36
	}
	sha2.update(&hash.inner, rkey[:])
	crypto.zero_explicit(&rkey, size_of(rkey))
}

// Absorb data into the inner HMAC hash.
hmac_sha256_write :: proc "contextless" (hash: ^Hmac_Sha256, data: []u8) {
	context = runtime.Context{}
	sha2.update(&hash.inner, data)
}

// Finalize HMAC into out32; resets both SHA-256 contexts.
hmac_sha256_finalize :: proc "contextless" (hash: ^Hmac_Sha256, out32: ^[32]u8) {
	context = runtime.Context{}
	temp: [32]u8
	sha2.final(&hash.inner, temp[:])
	sha2.update(&hash.outer, temp[:])
	sha2.final(&hash.outer, out32[:])
	crypto.zero_explicit(&temp, size_of(temp))
}

// Clear an HMAC context.
hmac_sha256_clear :: proc "contextless" (hash: ^Hmac_Sha256) {
	crypto.zero_explicit(hash, size_of(Hmac_Sha256))
}

// RFC 6979 PRNG state: 32-byte V and K plus retry flag.
Rfc6979_Hmac_Sha256 :: struct {
	v:     [32]u8,
	k:     [32]u8,
	retry: int,
}

// Seed the RFC 6979 PRNG from key material; steps 3.2.b-f.
rfc6979_hmac_sha256_initialize :: proc "contextless" (rng: ^Rfc6979_Hmac_Sha256, key: []u8) {
	hmac: Hmac_Sha256
	zero := [1]u8{0x00}
	one := [1]u8{0x01}

	for i in 0 ..< 32 {
		rng.v[i] = 0x01
		rng.k[i] = 0x00
	}

	hmac_sha256_initialize(&hmac, rng.k[:])
	hmac_sha256_write(&hmac, rng.v[:])
	hmac_sha256_write(&hmac, zero[:])
	hmac_sha256_write(&hmac, key)
	hmac_sha256_finalize(&hmac, &rng.k)
	hmac_sha256_initialize(&hmac, rng.k[:])
	hmac_sha256_write(&hmac, rng.v[:])
	hmac_sha256_finalize(&hmac, &rng.v)

	hmac_sha256_initialize(&hmac, rng.k[:])
	hmac_sha256_write(&hmac, rng.v[:])
	hmac_sha256_write(&hmac, one[:])
	hmac_sha256_write(&hmac, key)
	hmac_sha256_finalize(&hmac, &rng.k)
	hmac_sha256_initialize(&hmac, rng.k[:])
	hmac_sha256_write(&hmac, rng.v[:])
	hmac_sha256_finalize(&hmac, &rng.v)
	rng.retry = 0
	hmac_sha256_clear(&hmac)
}

// Produce outlen pseudorandom bytes; steps 3.2.h.
rfc6979_hmac_sha256_generate :: proc "contextless" (rng: ^Rfc6979_Hmac_Sha256, out: []u8) {
	zero := [1]u8{0x00}
	if rng.retry != 0 {
		hmac: Hmac_Sha256
		hmac_sha256_initialize(&hmac, rng.k[:])
		hmac_sha256_write(&hmac, rng.v[:])
		hmac_sha256_write(&hmac, zero[:])
		hmac_sha256_finalize(&hmac, &rng.k)
		hmac_sha256_initialize(&hmac, rng.k[:])
		hmac_sha256_write(&hmac, rng.v[:])
		hmac_sha256_finalize(&hmac, &rng.v)
		hmac_sha256_clear(&hmac)
	}

	remaining := out
	for len(remaining) > 0 {
		hmac: Hmac_Sha256
		hmac_sha256_initialize(&hmac, rng.k[:])
		hmac_sha256_write(&hmac, rng.v[:])
		hmac_sha256_finalize(&hmac, &rng.v)
		now := min(32, len(remaining))
		copy(remaining[:now], rng.v[:now])
		remaining = remaining[now:]
		hmac_sha256_clear(&hmac)
	}
	rng.retry = 1
}

// Clear RFC 6979 PRNG state.
rfc6979_hmac_sha256_clear :: proc "contextless" (rng: ^Rfc6979_Hmac_Sha256) {
	crypto.zero_explicit(rng, size_of(Rfc6979_Hmac_Sha256))
}

// Default RFC 6979 nonce function: HMAC-SHA256 over key, reduced message,
// and optional 32-byte extra data and 16-byte algorithm name.
nonce_function_rfc6979 :: proc "contextless" (
	nonce32: ^[32]u8,
	msg32:  ^[32]u8,
	key32:  ^[32]u8,
	algo16: ^[16]u8,
	data:   ^[32]u8,
	counter: uint,
) -> bool {
	keydata: [112]u8
	msg: Sc
	msgmod32: [32]u8
	rng: Rfc6979_Hmac_Sha256

	_ = sc_set_b32(&msg, msg32)
	sc_get_b32(&msgmod32, &msg)
	copy(keydata[0:32], key32[:])
	copy(keydata[32:64], msgmod32[:])
	offset := 64
	if data != nil {
		copy(keydata[offset:offset + 32], data[:])
		offset += 32
	}
	if algo16 != nil {
		copy(keydata[offset:offset + 16], algo16[:])
		offset += 16
	}
	rfc6979_hmac_sha256_initialize(&rng, keydata[:offset])
	crypto.zero_explicit(&keydata, size_of(keydata))
	for i := uint(0); ; i += 1 {
		rfc6979_hmac_sha256_generate(&rng, nonce32[:])
		if i == counter {
			break
		}
	}
	crypto.zero_explicit(&msgmod32, size_of(msgmod32))
	sc_clear(&msg)
	rfc6979_hmac_sha256_clear(&rng)
	return true
}
