package vault

import "core:encoding/hex"
import "core:encoding/json"

// Keystore_Kdf identifies supported version 3 key derivation functions.
Keystore_Kdf :: enum { Scrypt, Pbkdf2 }

// Keystore contains decoded, non-secret keystore parameters.
Keystore :: struct {
	kdf: Keystore_Kdf,
	n, r, p, c, dklen: u32,
	salt: [1024]u8,
	salt_len: int,
	iv: [16]u8,
	ciphertext: [32]u8,
	mac: [32]u8,
}

@(private, require_results)
object_value :: proc(v: json.Value) -> (json.Object, bool) {
	switch x in v {
	case json.Object:
		return x, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Array:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
field_object :: proc(obj: json.Object, name: string) -> (json.Object, bool) {
	v, ok := obj[name]
	if !ok {
		return nil, false
	}
	return object_value(v)
}

@(private, require_results)
field_string :: proc(obj: json.Object, name: string) -> (string, bool) {
	v, ok := obj[name]
	if !ok {
		return "", false
	}
	switch x in v {
	case json.String:
		return string(x), true
	case json.Null, json.Integer, json.Float, json.Boolean, json.Object, json.Array:
		return "", false
	}
	return "", false
}

@(private, require_results)
field_uint :: proc(obj: json.Object, name: string) -> (u32, bool) {
	v, ok := obj[name]
	if !ok {
		return 0, false
	}
	switch x in v {
	case json.Integer:
		if x >= 0 && u64(x) <= u64(max(u32)) {
			return u32(x), true
		}
	case json.Null, json.Float, json.Boolean, json.String, json.Object, json.Array:
	}
	return 0, false
}

@(private, require_results)
field_hex :: proc(obj: json.Object, name: string, out: []u8, exact: bool) -> (int, bool) {
	s, ok := field_string(obj, name)
	if !ok || len(s) % 2 != 0 || len(s) / 2 > len(out) || (exact && len(s) / 2 != len(out)) {
		return 0, false
	}
	decoded, valid := hex.decode_into_buffer(transmute([]u8)s, out)
	return len(decoded), valid
}

// keystore_parse decodes a version 3 JSON object without decrypting it.
// Address is informational and deliberately ignored, as permitted by v3.
@(require_results)
keystore_parse :: proc(input: string, allocator := context.allocator) -> (Keystore, Error) {
	if len(input) > 1024 * 1024 {
		return {}, .Invalid_Params
	}
	root, parse_err := json.parse_bytes(transmute([]u8)input, .JSON, true, allocator)
	if parse_err != .None {
		if parse_err == .Out_Of_Memory {
			return {}, .Out_Of_Memory
		}
		return {}, .Invalid_Json
	}
	defer json.destroy_value(root, allocator)
	obj, ok := object_value(root)
	if !ok {
		return {}, .Invalid_Json
	}
	version, version_ok := field_uint(obj, "version")
	if !version_ok || version != 3 {
		return {}, .Invalid_Format
	}
	crypto_obj, has_crypto := field_object(obj, "crypto")
	other, has_other := field_object(obj, "Crypto")
	if has_crypto && has_other {
		return {}, .Invalid_Json
	}
	if !has_crypto {
		crypto_obj = other
		if !has_other {
			return {}, .Invalid_Json
		}
	}
	return parse_crypto(crypto_obj)
}

@(private, require_results)
parse_crypto :: proc(obj: json.Object) -> (ks: Keystore, err: Error) {
	cipher, ok := field_string(obj, "cipher")
	if !ok || cipher != "aes-128-ctr" {
		return {}, .Unsupported_Cipher
	}
	cp, cp_ok := field_object(obj, "cipherparams")
	kp, kp_ok := field_object(obj, "kdfparams")
	if !cp_ok || !kp_ok {
		return {}, .Invalid_Json
	}
	_, iv_ok := field_hex(cp, "iv", ks.iv[:], true)
	_, ct_ok := field_hex(obj, "ciphertext", ks.ciphertext[:], true)
	_, mac_ok := field_hex(obj, "mac", ks.mac[:], true)
	ks.salt_len, ok = field_hex(kp, "salt", ks.salt[:], false)
	if !iv_ok || !ct_ok || !mac_ok || !ok || ks.salt_len == 0 {
		return {}, .Invalid_Format
	}
	ks.dklen, ok = field_uint(kp, "dklen")
	if !ok || ks.dklen < 32 {
		return {}, .Invalid_Params
	}
	kdf, kdf_ok := field_string(obj, "kdf")
	if !kdf_ok {
		return {}, .Unsupported_Kdf
	}
	switch kdf {
	case "scrypt":
		ks.kdf = .Scrypt
		ks.n, ok = field_uint(kp, "n")
		if !ok { return {}, .Invalid_Params }
		ks.r, ok = field_uint(kp, "r")
		if !ok { return {}, .Invalid_Params }
		ks.p, ok = field_uint(kp, "p")
		if !ok { return {}, .Invalid_Params }
	case "pbkdf2":
		ks.kdf = .Pbkdf2
		prf, prf_ok := field_string(kp, "prf")
		ks.c, ok = field_uint(kp, "c")
		if !prf_ok || prf != "hmac-sha256" { return {}, .Unsupported_Kdf }
		if !ok || ks.c == 0 || ks.c > 10000000 { return {}, .Invalid_Params }
	case:
		return {}, .Unsupported_Kdf
	}
	return ks, .None
}
