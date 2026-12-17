// Stack-resident PKCE S256, cryptographic URL-safe state generation and helpers.
package oauth2

import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/base64"

@(private)
verifier_char_valid :: proc "contextless" (c: u8) -> bool {
	switch c {
	case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '-', '.', '_', '~':
		return true
	}
	return false
}

// fill_random_state writes len(dst) unbiased URL-safe random characters into dst.
@(private)
fill_random_state :: proc(dst: []u8) {
	alphabet := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
	buf: [64]u8
	for at := 0; at < len(dst); {
		take := min(len(buf), len(dst) - at)
		crypto.rand_bytes(buf[:take])
		for i in 0 ..< take {
			// 64 divides 256, so masking six bits is uniform with no rejection.
			dst[at + i] = alphabet[buf[i] & 0x3f]
		}
		at += take
	}
	crypto.zero_explicit(&buf, len(buf))
}

// generate_state fills dst with URL-safe cryptographic random characters and returns it.
@(require_results)
generate_state :: proc(dst: []u8) -> (string, Error) {
	if len(dst) == 0 {
		return "", .Invalid_Argument
	}
	fill_random_state(dst)
	return string(dst), .None
}

// pkce_challenge_s256 computes the RFC 7636 S256 challenge for verifier into dst.
@(require_results)
pkce_challenge_s256 :: proc(verifier: string, dst: ^[43]u8) -> (string, Error) {
	if dst == nil {
		return "", .Invalid_Argument
	}
	if len(verifier) < 43 || len(verifier) > 128 {
		return "", .Invalid_Argument
	}
	for i in 0 ..< len(verifier) {
		if !verifier_char_valid(verifier[i]) {
			return "", .Invalid_Argument
		}
	}
	digest: [sha2.DIGEST_SIZE_256]u8
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]u8)verifier)
	sha2.final(&ctx, digest[:])
	encoded, berr := base64.encode_into_buf(dst[:], digest[:], base64.ENC_URL_TABLE, {.No_Padding})
	crypto.zero_explicit(&digest, len(digest))
	if berr != nil || len(encoded) != 43 {
		return "", .Invalid_Argument
	}
	return string(dst[:43]), .None
}

// pkce_generate returns a fresh 43-character verifier and its S256 challenge.
@(require_results)
pkce_generate :: proc() -> (Pkce, Error) {
	p: Pkce
	if _, err := generate_state(p.verifier[:43]); err != .None {
		return {}, err
	}
	p.verifier_len = 43
	if _, err := pkce_challenge_s256(string(p.verifier[:p.verifier_len]), &p.challenge); err != .None {
		return {}, err
	}
	return p, .None
}
