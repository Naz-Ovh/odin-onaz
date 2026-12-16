// bcrypt_pbkdf (OpenSSH key derivation) in pure Odin. Built on
// onaz:crypto/blowfish and core:crypto/sha2 with striped PBKDF2 output.
package bcrypt_pbkdf

import "core:crypto"
import "core:crypto/sha2"
import "onaz:crypto/blowfish"

// MAX_KEY_LEN is the largest output length accepted for compatibility.
MAX_KEY_LEN :: 1024

// Error reports passphrase, salt, rounds and output length failures.
Error :: enum {
	None,
	Empty_Passphrase,
	Empty_Salt,
	Invalid_Rounds,
	Invalid_Output_Length,
}

@(private = "file")
HASH_SIZE :: 32

// derive_into derives key_len=len(out) bytes into caller memory without allocation.
@(require_results)
derive_into :: proc(out, passphrase, salt: []u8, rounds: u32) -> Error {
	if len(passphrase) == 0 {
		return .Empty_Passphrase
	}
	if len(salt) == 0 {
		return .Empty_Salt
	}
	if rounds == 0 {
		return .Invalid_Rounds
	}
	if len(out) == 0 || len(out) > MAX_KEY_LEN {
		return .Invalid_Output_Length
	}

	sha2pass: [sha2.DIGEST_SIZE_512]u8
	defer crypto.zero_explicit(&sha2pass, size_of(sha2pass))
	salt_hash: [sha2.DIGEST_SIZE_512]u8
	defer crypto.zero_explicit(&salt_hash, size_of(salt_hash))
	accum: [HASH_SIZE]u8
	defer crypto.zero_explicit(&accum, size_of(accum))
	block: [HASH_SIZE]u8
	defer crypto.zero_explicit(&block, size_of(block))
	counter: [4]u8
	defer crypto.zero_explicit(&counter, size_of(counter))

	sha512_once(sha2pass[:], passphrase)

	stride := (len(out) + HASH_SIZE - 1) / HASH_SIZE
	for block_index in 1 ..= stride {
		counter[0] = u8(block_index >> 24)
		counter[1] = u8(block_index >> 16)
		counter[2] = u8(block_index >> 8)
		counter[3] = u8(block_index)

		ctx: sha2.Context_512
		sha2.init_512(&ctx)
		sha2.update(&ctx, salt)
		sha2.update(&ctx, counter[:])
		sha2.final(&ctx, salt_hash[:])

		bcrypt_hash(&block, sha2pass[:], salt_hash[:])
		copy(accum[:], block[:])
		for _ in 1 ..< rounds {
			sha512_once(salt_hash[:], block[:])
			bcrypt_hash(&block, sha2pass[:], salt_hash[:])
			for i in 0 ..< HASH_SIZE {
				accum[i] ~= block[i]
			}
		}

		for i in 0 ..< HASH_SIZE {
			index := i * stride + (block_index - 1)
			if index < len(out) {
				out[index] = accum[i]
			}
		}
	}
	return .None
}

// derive allocates and returns the derived key; free it with delete(key, allocator).
@(require_results)
derive :: proc(passphrase, salt: []u8, rounds: u32, key_len: int, allocator := context.allocator) -> ([]u8, Error) {
	if len(passphrase) == 0 {
		return nil, .Empty_Passphrase
	}
	if len(salt) == 0 {
		return nil, .Empty_Salt
	}
	if rounds == 0 {
		return nil, .Invalid_Rounds
	}
	if key_len <= 0 || key_len > MAX_KEY_LEN {
		return nil, .Invalid_Output_Length
	}
	out, alloc_err := make([]u8, key_len, allocator)
	if alloc_err != nil {
		return nil, .Invalid_Output_Length
	}
	err := derive_into(out, passphrase, salt, rounds)
	if err != .None {
		crypto.zero_explicit(raw_data(out), len(out))
		delete(out, allocator)
		return nil, err
	}
	return out, .None
}

@(private = "file")
sha512_once :: proc(out: []u8, data: []u8) {
	ctx: sha2.Context_512
	sha2.init_512(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, out)
}

// bcrypt_hash performs Eksblowfish setup and 64 ECB rounds on the seed.
@(private = "package")
bcrypt_hash :: proc(out: ^[HASH_SIZE]u8, sha2pass, sha2salt: []u8) {
	c: blowfish.Cipher
	defer blowfish.reset(&c)
	err := blowfish.init_salted(&c, sha2pass, sha2salt)
	if err != .None {
		return
	}
	for _ in 0 ..< 64 {
		blowfish.expand_key(&c, sha2salt, nil)
		blowfish.expand_key(&c, sha2pass, nil)
	}

	words: [8]u32
	defer crypto.zero_explicit(&words, size_of(words))
	magic_str := "OxychromaticBlowfishSwatDynamite"
	magic := transmute([]u8)magic_str
	for i in 0 ..< 8 {
		base := i * 4
		words[i] = (u32(magic[base]) << 24) |
			(u32(magic[base + 1]) << 16) |
			(u32(magic[base + 2]) << 8) |
			u32(magic[base + 3])
	}
	for _ in 0 ..< 64 {
		for i := 0; i < 8; i += 2 {
			words[i], words[i + 1] = blowfish.encrypt_u32_pair(&c, words[i], words[i + 1])
		}
	}
	// OpenSSH writes the final words in little-endian byte order.
	for i in 0 ..< 8 {
		w := words[i]
		out[i * 4 + 0] = u8(w)
		out[i * 4 + 1] = u8(w >> 8)
		out[i * 4 + 2] = u8(w >> 16)
		out[i * 4 + 3] = u8(w >> 24)
	}
}
