package main

import "core:mem"
import "core:crypto/chacha20poly1305"
import vault "onaz:crypto/vault"

main :: proc() {
	key_secret: [32]u8
	key_secret[31] = 1
	defer mem.zero_explicit(&key_secret, size_of(key_secret))
	// Light work factors are for examples and tests only.
	encoded, encrypt_err := vault.keystore_encrypt(key_secret, "example password", vault.KEYSTORE_LIGHT)
	assert(encrypt_err == .None)
	defer delete(encoded)
	decoded, decrypt_err := vault.keystore_decrypt(encoded, "example password")
	assert(decrypt_err == .None && decoded == key_secret)
	defer mem.zero_explicit(&decoded, size_of(decoded))
	parsed, parse_err := vault.keystore_parse(encoded)
	assert(parse_err == .None && parsed.n == vault.KEYSTORE_LIGHT.n)

	params := vault.Params{memory_kib = 32, passes = 2, parallelism = 1}
	secret := []u8{1, 2, 3}
	defer mem.zero_explicit(raw_data(secret), len(secret))
	blob, err := vault.seal(secret, "example password", params)
	assert(err == .None)
	defer delete(blob)
	plain, open_err := vault.open(blob, "example password")
	assert(open_err == .None)
	defer delete(plain)
	defer mem.zero_explicit(raw_data(plain), len(plain))
	assert(string(plain) == string(secret))
	header, header_err := vault.header_parse(blob)
	assert(header_err == .None)
	key, key_err := vault.derive_key("example password", header.params)
	assert(key_err == .None)
	defer mem.zero_explicit(&key, size_of(key))
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key[:])
	defer chacha20poly1305.reset(&ctx)
	manual: [3]u8
	defer mem.zero_explicit(&manual, size_of(manual))
	ok := chacha20poly1305.open(&ctx, manual[:], header.nonce[:], blob[:vault.BLOB_HEADER_SIZE], blob[vault.BLOB_HEADER_SIZE:][:len(manual)], blob[vault.BLOB_HEADER_SIZE + len(manual):])
	assert(ok && string(manual[:]) == string(secret))
}
