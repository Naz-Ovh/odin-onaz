// The 78-byte BIP-32 serialization and its Base58Check string form
// (mainnet xprv/xpub).
package bip32

import secp "onaz:crypto/secp256k1"
import base58 "onaz:encoding/base58"

import "core:mem"

// serialize writes the 78-byte payload: version (4) || depth (1) ||
// parent fingerprint (4) || child number (4, big-endian) || chain code
// (32) || key data (33). No checksum is included; to_string adds it.
@(require_results)
serialize :: proc(key: Extended_Key) -> [78]u8 {
	out: [78]u8
	version := VERSION_PUBLIC
	if key.is_private {
		version = VERSION_PRIVATE
	}
	copy(out[0:4], version[:])
	out[4] = key.depth
	for i in 0 ..< 4 {
		out[5 + i] = key.parent_fingerprint[i]
	}
	out[9] = u8(key.child_number >> 24)
	out[10] = u8(key.child_number >> 16)
	out[11] = u8(key.child_number >> 8)
	out[12] = u8(key.child_number)
	for i in 0 ..< 32 {
		out[13 + i] = key.chain_code[i]
	}
	for i in 0 ..< 33 {
		out[45 + i] = key.key[i]
	}
	return out
}

// deserialize parses a 78-byte payload. It rejects (BIP-32 test vector 5):
// unknown version bytes, a version/key-data mismatch (private version
// without a 0x00 prefix, public version without a 0x02/0x03 prefix), a
// zero or out-of-range private key, an invalid public key point, and a
// depth of zero with a non-zero parent fingerprint or child number.
// A nil context is .Crypto_Failed because public keys must be verified.
@(require_results)
deserialize :: proc(ctx: ^secp.Context, data: [78]u8) -> (Extended_Key, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	payload := data
	defer mem.zero_explicit(raw_data(&payload), size_of(payload))
	version: [4]u8
	copy(version[:], payload[0:4])
	is_private := false
	if version == VERSION_PRIVATE {
		is_private = true
	} else if version == VERSION_PUBLIC {
		is_private = false
	} else {
		return {}, .Invalid_Serialization
	}
	depth := payload[4]
	fp: [4]u8
	copy(fp[:], payload[5:9])
	child := (u32(payload[9]) << 24) | (u32(payload[10]) << 16) | (u32(payload[11]) << 8) | u32(payload[12])
	if depth == 0 && (fp != [4]u8{} || child != 0) {
		return {}, .Invalid_Serialization
	}
	key_data: [33]u8
	defer mem.zero_explicit(raw_data(&key_data), size_of(key_data))
	copy(key_data[:], payload[45:78])
	if is_private {
		if key_data[0] != 0x00 {
			return {}, .Invalid_Serialization
		}
		secret: secp.Secret_Key
		copy(secret[:], key_data[1:33])
		valid := secp.secret_key_verify(ctx, secret)
		mem.zero_explicit(raw_data(&secret), size_of(secret))
		if !valid {
			return {}, .Invalid_Key
		}
	} else {
		if key_data[0] != 0x02 && key_data[0] != 0x03 {
			return {}, .Invalid_Serialization
		}
		if !secp.public_key_verify(ctx, key_data[:]) {
			return {}, .Invalid_Key
		}
	}
	out: Extended_Key
	out.key = key_data
	copy(out.chain_code[:], payload[13:45])
	out.depth = depth
	out.parent_fingerprint = fp
	out.child_number = child
	out.is_private = is_private
	return out, .None
}

// to_string_buf writes the Base58Check form of key (xprv/xpub) into dst
// and returns the number of characters written.
@(require_results)
to_string_buf :: proc(dst: []u8, key: Extended_Key) -> (n: int, err: Error) {
	payload := serialize(key)
	defer mem.zero_explicit(raw_data(&payload), size_of(payload))
	n2, berr := base58.check_encode_into(dst, payload[:])
	if berr == .Alloc_Failed || berr == .Buffer_Too_Small {
		return 0, .Buffer_Too_Small
	}
	if berr != .None {
		return 0, .Crypto_Failed
	}
	return n2, .None
}

// to_string returns the Base58Check form of key (xprv/xpub) as a newly
// allocated string owned by the caller (free with delete). It returns ""
// on allocation failure. For a private key the string contains the secret
// in Base58Check form: treat it as secret material.
@(require_results)
to_string :: proc(key: Extended_Key, allocator := context.allocator) -> string {
	buf := make([]u8, 112, allocator)
	if len(buf) == 0 {
		return ""
	}
	n, err := to_string_buf(buf, key)
	if err != .None {
		delete(buf, allocator)
		return ""
	}
	return string(buf[:n])
}

// from_string parses an xprv/xpub string: Base58Check decoding first
// (a bad checksum is .Invalid_Checksum), then deserialize validation (see
// BIP-32 test vector 5). Uses no persistent allocation.
@(require_results)
from_string :: proc(ctx: ^secp.Context, s: string) -> (Extended_Key, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	payload: [78]u8
	defer mem.zero_explicit(raw_data(&payload), size_of(payload))
	n, err := base58.check_decode_into(payload[:], s)
	if err == .Invalid_Checksum {
		return {}, .Invalid_Checksum
	}
	if err == .Alloc_Failed {
		return {}, .Crypto_Failed
	}
	if err != .None {
		return {}, .Invalid_Serialization
	}
	if n != SERIALIZED_LEN {
		return {}, .Invalid_Serialization
	}
	return deserialize(ctx, payload)
}
