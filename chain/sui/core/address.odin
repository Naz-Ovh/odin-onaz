package sui_core

import "core:crypto/blake2b"

// Sui addresses are 32 bytes. The canonical text form is "0x" followed by
// 64 lowercase hex digits; parsing accepts the short form (1..64 digits,
// left-padded with zeroes) and an optional 0x/0X prefix, matching
// @mysten/sui `normalizeSuiAddress` / `bcs.Address`. The 32-byte BCS encoding
// is raw with no length prefix (SuiAddress is [u8; 32]).
Address :: distinct [32]u8

ADDRESS_ZERO :: Address{}

HEX_DIGITS_LOWER :: "0123456789abcdef"

@(private = "package", require_results)
hex_nibble :: proc "contextless" (c: u8) -> (value: u8, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	case:
		return 0, false
	}
}

@(private = "package", require_results)
strip_hex_prefix :: proc "contextless" (s: string) -> string {
	if len(s) >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') {
		return s[2:]
	}
	return s
}

// address_bytes returns the raw 32 bytes of addr.
address_bytes :: proc(addr: Address) -> [32]u8 {
	raw := ([32]u8)(addr)
	return raw
}

// address_from_bytes wraps 32 raw bytes as an Address.
address_from_bytes :: proc(bytes: [32]u8) -> Address {
	out := (Address)(bytes)
	return out
}

// address_from_hex parses a Sui address with an optional 0x/0X prefix.
// Short forms of 1..64 hex digits are left-padded with zeroes; "0x" alone is
// the zero address. Empty input and forms longer than 64 hex digits yield
// .Invalid_Address_Length; non-hex characters yield .Invalid_Hex.
@(require_results)
address_from_hex :: proc(s: string) -> (Address, Error) {
	if len(s) == 0 {
		return {}, .Invalid_Address_Length
	}
	digits := strip_hex_prefix(s)
	if len(digits) > 64 {
		return {}, .Invalid_Address_Length
	}
	out: [32]u8
	// Right-align and walk backwards so an odd digit count fills the low
	// nibble of the leftmost byte, exactly like normalizeSuiAddress.
	byte_index := 31
	i := len(digits) - 1
	for i >= 1 {
		lo, ok_lo := hex_nibble(digits[i])
		hi, ok_hi := hex_nibble(digits[i - 1])
		if !ok_lo || !ok_hi {
			return {}, .Invalid_Hex
		}
		out[byte_index] = (hi << 4) | lo
		byte_index -= 1
		i -= 2
	}
	if i == 0 {
		lo, ok := hex_nibble(digits[0])
		if !ok {
			return {}, .Invalid_Hex
		}
		out[byte_index] = lo
	}
	return address_from_bytes(out), .None
}

// address_to_hex_buf writes "0x" plus 64 lowercase hex digits (66 bytes)
// into buf and returns the view. It never allocates.
address_to_hex_buf :: proc(addr: Address, buf: ^[66]u8) -> string {
	raw := address_bytes(addr)
	digits := HEX_DIGITS_LOWER
	buf[0] = '0'
	buf[1] = 'x'
	for i in 0 ..< 32 {
		buf[2 + 2 * i] = digits[raw[i] >> 4]
		buf[2 + 2 * i + 1] = digits[raw[i] & 0x0F]
	}
	return string(buf[:])
}

// address_to_hex formats addr as "0x" plus 64 lowercase hex digits. The
// returned string is caller-owned; free it with delete(s, allocator).
@(require_results)
address_to_hex :: proc(addr: Address, allocator := context.allocator) -> string {
	buf: [66]u8
	s := address_to_hex_buf(addr, &buf)
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return ""
	}
	copy(out, transmute([]u8)s)
	return string(out)
}

@(private = "package", require_results)
blake2b_256_two :: proc(prefix: []u8, body: []u8) -> [32]u8 {
	ctx: blake2b.Context
	blake2b.init(&ctx, 32)
	if len(prefix) > 0 {
		blake2b.update(&ctx, prefix)
	}
	if len(body) > 0 {
		blake2b.update(&ctx, body)
	}
	digest: [32]u8
	blake2b.final(&ctx, digest[:])
	return digest
}

// address_from_pubkey derives the Sui address of an Ed25519 public key:
// BLAKE2b-256(0x00 flag || public key), as in sui-types `impl From<&T>
// for SuiAddress` (crates/sui-types/src/base_types.rs) and @mysten/sui.
address_from_pubkey :: proc(pubkey: [32]u8) -> Address {
	pk := pubkey
	flag: [1]u8 = {ED25519_FLAG}
	digest := blake2b_256_two(flag[:], pk[:])
	return address_from_bytes(digest)
}
