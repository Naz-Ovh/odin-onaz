// Pure-Odin NanoID core: unbiased alphabet mapping with zero heap allocations.
package nanoid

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
	alphabet := DEFAULT_ALPHABET
	i := 0
	for i + 8 <= n {
		dst[i] = alphabet[int(entropy[i] & 63)]
		dst[i + 1] = alphabet[int(entropy[i + 1] & 63)]
		dst[i + 2] = alphabet[int(entropy[i + 2] & 63)]
		dst[i + 3] = alphabet[int(entropy[i + 3] & 63)]
		dst[i + 4] = alphabet[int(entropy[i + 4] & 63)]
		dst[i + 5] = alphabet[int(entropy[i + 5] & 63)]
		dst[i + 6] = alphabet[int(entropy[i + 6] & 63)]
		dst[i + 7] = alphabet[int(entropy[i + 7] & 63)]
		i += 8
	}
	for i < n {
		dst[i] = alphabet[int(entropy[i] & 63)]
		i += 1
	}
	return string(dst), .None
}

// from_entropy_custom_into maps entropy to alpha, rejecting out-of-range indices.
@(require_results)
from_entropy_custom_into :: proc(
	dst: []u8,
	alpha: Alphabet,
	entropy: []u8,
) -> (s: string, consumed: int, err: Error) {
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
		for i in 0 ..< target {
			dst[i] = alpha.chars[int(entropy[i] & alpha.mask)]
		}
		return string(dst), target, .None
	}
	i := 0
	j := 0
	for i < target {
		if j >= len(entropy) {
			return string(dst[:i]), j, .Insufficient_Entropy
		}
		idx := u16(entropy[j] & alpha.mask)
		j += 1
		if idx < alpha.len {
			dst[i] = alpha.chars[int(idx)]
			i += 1
		}
	}
	return string(dst), j, .None
}

// is_valid_default reports whether s is non-empty and uses only default chars.
@(require_results)
is_valid_default :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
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
