package ono

import "core:crypto"
import "core:crypto/chacha20poly1305"
import "core:encoding/base64"
import "core:encoding/endian"

// SESSION_COOKIE_LIMIT bounds the encoded name and value, including their separator.
@(private)
SESSION_COOKIE_LIMIT :: 4096

@(private)
SESSION_COOKIE_OVERHEAD :: 8 + chacha20poly1305.XIV_SIZE + chacha20poly1305.TAG_SIZE

// session_cookie_seal encrypts data and authenticates its expiry and cookie name.
@(private, require_results)
session_cookie_seal :: proc(name: string, key: [32]u8, expiry: u64, data, out: []u8) -> (n: int, ok: bool) {
	if len(name) == 0 || len(name) > 256 || len(data) > SESSION_COOKIE_LIMIT - SESSION_COOKIE_OVERHEAD {
		return 0, false
	}
	bytes: [SESSION_COOKIE_LIMIT]u8
	raw_len := SESSION_COOKIE_OVERHEAD + len(data)
	encoded_len := base64.encoded_len(bytes[:raw_len], {.No_Padding})
	if encoded_len > SESSION_COOKIE_LIMIT - len(name) - 1 || len(out) < encoded_len {
		return 0, false
	}
	if !endian.put_u64(bytes[:8], .Big, expiry) {
		return 0, false
	}
	// crypto.rand_bytes reads the OS secure source. A fresh 192-bit random nonce cannot repeat
	// in practice: after 2^96 cookies under one key the chance of any repeat is about 2^-64.
	nonce := bytes[8:8 + chacha20poly1305.XIV_SIZE]
	crypto.rand_bytes(nonce)
	aad: [264]u8
	copy(aad[:], name)
	copy(aad[len(name):], bytes[:8])
	ctx: chacha20poly1305.Context
	key := key
	chacha20poly1305.init_xchacha(&ctx, key[:])
	defer crypto.zero_explicit(&ctx, size_of(ctx))
	cipher := bytes[8 + chacha20poly1305.XIV_SIZE:raw_len - chacha20poly1305.TAG_SIZE]
	tag := bytes[raw_len - chacha20poly1305.TAG_SIZE:raw_len]
	chacha20poly1305.seal(&ctx, cipher, tag, nonce, aad[:len(name) + 8], data)
	encoded, err := base64.encode_into_buf(out, bytes[:raw_len], base64.ENC_URL_TABLE, {.No_Padding})
	if err != nil {
		return 0, false
	}
	return len(encoded), true
}

// session_cookie_open rejects malformed, expired, changed, or wrongly named cookies.
@(private, require_results)
session_cookie_open :: proc(name, encoded: string, keys: [][32]u8, now: u64, out: []u8) -> (n: int, ok: bool) {
	if len(name) == 0 || len(name) > 256 || len(encoded) > SESSION_COOKIE_LIMIT - len(name) - 1 || len(keys) == 0 {
		return 0, false
	}
	bytes: [SESSION_COOKIE_LIMIT]u8
	raw, err := base64.decode_into_buf(bytes[:], encoded, base64.DEC_URL_TABLE, {.Strict, .No_Padding})
	if err != nil || len(raw) < SESSION_COOKIE_OVERHEAD {
		return 0, false
	}
	expiry, valid := endian.get_u64(raw[:8], .Big)
	if !valid || expiry <= now {
		return 0, false
	}
	nonce := raw[8:8 + chacha20poly1305.XIV_SIZE]
	cipher := raw[8 + chacha20poly1305.XIV_SIZE:len(raw) - chacha20poly1305.TAG_SIZE]
	tag := raw[len(raw) - chacha20poly1305.TAG_SIZE:]
	if len(cipher) > len(out) {
		return 0, false
	}
	aad: [264]u8
	copy(aad[:], name)
	copy(aad[len(name):], raw[:8])
	for &key in keys {
		ctx: chacha20poly1305.Context
		chacha20poly1305.init_xchacha(&ctx, key[:])
		valid_key := chacha20poly1305.open(&ctx, out[:len(cipher)], nonce, aad[:len(name) + 8], cipher, tag)
		crypto.zero_explicit(&ctx, size_of(ctx))
		if valid_key {
			return len(cipher), true
		}
	}
	return 0, false
}
