// Core Solana primitive types and Base58 conversions.
//
// Pubkey, Signature and Hash are distinct fixed-size arrays so they cannot
// be mixed accidentally. The zero value of each type is valid bytes (all
// zeroes). All fallible or allocating procedures are marked require_results.
package solana_core

import "core:strings"
import "onaz:encoding/base58"

// Error is the single error type of this package. None is the zero value.
Error :: enum {
	None,
	Invalid_Base58,
	Invalid_Length,
	Invalid_Pubkey,
	Invalid_Signature,
	Invalid_Shortvec,
	Invalid_Instruction,
	Invalid_Message,
	Invalid_Transaction,
	Unsupported_Version,
	Trailing_Bytes,
	Account_Index_Overflow,
	Lookup_Index_Overflow,
	Max_Seed_Length_Exceeded,
	Invalid_Seeds,
	Invalid_Keypair,
	Invalid_Json,
	Invalid_Seed_Length,
	Invalid_Account,
	Mnemonic_Failed,
	Derivation_Failed,
	Missing_Signer,
	Crypto_Failed,
	Buffer_Too_Small,
	Alloc_Failed,
}

// Byte sizes and protocol limits.
PUBKEY_BYTES :: 32
SIGNATURE_BYTES :: 64
HASH_BYTES :: 32
MAX_SEEDS :: 16
MAX_SEED_LEN :: 32
MAX_ACCOUNT_KEYS :: 256
MESSAGE_VERSION_PREFIX :: u8(0x80)

// Longest Base58 encoding of a 32-byte key or a 64-byte signature.
PUBKEY_BASE58_MAX :: 44
SIGNATURE_BASE58_MAX :: 88

// Pubkey is a 32-byte Solana account address.
Pubkey :: distinct [32]u8

// Signature is a 64-byte Ed25519 signature.
Signature :: distinct [64]u8

// Hash is a 32-byte hash, used as the transaction recent blockhash.
Hash :: distinct [32]u8

// Program and sysvar identifiers.
SYSTEM_PROGRAM_ID :: Pubkey{}
COMPUTE_BUDGET_PROGRAM_ID :: Pubkey{
	3, 6, 70, 111, 229, 33, 23, 50, 255, 236, 173, 186, 114, 195, 155, 231,
	188, 140, 229, 187, 197, 247, 18, 107, 44, 67, 155, 58, 64, 0, 0, 0,
}
MEMO_PROGRAM_ID :: Pubkey{
	5, 74, 83, 90, 153, 41, 33, 6, 77, 36, 232, 113, 96, 218, 56, 124,
	124, 53, 181, 221, 188, 146, 187, 129, 228, 31, 168, 64, 65, 5, 68, 141,
}
SPL_TOKEN_PROGRAM_ID :: Pubkey{
	6, 221, 246, 225, 215, 101, 161, 147, 217, 203, 225, 70, 206, 235, 121, 172,
	28, 180, 133, 237, 95, 91, 55, 145, 58, 140, 245, 133, 126, 255, 0, 169,
}
ASSOCIATED_TOKEN_PROGRAM_ID :: Pubkey{
	140, 151, 37, 143, 78, 36, 137, 241, 187, 61, 16, 41, 20, 142, 13, 131,
	11, 90, 19, 153, 218, 255, 16, 132, 4, 142, 123, 216, 219, 233, 248, 89,
}
RECENT_BLOCKHASHES_SYSVAR_ID :: Pubkey{
	6, 167, 213, 23, 25, 44, 86, 142, 224, 138, 132, 95, 115, 210, 151, 136,
	207, 3, 92, 49, 69, 178, 26, 179, 68, 216, 6, 46, 169, 64, 0, 0,
}

@(private = "package")
alloc_string_copy :: proc(s: string, allocator := context.allocator) -> string {
	return strings.clone(s, allocator)
}

@(private = "package", require_results)
pubkey_less :: proc(a, b: Pubkey) -> bool {
	aa := ([32]u8)(a)
	bb := ([32]u8)(b)
	for i in 0 ..< 32 {
		if aa[i] != bb[i] {
			return aa[i] < bb[i]
		}
	}
	return false
}

@(private = "package", require_results)
fixed_base58_decode :: proc(s: string, dst: []u8, max_len: int) -> Error {
	if len(s) > max_len {
		return .Invalid_Length
	}
	n, err := base58.decode_into(dst, s)
	if err == .Invalid_Character {
		return .Invalid_Base58
	}
	if err == .Alloc_Failed {
		return .Alloc_Failed
	}
	if err != .None {
		return .Invalid_Length
	}
	if n != len(dst) {
		return .Invalid_Length
	}
	return .None
}

// pubkey_from_base58 parses a Base58 Solana public key. Inputs longer than
// 44 characters or decoding to anything other than 32 bytes are rejected.
@(require_results)
pubkey_from_base58 :: proc(s: string) -> (Pubkey, Error) {
	raw: [PUBKEY_BYTES]u8
	if err := fixed_base58_decode(s, raw[:], PUBKEY_BASE58_MAX); err != .None {
		return {}, err
	}
	return Pubkey(raw), .None
}

// pubkey_to_string_buf writes the Base58 form of p into buf without
// allocating. buf must have room for the longest Base58 pubkey (44 bytes).
pubkey_to_string_buf :: proc(p: Pubkey, buf: ^[PUBKEY_BASE58_MAX]u8) -> string {
	if buf == nil {
		return ""
	}
	raw := ([PUBKEY_BYTES]u8)(p)
	n, err := base58.encode_into(buf[:], raw[:])
	if err != .None {
		return ""
	}
	return string(buf[:n])
}

// pubkey_to_base58_buf is the descriptive alias of pubkey_to_string_buf.
pubkey_to_base58_buf :: proc(p: Pubkey, buf: ^[PUBKEY_BASE58_MAX]u8) -> string {
	return pubkey_to_string_buf(p, buf)
}

// pubkey_to_base58 returns the Base58 form of p as a newly allocated string
// owned by the caller (release with delete). Returns "" on allocation failure.
@(require_results)
pubkey_to_base58 :: proc(p: Pubkey, allocator := context.allocator) -> string {
	buf: [PUBKEY_BASE58_MAX]u8
	s := pubkey_to_string_buf(p, &buf)
	return alloc_string_copy(s, allocator)
}

// signature_from_base58 parses a Base58 Ed25519 signature.
@(require_results)
signature_from_base58 :: proc(s: string) -> (Signature, Error) {
	raw: [SIGNATURE_BYTES]u8
	if err := fixed_base58_decode(s, raw[:], SIGNATURE_BASE58_MAX); err != .None {
		return {}, err
	}
	return Signature(raw), .None
}

// signature_to_string_buf writes the Base58 form of sig into buf without
// allocating. buf must have room for 88 bytes.
signature_to_string_buf :: proc(sig: Signature, buf: ^[SIGNATURE_BASE58_MAX]u8) -> string {
	if buf == nil {
		return ""
	}
	raw := ([SIGNATURE_BYTES]u8)(sig)
	n, err := base58.encode_into(buf[:], raw[:])
	if err != .None {
		return ""
	}
	return string(buf[:n])
}

// signature_to_base58_buf is the descriptive alias of signature_to_string_buf.
signature_to_base58_buf :: proc(sig: Signature, buf: ^[SIGNATURE_BASE58_MAX]u8) -> string {
	return signature_to_string_buf(sig, buf)
}

// signature_to_base58 returns the Base58 form of sig as a newly allocated
// string owned by the caller (release with delete).
@(require_results)
signature_to_base58 :: proc(sig: Signature, allocator := context.allocator) -> string {
	buf: [SIGNATURE_BASE58_MAX]u8
	s := signature_to_string_buf(sig, &buf)
	return alloc_string_copy(s, allocator)
}

// hash_from_base58 parses a Base58 32-byte hash (for example a blockhash).
@(require_results)
hash_from_base58 :: proc(s: string) -> (Hash, Error) {
	raw: [HASH_BYTES]u8
	if err := fixed_base58_decode(s, raw[:], PUBKEY_BASE58_MAX); err != .None {
		return {}, err
	}
	return Hash(raw), .None
}

// hash_to_string_buf writes the Base58 form of h into buf without allocating.
hash_to_string_buf :: proc(h: Hash, buf: ^[PUBKEY_BASE58_MAX]u8) -> string {
	if buf == nil {
		return ""
	}
	raw := ([HASH_BYTES]u8)(h)
	n, err := base58.encode_into(buf[:], raw[:])
	if err != .None {
		return ""
	}
	return string(buf[:n])
}

// hash_to_base58 returns the Base58 form of h as a newly allocated string.
@(require_results)
hash_to_base58 :: proc(h: Hash, allocator := context.allocator) -> string {
	buf: [PUBKEY_BASE58_MAX]u8
	s := hash_to_string_buf(h, &buf)
	return alloc_string_copy(s, allocator)
}
