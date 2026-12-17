package types

// Error is the single error type for this package. Procs return it
// alongside a zero value on failure (see @(require_results) call sites).
Error :: enum {
	None,
	Invalid_Hex,
	Invalid_Length,
	Invalid_Checksum,
	Invalid_Decimal,
	Overflow,
	Underflow,
	Divide_By_Zero,
	Invalid_Signature,
	High_S,
	Invalid_V,
	Buffer_Too_Small,
}

// U256 is a 256-bit unsigned integer in little-endian limb order:
// limbs[0] is least significant, limbs[3] is most significant.
// The zero value U256{} is 0.
U256 :: struct {
	limbs: [4]u64,
}

// I256 is a 256-bit signed integer in two's complement, stored as
// little-endian limbs like U256. The zero value I256{} is 0.
I256 :: struct {
	limbs: [4]u64,
}

// Address is a 20-byte Ethereum account or contract address.
Address :: [20]u8

// Hash is a 32-byte hash (keccak256 output, transaction hash, etc.).
Hash :: [32]u8

// Bloom is a 256-byte Ethereum bloom filter (2048 bits).
Bloom :: [256]u8

// Signature is a canonical ECDSA signature on secp256k1.
// y_parity is always 0 or 1; r and s are 32-byte big-endian scalars
// when serialised (see signature_to_bytes65).
Signature :: struct {
	r:        U256,
	s:        U256,
	y_parity: u8,
}

// Unit decimals for parse_units / format_units. Custom ERC-20
// decimals (for example 6 or 8) are passed as plain u8 values up to 77.
Unit :: enum u8 {
	Wei    = 0,
	Kwei   = 3,
	Mwei   = 6,
	Gwei   = 9,
	Szabo  = 12,
	Finney = 15,
	Ether  = 18,
}

HEX_DIGITS_LOWER :: "0123456789abcdef"
HEX_DIGITS_UPPER :: "0123456789ABCDEF"

// hex_nibble converts one ASCII hex digit to its 0..15 value.
hex_nibble :: proc "contextless" (c: u8) -> (nibble: u8, ok: bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10, true
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10, true
	}
	return 0, false
}

// hex_is_alpha reports whether c is an ASCII hex letter (a-f or A-F).
hex_is_alpha :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

// hex_encode_buf writes src as lowercase hex into dst (no allocation).
// dst must hold at least 2*len(src) bytes.
@(require_results)
hex_encode_buf :: proc(src: []u8, dst: []u8) -> (n: int, err: Error) {
	if len(dst) < 2 * len(src) {
		return 0, .Buffer_Too_Small
	}
	digits := HEX_DIGITS_LOWER
	for i in 0 ..< len(src) {
		dst[2 * i] = digits[src[i] >> 4]
		dst[2 * i + 1] = digits[src[i] & 0x0F]
	}
	return 2 * len(src), .None
}

// hex_decode_buf decodes even-length hex src into dst, which must be
// exactly len(src)/2 bytes (no allocation, no 0x prefix handling).
@(require_results)
hex_decode_buf :: proc(src: string, dst: []u8) -> (n: int, err: Error) {
	if len(src) % 2 != 0 {
		return 0, .Invalid_Length
	}
	if len(dst) != len(src) / 2 {
		return 0, .Invalid_Length
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_nibble(src[2 * i])
		lo, ok_lo := hex_nibble(src[2 * i + 1])
		if !ok_hi || !ok_lo {
			return 0, .Invalid_Hex
		}
		dst[i] = (hi << 4) | lo
	}
	return len(dst), .None
}

// strip_hex_prefix removes an optional 0x/0X prefix from s.
strip_hex_prefix :: proc "contextless" (s: string) -> string {
	if len(s) >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') {
		return s[2:]
	}
	return s
}
