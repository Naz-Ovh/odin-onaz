package types

import "base:intrinsics"
import "core:encoding/endian"
import "core:simd"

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

// hex_pair_table maps a byte to its two lowercase hex digits (little-endian).
@(private, rodata)
hex_pair_table := [256]u16{
	0x3030, 0x3130, 0x3230, 0x3330, 0x3430, 0x3530, 0x3630, 0x3730,
	0x3830, 0x3930, 0x6130, 0x6230, 0x6330, 0x6430, 0x6530, 0x6630,
	0x3031, 0x3131, 0x3231, 0x3331, 0x3431, 0x3531, 0x3631, 0x3731,
	0x3831, 0x3931, 0x6131, 0x6231, 0x6331, 0x6431, 0x6531, 0x6631,
	0x3032, 0x3132, 0x3232, 0x3332, 0x3432, 0x3532, 0x3632, 0x3732,
	0x3832, 0x3932, 0x6132, 0x6232, 0x6332, 0x6432, 0x6532, 0x6632,
	0x3033, 0x3133, 0x3233, 0x3333, 0x3433, 0x3533, 0x3633, 0x3733,
	0x3833, 0x3933, 0x6133, 0x6233, 0x6333, 0x6433, 0x6533, 0x6633,
	0x3034, 0x3134, 0x3234, 0x3334, 0x3434, 0x3534, 0x3634, 0x3734,
	0x3834, 0x3934, 0x6134, 0x6234, 0x6334, 0x6434, 0x6534, 0x6634,
	0x3035, 0x3135, 0x3235, 0x3335, 0x3435, 0x3535, 0x3635, 0x3735,
	0x3835, 0x3935, 0x6135, 0x6235, 0x6335, 0x6435, 0x6535, 0x6635,
	0x3036, 0x3136, 0x3236, 0x3336, 0x3436, 0x3536, 0x3636, 0x3736,
	0x3836, 0x3936, 0x6136, 0x6236, 0x6336, 0x6436, 0x6536, 0x6636,
	0x3037, 0x3137, 0x3237, 0x3337, 0x3437, 0x3537, 0x3637, 0x3737,
	0x3837, 0x3937, 0x6137, 0x6237, 0x6337, 0x6437, 0x6537, 0x6637,
	0x3038, 0x3138, 0x3238, 0x3338, 0x3438, 0x3538, 0x3638, 0x3738,
	0x3838, 0x3938, 0x6138, 0x6238, 0x6338, 0x6438, 0x6538, 0x6638,
	0x3039, 0x3139, 0x3239, 0x3339, 0x3439, 0x3539, 0x3639, 0x3739,
	0x3839, 0x3939, 0x6139, 0x6239, 0x6339, 0x6439, 0x6539, 0x6639,
	0x3061, 0x3161, 0x3261, 0x3361, 0x3461, 0x3561, 0x3661, 0x3761,
	0x3861, 0x3961, 0x6161, 0x6261, 0x6361, 0x6461, 0x6561, 0x6661,
	0x3062, 0x3162, 0x3262, 0x3362, 0x3462, 0x3562, 0x3662, 0x3762,
	0x3862, 0x3962, 0x6162, 0x6262, 0x6362, 0x6462, 0x6562, 0x6662,
	0x3063, 0x3163, 0x3263, 0x3363, 0x3463, 0x3563, 0x3663, 0x3763,
	0x3863, 0x3963, 0x6163, 0x6263, 0x6363, 0x6463, 0x6563, 0x6663,
	0x3064, 0x3164, 0x3264, 0x3364, 0x3464, 0x3564, 0x3664, 0x3764,
	0x3864, 0x3964, 0x6164, 0x6264, 0x6364, 0x6464, 0x6564, 0x6664,
	0x3065, 0x3165, 0x3265, 0x3365, 0x3465, 0x3565, 0x3665, 0x3765,
	0x3865, 0x3965, 0x6165, 0x6265, 0x6365, 0x6465, 0x6565, 0x6665,
	0x3066, 0x3166, 0x3266, 0x3366, 0x3466, 0x3566, 0x3666, 0x3766,
	0x3866, 0x3966, 0x6166, 0x6266, 0x6366, 0x6466, 0x6566, 0x6666,
}

// hex_decode_table maps an ASCII byte to its nibble; 0x80 marks a non-hex byte,
// 0x10 a lowercase letter and 0x20 an uppercase letter.
@(private, rodata)
hex_decode_table := [256]u8{
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x2a, 0x2b, 0x2c, 0x2d, 0x2e, 0x2f, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
	0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80,
}

// HEX_SIMD_MIN_BYTES is the smallest binary length that uses the SIMD hex
// paths, so 20-byte addresses and 32-byte hashes do; shorter values stay scalar.
@(private)
HEX_SIMD_MIN_BYTES :: 16

@(private)
Hex_Vec8 :: #simd[8]u8

when simd.HAS_HARDWARE_SIMD {
	@(private)
	hex_nibble_chars16 :: #force_inline proc "contextless" (n: simd.u8x16) -> simd.u8x16 {
		V :: simd.u8x16
		letter := simd.select(simd.lanes_ge(n, V(10)), V(39), V(0))
		return simd.add(simd.add(n, V('0')), letter)
	}

	@(private)
	hex_chars16_valid :: #force_inline proc "contextless" (v: simd.u8x16) -> bool {
		V :: simd.u8x16
		digit := simd.lanes_ge(v, V('0')) & simd.lanes_le(v, V('9'))
		lower := simd.lanes_ge(v, V('a')) & simd.lanes_le(v, V('f'))
		upper := simd.lanes_ge(v, V('A')) & simd.lanes_le(v, V('F'))
		valid := digit | lower | upper
		return u16(transmute(u16)intrinsics.simd_extract_msbs(valid)) == 0xFFFF
	}

	@(private)
	hex_decode16 :: #force_inline proc "contextless" (v: simd.u8x16) -> Hex_Vec8 {
		V :: simd.u8x16
		low := v & V(0x0F)
		add9 := simd.select(simd.lanes_gt(v, V('9')), V(9), V(0))
		nib := simd.add(low, add9)
		ev, od := simd.deinterleave(nib, 2)
		return simd.shl(ev, Hex_Vec8(4)) | od
	}
}

// hex_encode_buf writes src as lowercase hex into dst (no allocation).
// dst must hold at least 2*len(src) bytes. From HEX_SIMD_MIN_BYTES on,
// 16 bytes are expanded at once; shorter inputs use the scalar pair table.
// #no_bounds_check proof: dst length is checked >= 2*len(src) before any
// write; SIMD loads need i+16 <= len(src) and store 32 bytes at 2*i, so
// 2*i+32 <= 2*len(src) <= len(dst); scalar indices stay in src/dst.
@(require_results)
hex_encode_buf :: proc(src: []u8, dst: []u8) -> (n: int, err: Error) #no_bounds_check {
	if len(dst) < 2 * len(src) {
		return 0, .Buffer_Too_Small
	}
	when simd.HAS_HARDWARE_SIMD {
		i := 0
		if len(src) >= HEX_SIMD_MIN_BYTES {
			V16 :: simd.u8x16
			src_base := uintptr(raw_data(src))
			dst_base := uintptr(raw_data(dst))
			for i + 16 <= len(src) {
				v := intrinsics.unaligned_load((^V16)(src_base + uintptr(i)))
				hi := simd.shr(v, V16(4))
				lo := v & V16(0x0F)
				out := simd.interleave(hex_nibble_chars16(hi), hex_nibble_chars16(lo))
				intrinsics.unaligned_store((^simd.u8x32)(dst_base + uintptr(2 * i)), out)
				i += 16
			}
		}
		for ; i < len(src); i += 1 {
			endian.unchecked_put_u16le(dst[2 * i:], hex_pair_table[src[i]])
		}
	} else {
		for b, i in src {
			endian.unchecked_put_u16le(dst[2 * i:], hex_pair_table[b])
		}
	}
	return 2 * len(src), .None
}

// hex_decode_buf decodes even-length hex src into dst, which must be
// exactly len(src)/2 bytes (no allocation, no 0x prefix handling). From
// HEX_SIMD_MIN_BYTES on, 16 chars (8 bytes) are checked and decoded at once, falling back to
// the scalar path from the same position on any invalid byte so partial
// writes and the .Invalid_Hex result stay identical.
// #no_bounds_check proof: len(src) == 2*len(dst) is validated first;
// SIMD chunk loads need i+8 <= len(dst) (16 source chars) and store 8
// bytes at dst offset i; scalar accesses stay within 2*i..2*i+1 and i.
@(require_results)
hex_decode_buf :: proc(src: string, dst: []u8) -> (n: int, err: Error) #no_bounds_check {
	if len(src) % 2 != 0 {
		return 0, .Invalid_Length
	}
	if len(dst) != len(src) / 2 {
		return 0, .Invalid_Length
	}
	when simd.HAS_HARDWARE_SIMD {
		i := 0
		if len(dst) >= HEX_SIMD_MIN_BYTES {
			V16 :: simd.u8x16
			src_base := uintptr(raw_data(transmute([]u8)src))
			dst_base := uintptr(raw_data(dst))
			for i + 8 <= len(dst) {
				v := intrinsics.unaligned_load((^V16)(src_base + uintptr(2 * i)))
				if !hex_chars16_valid(v) {
					break
				}
				intrinsics.unaligned_store((^Hex_Vec8)(dst_base + uintptr(i)), hex_decode16(v))
				i += 8
			}
		}
		for ; i < len(dst); i += 1 {
			hi := hex_decode_table[src[2 * i]]
			lo := hex_decode_table[src[2 * i + 1]]
			both := hi | lo
			if both & 0x80 != 0 {
				return 0, .Invalid_Hex
			}
			dst[i] = ((hi & 0x0F) << 4) | (lo & 0x0F)
		}
	} else {
		for i in 0 ..< len(dst) {
			hi := hex_decode_table[src[2 * i]]
			lo := hex_decode_table[src[2 * i + 1]]
			both := hi | lo
			if both & 0x80 != 0 {
				return 0, .Invalid_Hex
			}
			dst[i] = ((hi & 0x0F) << 4) | (lo & 0x0F)
		}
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
