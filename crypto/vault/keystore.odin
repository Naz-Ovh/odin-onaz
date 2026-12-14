package vault

import "core:crypto"
import "core:crypto/aes"
import "core:fmt"
import "core:mem"
import "core:strings"
import types "onaz:chain/evm/types"
import secp "onaz:crypto/secp256k1"

// Keystore_Options selects scrypt work factors for encryption.
Keystore_Options :: struct { n, r, p: u32 }
KEYSTORE_DEFAULT :: Keystore_Options{n = 262144, r = 8, p = 1}
// KEYSTORE_LIGHT is only for tests, never for protecting real keys.
KEYSTORE_LIGHT :: Keystore_Options{n = 16, r = 1, p = 1}

// keystore_mac hashes derived_key[16:32] concatenated with ciphertext.
@(require_results)
keystore_mac :: proc(derived_key, ciphertext: []u8) -> ([32]u8, Error) {
	if len(derived_key) < 32 {
		return {}, .Invalid_Params
	}
	return types.keccak256_multi(derived_key[16:32], ciphertext), .None
}

@(private, require_results)
keystore_derive :: proc(ks: ^Keystore, password: string, out: []u8, allocator := context.allocator) -> Error {
	switch ks.kdf {
	case .Scrypt:
		return scrypt(transmute([]u8)password, ks.salt[:ks.salt_len], ks.n, ks.r, ks.p, out, allocator)
	case .Pbkdf2:
		return pbkdf2_sha256(transmute([]u8)password, ks.salt[:ks.salt_len], ks.c, out)
	}
	return .Unsupported_Kdf
}

// keystore_decrypt authenticates before decrypting. The returned secret must be wiped.
// The optional unauthenticated address field is ignored.
@(require_results)
keystore_decrypt :: proc(input, password: string, allocator := context.allocator) -> (result: [32]u8, err: Error) {
	ks, parse_err := keystore_parse(input, allocator)
	if parse_err != .None {
		return {}, parse_err
	}
	key: [32]u8
	defer mem.zero_explicit(&key, size_of(key))
	err = keystore_derive(&ks, password, key[:], allocator)
	if err != .None {
		return {}, err
	}
	mac, mac_err := keystore_mac(key[:], ks.ciphertext[:])
	if mac_err != .None {
		return {}, mac_err
	}
	if crypto.compare_constant_time(mac[:], ks.mac[:]) != 1 {
		return {}, .Invalid_Mac
	}
	ctx: aes.Context_CTR
	aes.init_ctr(&ctx, key[:16], ks.iv[:])
	defer aes.reset_ctr(&ctx)
	aes.xor_bytes_ctr(&ctx, result[:], ks.ciphertext[:])
	return result, .None
}

// keystore_encrypt creates a v3 JSON keyfile. The returned string belongs to the caller.
@(require_results)
keystore_encrypt :: proc(secret: [32]u8, password: string, opts := KEYSTORE_DEFAULT, allocator := context.allocator) -> (string, Error) {
	key_copy := secret
	defer mem.zero_explicit(&key_copy, size_of(key_copy))
	when !crypto.HAS_RAND_BYTES {
		return "", .Random_Failed
	}
	ctx, ctx_err := secp.context_create()
	if ctx_err != .None {
		return "", .Invalid_Params
	}
	defer secp.context_destroy(&ctx)
	pub, pub_err := secp.public_key_create_xy(&ctx, key_copy)
	if pub_err != .None {
		return "", .Invalid_Params
	}
	address := types.address_from_uncompressed_pubkey(pub)
	salt: [32]u8
	iv, uuid: [16]u8
	crypto.rand_bytes(salt[:])
	crypto.rand_bytes(iv[:])
	crypto.rand_bytes(uuid[:])
	uuid[6] = (uuid[6] & 0x0f) | 0x40
	uuid[8] = (uuid[8] & 0x3f) | 0x80
	key: [32]u8
	defer mem.zero_explicit(&key, size_of(key))
	err := scrypt(transmute([]u8)password, salt[:], opts.n, opts.r, opts.p, key[:], allocator)
	if err != .None {
		return "", err
	}
	ciphertext: [32]u8
	aes_ctx: aes.Context_CTR
	aes.init_ctr(&aes_ctx, key[:16], iv[:])
	defer aes.reset_ctr(&aes_ctx)
	aes.xor_bytes_ctr(&aes_ctx, ciphertext[:], key_copy[:])
	mac, mac_err := keystore_mac(key[:], ciphertext[:])
	if mac_err != .None {
		return "", mac_err
	}
	return keystore_json(opts, address, uuid, salt, iv, ciphertext, mac, allocator)
}

@(private, require_results)
keystore_json :: proc(opts: Keystore_Options, address: types.Address, uuid: [16]u8, salt: [32]u8, iv: [16]u8, ciphertext, mac: [32]u8, allocator := context.allocator) -> (string, Error) {
	a, u, s, i, c, m := address, uuid, salt, iv, ciphertext, mac
	ah: [40]u8
	uh, ih: [32]u8
	sh, ch, mh: [64]u8
	_, _ = types.hex_encode_buf(a[:], ah[:])
	_, _ = types.hex_encode_buf(u[:], uh[:])
	_, _ = types.hex_encode_buf(s[:], sh[:])
	_, _ = types.hex_encode_buf(i[:], ih[:])
	_, _ = types.hex_encode_buf(c[:], ch[:])
	_, _ = types.hex_encode_buf(m[:], mh[:])
	buf: [1024]u8
	result := fmt.bprintf(buf[:], `{{"address":"%s","id":"%s-%s-%s-%s-%s","version":3,"crypto":{{"cipher":"aes-128-ctr","cipherparams":{{"iv":"%s"}},"ciphertext":"%s","kdf":"scrypt","kdfparams":{{"dklen":32,"n":%d,"r":%d,"p":%d,"salt":"%s"}},"mac":"%s"}}}}`, string(ah[:]), string(uh[:8]), string(uh[8:12]), string(uh[12:16]), string(uh[16:20]), string(uh[20:]), string(ih[:]), string(ch[:]), opts.n, opts.r, opts.p, string(sh[:]), string(mh[:]))
	out, alloc_err := strings.clone(result, allocator)
	if alloc_err != nil {
		return "", .Out_Of_Memory
	}
	return out, .None
}
