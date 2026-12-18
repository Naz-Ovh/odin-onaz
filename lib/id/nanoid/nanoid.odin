// Pure-Odin NanoID core: unbiased alphabet mapping with zero heap allocations.
package nanoid

import "base:intrinsics"
import "core:simd"

DEFAULT_ALPHABET :: "_-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
DEFAULT_LEN :: 21
MIN_ALPHABET_LEN :: 2
MAX_ALPHABET_LEN :: 256

Error :: enum u8 {
	None,
	Invalid_Length,
	Invalid_Alphabet,
	Buffer_Too_Small,
	Insufficient_Entropy,
	Out_Of_Memory,
}

Alphabet :: struct {
	chars:   [256]u8,
	len:     u16,
	mask:    u8,
	is_pow2: bool,
}

@(private, rodata)
DEFAULT_LUT := [256]bool{
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, true, false, false,
	true, true, true, true, true, true, true, true, true, true, false, false, false, false, false, false,
	false, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true,
	true, true, true, true, true, true, true, true, true, true, true, false, false, false, false, true,
	false, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true,
	true, true, true, true, true, true, true, true, true, true, true, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
	false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false,
}

// alphabet_mask returns the bitmask covering indices 0 ..< alpha_len.
@(private, require_results)
alphabet_mask :: proc(alpha_len: int) -> u8 {
	if alpha_len >= MAX_ALPHABET_LEN {
		return 0xff
	}
	bits := 0
	v := alpha_len - 1
	for v > 0 {
		bits += 1
		v >>= 1
	}
	return u8((1 << uint(bits)) - 1)
}

// alphabet_init validates chars and precomputes the mask and power-of-two flag.
@(require_results)
alphabet_init :: proc(chars: string) -> (Alphabet, Error) {
	n := len(chars)
	if n < MIN_ALPHABET_LEN || n > MAX_ALPHABET_LEN {
		return {}, .Invalid_Alphabet
	}
	alpha: Alphabet
	for i in 0 ..< n {
		alpha.chars[i] = chars[i]
	}
	alpha.len = u16(n)
	alpha.mask = alphabet_mask(n)
	alpha.is_pow2 = (n & (n - 1)) == 0
	return alpha, .None
}

// recommended_step returns entropy bytes with headroom to fill out_len chars.
@(require_results)
recommended_step :: proc(alpha_len: int, out_len: int) -> int {
	if alpha_len < MIN_ALPHABET_LEN || alpha_len > MAX_ALPHABET_LEN || out_len <= 0 {
		return 0
	}
	if (alpha_len & (alpha_len - 1)) == 0 {
		return out_len
	}
	mask_val := i64(alphabet_mask(alpha_len))
	n := i64(out_len)
	a := i64(alpha_len)
	step := (n * (mask_val + 1) * 3 + a * 2 - 1) / (a * 2)
	if step < n {
		return out_len
	}
	return int(step)
}

@(private, rodata)
COMPACT8_POS := [256][8]u8{
	{0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {2, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 2, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 0x80, 0x80, 0x80, 0x80, 0x80},
	{3, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 3, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 0x80, 0x80, 0x80, 0x80, 0x80}, {2, 3, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 2, 3, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 0x80, 0x80, 0x80, 0x80},
	{4, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 4, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 4, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 4, 0x80, 0x80, 0x80, 0x80, 0x80}, {2, 4, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 4, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 2, 4, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 4, 0x80, 0x80, 0x80, 0x80},
	{3, 4, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 4, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 3, 4, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 4, 0x80, 0x80, 0x80, 0x80}, {2, 3, 4, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 4, 0x80, 0x80, 0x80, 0x80}, {1, 2, 3, 4, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 4, 0x80, 0x80, 0x80},
	{5, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 5, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 5, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {2, 5, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 2, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 5, 0x80, 0x80, 0x80, 0x80},
	{3, 5, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 3, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 5, 0x80, 0x80, 0x80, 0x80}, {2, 3, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 5, 0x80, 0x80, 0x80, 0x80}, {1, 2, 3, 5, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 5, 0x80, 0x80, 0x80},
	{4, 5, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 4, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 4, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 4, 5, 0x80, 0x80, 0x80, 0x80}, {2, 4, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 4, 5, 0x80, 0x80, 0x80, 0x80}, {1, 2, 4, 5, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 4, 5, 0x80, 0x80, 0x80},
	{3, 4, 5, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 4, 5, 0x80, 0x80, 0x80, 0x80}, {1, 3, 4, 5, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 4, 5, 0x80, 0x80, 0x80}, {2, 3, 4, 5, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 4, 5, 0x80, 0x80, 0x80}, {1, 2, 3, 4, 5, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 4, 5, 0x80, 0x80},
	{6, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 6, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 6, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {2, 6, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 2, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 6, 0x80, 0x80, 0x80, 0x80},
	{3, 6, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 3, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 6, 0x80, 0x80, 0x80, 0x80}, {2, 3, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 6, 0x80, 0x80, 0x80, 0x80}, {1, 2, 3, 6, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 6, 0x80, 0x80, 0x80},
	{4, 6, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 4, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 4, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 4, 6, 0x80, 0x80, 0x80, 0x80}, {2, 4, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 4, 6, 0x80, 0x80, 0x80, 0x80}, {1, 2, 4, 6, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 4, 6, 0x80, 0x80, 0x80},
	{3, 4, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 4, 6, 0x80, 0x80, 0x80, 0x80}, {1, 3, 4, 6, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 4, 6, 0x80, 0x80, 0x80}, {2, 3, 4, 6, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 4, 6, 0x80, 0x80, 0x80}, {1, 2, 3, 4, 6, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 4, 6, 0x80, 0x80},
	{5, 6, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 5, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 5, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 5, 6, 0x80, 0x80, 0x80, 0x80}, {2, 5, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 5, 6, 0x80, 0x80, 0x80, 0x80}, {1, 2, 5, 6, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 5, 6, 0x80, 0x80, 0x80},
	{3, 5, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 5, 6, 0x80, 0x80, 0x80, 0x80}, {1, 3, 5, 6, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 5, 6, 0x80, 0x80, 0x80}, {2, 3, 5, 6, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 5, 6, 0x80, 0x80, 0x80}, {1, 2, 3, 5, 6, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 5, 6, 0x80, 0x80},
	{4, 5, 6, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 4, 5, 6, 0x80, 0x80, 0x80, 0x80}, {1, 4, 5, 6, 0x80, 0x80, 0x80, 0x80}, {0, 1, 4, 5, 6, 0x80, 0x80, 0x80}, {2, 4, 5, 6, 0x80, 0x80, 0x80, 0x80}, {0, 2, 4, 5, 6, 0x80, 0x80, 0x80}, {1, 2, 4, 5, 6, 0x80, 0x80, 0x80}, {0, 1, 2, 4, 5, 6, 0x80, 0x80},
	{3, 4, 5, 6, 0x80, 0x80, 0x80, 0x80}, {0, 3, 4, 5, 6, 0x80, 0x80, 0x80}, {1, 3, 4, 5, 6, 0x80, 0x80, 0x80}, {0, 1, 3, 4, 5, 6, 0x80, 0x80}, {2, 3, 4, 5, 6, 0x80, 0x80, 0x80}, {0, 2, 3, 4, 5, 6, 0x80, 0x80}, {1, 2, 3, 4, 5, 6, 0x80, 0x80}, {0, 1, 2, 3, 4, 5, 6, 0x80},
	{7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {2, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 2, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 7, 0x80, 0x80, 0x80, 0x80},
	{3, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 3, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 7, 0x80, 0x80, 0x80, 0x80}, {2, 3, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 7, 0x80, 0x80, 0x80, 0x80}, {1, 2, 3, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 7, 0x80, 0x80, 0x80},
	{4, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 4, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 4, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 4, 7, 0x80, 0x80, 0x80, 0x80}, {2, 4, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 4, 7, 0x80, 0x80, 0x80, 0x80}, {1, 2, 4, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 4, 7, 0x80, 0x80, 0x80},
	{3, 4, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 4, 7, 0x80, 0x80, 0x80, 0x80}, {1, 3, 4, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 4, 7, 0x80, 0x80, 0x80}, {2, 3, 4, 7, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 4, 7, 0x80, 0x80, 0x80}, {1, 2, 3, 4, 7, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 4, 7, 0x80, 0x80},
	{5, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 5, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 5, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 5, 7, 0x80, 0x80, 0x80, 0x80}, {2, 5, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 5, 7, 0x80, 0x80, 0x80, 0x80}, {1, 2, 5, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 5, 7, 0x80, 0x80, 0x80},
	{3, 5, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 5, 7, 0x80, 0x80, 0x80, 0x80}, {1, 3, 5, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 5, 7, 0x80, 0x80, 0x80}, {2, 3, 5, 7, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 5, 7, 0x80, 0x80, 0x80}, {1, 2, 3, 5, 7, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 5, 7, 0x80, 0x80},
	{4, 5, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 4, 5, 7, 0x80, 0x80, 0x80, 0x80}, {1, 4, 5, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 4, 5, 7, 0x80, 0x80, 0x80}, {2, 4, 5, 7, 0x80, 0x80, 0x80, 0x80}, {0, 2, 4, 5, 7, 0x80, 0x80, 0x80}, {1, 2, 4, 5, 7, 0x80, 0x80, 0x80}, {0, 1, 2, 4, 5, 7, 0x80, 0x80},
	{3, 4, 5, 7, 0x80, 0x80, 0x80, 0x80}, {0, 3, 4, 5, 7, 0x80, 0x80, 0x80}, {1, 3, 4, 5, 7, 0x80, 0x80, 0x80}, {0, 1, 3, 4, 5, 7, 0x80, 0x80}, {2, 3, 4, 5, 7, 0x80, 0x80, 0x80}, {0, 2, 3, 4, 5, 7, 0x80, 0x80}, {1, 2, 3, 4, 5, 7, 0x80, 0x80}, {0, 1, 2, 3, 4, 5, 7, 0x80},
	{6, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 6, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {1, 6, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 1, 6, 7, 0x80, 0x80, 0x80, 0x80}, {2, 6, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 2, 6, 7, 0x80, 0x80, 0x80, 0x80}, {1, 2, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 2, 6, 7, 0x80, 0x80, 0x80},
	{3, 6, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 3, 6, 7, 0x80, 0x80, 0x80, 0x80}, {1, 3, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 3, 6, 7, 0x80, 0x80, 0x80}, {2, 3, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 2, 3, 6, 7, 0x80, 0x80, 0x80}, {1, 2, 3, 6, 7, 0x80, 0x80, 0x80}, {0, 1, 2, 3, 6, 7, 0x80, 0x80},
	{4, 6, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 4, 6, 7, 0x80, 0x80, 0x80, 0x80}, {1, 4, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 4, 6, 7, 0x80, 0x80, 0x80}, {2, 4, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 2, 4, 6, 7, 0x80, 0x80, 0x80}, {1, 2, 4, 6, 7, 0x80, 0x80, 0x80}, {0, 1, 2, 4, 6, 7, 0x80, 0x80},
	{3, 4, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 3, 4, 6, 7, 0x80, 0x80, 0x80}, {1, 3, 4, 6, 7, 0x80, 0x80, 0x80}, {0, 1, 3, 4, 6, 7, 0x80, 0x80}, {2, 3, 4, 6, 7, 0x80, 0x80, 0x80}, {0, 2, 3, 4, 6, 7, 0x80, 0x80}, {1, 2, 3, 4, 6, 7, 0x80, 0x80}, {0, 1, 2, 3, 4, 6, 7, 0x80},
	{5, 6, 7, 0x80, 0x80, 0x80, 0x80, 0x80}, {0, 5, 6, 7, 0x80, 0x80, 0x80, 0x80}, {1, 5, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 1, 5, 6, 7, 0x80, 0x80, 0x80}, {2, 5, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 2, 5, 6, 7, 0x80, 0x80, 0x80}, {1, 2, 5, 6, 7, 0x80, 0x80, 0x80}, {0, 1, 2, 5, 6, 7, 0x80, 0x80},
	{3, 5, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 3, 5, 6, 7, 0x80, 0x80, 0x80}, {1, 3, 5, 6, 7, 0x80, 0x80, 0x80}, {0, 1, 3, 5, 6, 7, 0x80, 0x80}, {2, 3, 5, 6, 7, 0x80, 0x80, 0x80}, {0, 2, 3, 5, 6, 7, 0x80, 0x80}, {1, 2, 3, 5, 6, 7, 0x80, 0x80}, {0, 1, 2, 3, 5, 6, 7, 0x80},
	{4, 5, 6, 7, 0x80, 0x80, 0x80, 0x80}, {0, 4, 5, 6, 7, 0x80, 0x80, 0x80}, {1, 4, 5, 6, 7, 0x80, 0x80, 0x80}, {0, 1, 4, 5, 6, 7, 0x80, 0x80}, {2, 4, 5, 6, 7, 0x80, 0x80, 0x80}, {0, 2, 4, 5, 6, 7, 0x80, 0x80}, {1, 2, 4, 5, 6, 7, 0x80, 0x80}, {0, 1, 2, 4, 5, 6, 7, 0x80},
	{3, 4, 5, 6, 7, 0x80, 0x80, 0x80}, {0, 3, 4, 5, 6, 7, 0x80, 0x80}, {1, 3, 4, 5, 6, 7, 0x80, 0x80}, {0, 1, 3, 4, 5, 6, 7, 0x80}, {2, 3, 4, 5, 6, 7, 0x80, 0x80}, {0, 2, 3, 4, 5, 6, 7, 0x80}, {1, 2, 3, 4, 5, 6, 7, 0x80}, {0, 1, 2, 3, 4, 5, 6, 7},
}

// kth_set_bit16 returns the zero-based position of the k-th set bit (k >= 1).
@(private, require_results)
kth_set_bit16 :: #force_inline proc "contextless" (bits: u16, k: int) -> int {
	lo := int(bits & 0xff)
	c := int(intrinsics.count_ones(u32(bits & 0xff)))
	use_hi := k > c
	b := use_hi ? int(bits >> 8) : lo
	kk := use_hi ? k - c : k
	base := use_hi ? 8 : 0
	return base + int(COMPACT8_POS[b][kk - 1])
}

// highest_set_bit16 returns the zero-based position of bits' top set bit.
@(private, require_results)
highest_set_bit16 :: #force_inline proc "contextless" (bits: u16) -> int {
	return 15 - int(intrinsics.count_leading_zeros(bits))
}

// map_default16 maps 16 raw entropy bytes to default alphabet chars.
@(private, require_results)
map_default16 :: #force_inline proc "contextless" (raw: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	x := raw & V(63)
	ge12 := simd.lanes_ge(x, V(12))
	ge38 := simd.lanes_ge(x, V(38))
	res := x + V(46) + (ge12 & V(39)) + (ge38 & V(198))
	res = simd.select(simd.lanes_eq(x, V(0)), V('_'), res)
	res = simd.select(simd.lanes_eq(x, V(1)), V('-'), res)
	return res
}

// from_entropy_into maps entropy to the default alphabet using b & 63.
@(require_results)
from_entropy_into :: proc(dst: []u8, entropy: []u8) -> (string, Error) {
	n := len(dst)
	if n == 0 {
		return "", .Invalid_Length
	}
	if len(entropy) < n {
		return "", .Insufficient_Entropy
	}
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		// Bounds: chunks need i+16 <= n, tail starts at n-16 with n >= 16;
		// both slices hold at least n bytes. Unaligned loads/stores need no
		// alignment and point only into live caller storage.
		base_dst := uintptr(raw_data(dst))
		base_ent := uintptr(raw_data(entropy))
		for i + 16 <= n {
			raw := intrinsics.unaligned_load((^simd.u8x16)(base_ent + uintptr(i)))
			intrinsics.unaligned_store(
				(^simd.u8x16)(base_dst + uintptr(i)),
				map_default16(raw),
			)
			i += 16
		}
		if n >= 16 {
			if i < n {
				off := n - 16
				raw := intrinsics.unaligned_load((^simd.u8x16)(base_ent + uintptr(off)))
				intrinsics.unaligned_store(
					(^simd.u8x16)(base_dst + uintptr(off)),
					map_default16(raw),
				)
			}
			return string(dst), .None
		}
	}
	alphabet := DEFAULT_ALPHABET
	for ; i < n; i += 1 {
		dst[i] = alphabet[int(entropy[i] & 63)]
	}
	return string(dst), .None
}

// map_custom16 maps masked indices through alpha's swizzle tables.
@(private, require_results)
map_custom16 :: #force_inline proc "contextless" (
	idxv: simd.u8x16,
	t0, t1, t2, t3: simd.u8x16,
	tables: int,
) -> simd.u8x16 {
	V :: simd.u8x16
	I :: simd.i8x16
	lo := idxv & V(0x0f)
	res := simd.runtime_swizzle(t0, lo)
	if tables > 1 {
		m := simd.lanes_gt(transmute(I)idxv, I(15))
		res = simd.select(m, simd.runtime_swizzle(t1, lo), res)
	}
	if tables > 2 {
		m := simd.lanes_gt(transmute(I)idxv, I(31))
		res = simd.select(m, simd.runtime_swizzle(t2, lo), res)
	}
	if tables > 3 {
		m := simd.lanes_gt(transmute(I)idxv, I(47))
		res = simd.select(m, simd.runtime_swizzle(t3, lo), res)
	}
	return res
}

// map_custom_blocks maps nfull (multiple of 16) indices from src to dst.
@(private)
map_custom_blocks :: #force_inline proc "contextless" (
	dst: []u8,
	src: [^]u8,
	nfull: int,
	t0, t1, t2, t3: simd.u8x16,
	alen: int,
) #no_bounds_check {
	// Bounds: nfull <= len(dst); src has nfull readable bytes.
	d := uintptr(raw_data(dst))
	s := uintptr(src)
	off := 0
	if alen <= 48 {
		for off < nfull {
			idxv := intrinsics.unaligned_load((^simd.u8x16)(s + uintptr(off)))
			v := map_custom16(idxv, t0, t1, t2, t3, 3)
			intrinsics.unaligned_store((^simd.u8x16)(d + uintptr(off)), v)
			off += 16
		}
		return
	}
	for off < nfull {
		idxv := intrinsics.unaligned_load((^simd.u8x16)(s + uintptr(off)))
		v := map_custom16(idxv, t0, t1, t2, t3, 4)
		intrinsics.unaligned_store((^simd.u8x16)(d + uintptr(off)), v)
		off += 16
	}
}

// map_custom_acc maps n indices from acc into dst, scalar for the tail.
@(private)
map_custom_acc :: #force_inline proc(
	dst: []u8,
	acc: []u8,
	n: int,
	alpha: Alphabet,
	t0, t1, t2, t3: simd.u8x16,
) #no_bounds_check {
	// Bounds: n <= len(dst) and n <= len(acc); vector stores stay within dst.
	full := n & ~int(15)
	if full > 0 {
		map_custom_blocks(dst[:full], &acc[0], full, t0, t1, t2, t3, int(alpha.len))
	}
	k := full
	for k + 4 <= n {
		dst[k] = alpha.chars[int(acc[k])]
		dst[k + 1] = alpha.chars[int(acc[k + 1])]
		dst[k + 2] = alpha.chars[int(acc[k + 2])]
		dst[k + 3] = alpha.chars[int(acc[k + 3])]
		k += 4
	}
	for k < n {
		dst[k] = alpha.chars[int(acc[k])]
		k += 1
	}
}

// custom_reject_tail continues branchless rejection from dst[i:], entropy[j:].
@(private, require_results)
custom_reject_tail :: proc(
	dst: []u8,
	i: int,
	j: int,
	alpha: Alphabet,
	entropy: []u8,
) -> (string, int, Error) #no_bounds_check {
	target := len(dst)
	ent_len := len(entropy)
	ii := i
	jj := j
	// Bounds: dst writes happen only while ii < target == len(dst); each
	// entropy read checks jj < ent_len; idx <= 255 stays inside alpha.chars.
	for ii < target && jj < ent_len {
		idx := u16(entropy[jj] & alpha.mask)
		jj += 1
		dst[ii] = alpha.chars[int(idx)]
		ii += int(idx < alpha.len)
	}
	if ii < target {
		return string(dst[:ii]), jj, .Insufficient_Entropy
	}
	return string(dst), jj, .None
}

// custom_fast64 converts 16-byte entropy chunks for alphabets of size <= 64.
@(private, require_results)
custom_fast64 :: #force_inline proc(
	dst: []u8,
	alpha: Alphabet,
	entropy: []u8,
) -> (string, int, Error) #no_bounds_check {
	V :: simd.u8x16
	target := len(dst)
	ent_len := len(entropy)
	alen := int(alpha.len)
	vmask := V(alpha.mask)
	vlen := V(u8(alen))
	base_ent := uintptr(raw_data(entropy))
	t0 := V{
		alpha.chars[0], alpha.chars[1], alpha.chars[2], alpha.chars[3],
		alpha.chars[4], alpha.chars[5], alpha.chars[6], alpha.chars[7],
		alpha.chars[8], alpha.chars[9], alpha.chars[10], alpha.chars[11],
		alpha.chars[12], alpha.chars[13], alpha.chars[14], alpha.chars[15],
	}
	t1 := V{
		alpha.chars[16], alpha.chars[17], alpha.chars[18], alpha.chars[19],
		alpha.chars[20], alpha.chars[21], alpha.chars[22], alpha.chars[23],
		alpha.chars[24], alpha.chars[25], alpha.chars[26], alpha.chars[27],
		alpha.chars[28], alpha.chars[29], alpha.chars[30], alpha.chars[31],
	}
	t2 := V{
		alpha.chars[32], alpha.chars[33], alpha.chars[34], alpha.chars[35],
		alpha.chars[36], alpha.chars[37], alpha.chars[38], alpha.chars[39],
		alpha.chars[40], alpha.chars[41], alpha.chars[42], alpha.chars[43],
		alpha.chars[44], alpha.chars[45], alpha.chars[46], alpha.chars[47],
	}
	t3 := V{
		alpha.chars[48], alpha.chars[49], alpha.chars[50], alpha.chars[51],
		alpha.chars[52], alpha.chars[53], alpha.chars[54], alpha.chars[55],
		alpha.chars[56], alpha.chars[57], alpha.chars[58], alpha.chars[59],
		alpha.chars[60], alpha.chars[61], alpha.chars[62], alpha.chars[63],
	}
	acc: [80]u8 = ---
	acc_len := 0
	j := 0
	for acc_len < target && ent_len - j >= 16 {
		// Bounds: 16 entropy bytes remain; acc_len < target <= 48 before the
		// chunk, so both 16-byte compaction stores stay inside acc[0..<80].
		raw := intrinsics.unaligned_load((^simd.u8x16)(base_ent + uintptr(j)))
		idxv := raw & vmask
		IV :: simd.i8x16
		valid_bits := transmute(u16)intrinsics.simd_extract_msbs(
			simd.lanes_gt(transmute(IV)vlen, transmute(IV)idxv),
		)
		lo_m := int(valid_bits & 0xff)
		hi_m := int(valid_bits >> 8)
		prev_len := acc_len
		cnt_lo := int(intrinsics.count_ones(u32(lo_m)))
		total := int(intrinsics.count_ones(u32(valid_bits)))
		chunk_base := j
		j = chunk_base + 16
		lo_packed := intrinsics.unaligned_load(
			(^u64)(&COMPACT8_POS[lo_m][0]),
		)
		hi_packed := intrinsics.unaligned_load(
			(^u64)(&COMPACT8_POS[hi_m][0]),
		)
		lo_words := #simd[2]u64{lo_packed, 0}
		hi_words := #simd[2]u64{hi_packed, 0}
		perm_lo := transmute(V)lo_words
		perm_hi := transmute(V)hi_words + V(8)
		intrinsics.unaligned_store(
			(^simd.u8x16)(&acc[prev_len]),
			simd.runtime_swizzle(idxv, perm_lo),
		)
		intrinsics.unaligned_store(
			(^simd.u8x16)(&acc[prev_len + cnt_lo]),
			simd.runtime_swizzle(idxv, perm_hi),
		)
		acc_len = prev_len + total
		if acc_len >= target {
			need := target - prev_len
			if need < total {
				consumed := chunk_base + kth_set_bit16(valid_bits, need) + 1
				map_custom_acc(dst, acc[:target], target, alpha, t0, t1, t2, t3)
				return string(dst), consumed, .None
			}
			consumed := chunk_base + highest_set_bit16(valid_bits) + 1
			map_custom_acc(dst, acc[:target], target, alpha, t0, t1, t2, t3)
			return string(dst), consumed, .None
		}
	}
	if acc_len > 0 {
		map_custom_acc(dst[:acc_len], acc[:acc_len], acc_len, alpha, t0, t1, t2, t3)
	}
	return custom_reject_tail(dst, acc_len, j, alpha, entropy)
}

// from_entropy_custom_into maps entropy to alpha, rejecting out-of-range indices.
@(require_results)
from_entropy_custom_into :: proc(
	dst: []u8,
	alpha: Alphabet,
	entropy: []u8,
) -> (s: string, consumed: int, err: Error) #no_bounds_check {
	n := int(alpha.len)
	if n < MIN_ALPHABET_LEN || n > MAX_ALPHABET_LEN {
		return "", 0, .Invalid_Alphabet
	}
	target := len(dst)
	if target == 0 {
		return "", 0, .Invalid_Length
	}
	if alpha.is_pow2 {
		if len(entropy) < target {
			return "", 0, .Insufficient_Entropy
		}
		// Bounds: entropy and dst both hold target bytes; the mask keeps
		// indices within alpha.chars[0..<256].
		i := 0
		for i + 8 <= target {
			dst[i] = alpha.chars[int(entropy[i] & alpha.mask)]
			dst[i + 1] = alpha.chars[int(entropy[i + 1] & alpha.mask)]
			dst[i + 2] = alpha.chars[int(entropy[i + 2] & alpha.mask)]
			dst[i + 3] = alpha.chars[int(entropy[i + 3] & alpha.mask)]
			dst[i + 4] = alpha.chars[int(entropy[i + 4] & alpha.mask)]
			dst[i + 5] = alpha.chars[int(entropy[i + 5] & alpha.mask)]
			dst[i + 6] = alpha.chars[int(entropy[i + 6] & alpha.mask)]
			dst[i + 7] = alpha.chars[int(entropy[i + 7] & alpha.mask)]
			i += 8
		}
		for i < target {
			dst[i] = alpha.chars[int(entropy[i] & alpha.mask)]
			i += 1
		}
		return string(dst), target, .None
	}
	when simd.HAS_HARDWARE_SIMD {
		if n <= 64 && target <= 48 {
			return custom_fast64(dst, alpha, entropy)
		}
	}
	return custom_reject_tail(dst, 0, 0, alpha, entropy)
}

// valid_default16 returns all-ones lanes for bytes in the default alphabet.
@(private, require_results)
valid_default16 :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	lo_tbl := V{
		0xA8, 0xF8, 0xF8, 0xF8, 0xF8, 0xF8, 0xF8, 0xF8,
		0xF8, 0xF8, 0xF0, 0x50, 0x50, 0x54, 0x50, 0x70,
	}
	hi_tbl := V{
		0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	}
	lo_idx := v & V(0x0f)
	hi_idx := simd.shr(v, V(4)) & V(0x0f)
	ok := simd.runtime_swizzle(lo_tbl, lo_idx) & simd.runtime_swizzle(hi_tbl, hi_idx)
	return simd.lanes_ne(ok, V(0))
}

// is_valid_default reports whether s is non-empty and uses only default chars.
@(require_results)
is_valid_default :: proc(s: string) -> bool {
	n := len(s)
	if n == 0 {
		return false
	}
	when simd.HAS_HARDWARE_SIMD {
		if n >= 16 {
			// Bounds: n >= 16 means loads at 0 and n-16 each read 16 live
			// bytes of s; extra chunk loop only runs while i+16 <= n.
			base := uintptr(raw_data(s))
			if n <= 32 {
				v0 := intrinsics.unaligned_load((^simd.u8x16)(base))
				v1 := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(n - 16)))
				m := valid_default16(v0) & valid_default16(v1)
				return transmute(u16)intrinsics.simd_extract_msbs(m) == 0xffff
			}
			V :: simd.u8x16
			all := V(0xff)
			i := 0
			for i + 16 <= n {
				v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
				all &= valid_default16(v)
				i += 16
			}
			if i < n {
				off := n - 16
				v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(off)))
				all &= valid_default16(v)
			}
			return transmute(u16)intrinsics.simd_extract_msbs(all) == 0xffff
		}
	}
	for i in 0 ..< n {
		if !DEFAULT_LUT[s[i]] {
			return false
		}
	}
	return true
}

// is_valid_custom reports whether s is non-empty and uses only alpha chars.
@(require_results)
is_valid_custom :: proc(s: string, alpha: Alphabet) -> bool {
	if len(s) == 0 {
		return false
	}
	n := int(alpha.len)
	if n < MIN_ALPHABET_LEN || n > MAX_ALPHABET_LEN {
		return false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		found := false
		for j in 0 ..< n {
			if alpha.chars[j] == c {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}
