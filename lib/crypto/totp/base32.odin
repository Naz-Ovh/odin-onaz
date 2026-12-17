// RFC 4648 Base32 secret helpers for OTP provisioning. Decoding tolerates
// spaces, hyphens, lowercase letters and optional '=' padding, but rejects
// unknown characters, misplaced padding and malformed lengths.
package totp

// BASE32_ALPHABET is the RFC 4648 base32 alphabet without padding.
@(rodata)
BASE32_ALPHABET := [32]u8{
	'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H',
	'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P',
	'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X',
	'Y', 'Z', '2', '3', '4', '5', '6', '7',
}

// EXTRA_BASE32_CHARS maps a 0..4 remainder to its unpadded output length.
@(rodata)
EXTRA_BASE32_CHARS := [5]int{0, 2, 4, 5, 7}

@(private, require_results)
base32_value :: proc(c: u8) -> (u8, bool) {
	switch {
	case c >= 'A' && c <= 'Z':
		return c - 'A', true
	case c >= 'a' && c <= 'z':
		return c - 'a', true
	case c >= '2' && c <= '7':
		return 26 + (c - '2'), true
	}
	return 0, false
}

// base32_encoded_len returns the unpadded encoded length of n bytes.
@(private, require_results)
base32_encoded_len :: proc(n: int) -> (int, bool) {
	if n < 0 || n > max(int) / 8 * 5 {
		return 0, false
	}
	return (n / 5) * 8 + EXTRA_BASE32_CHARS[n % 5], true
}

// base32_scan validates tolerance rules and padding shape, returning the count
// of alphabet symbols, padding characters and any syntax error.
@(private, require_results)
base32_scan :: proc(b32: string) -> (symbols: int, pad: int, err: Error) {
	saw_pad := false
	for i in 0 ..< len(b32) {
		c := b32[i]
		if c == ' ' || c == '-' {
			continue
		}
		if c == '=' {
			saw_pad = true
			pad += 1
			continue
		}
		if saw_pad {
			return 0, 0, .Invalid_Secret
		}
		if _, ok := base32_value(c); !ok {
			return 0, 0, .Invalid_Secret
		}
		symbols += 1
	}

	rem := symbols % 8
	if pad > 0 {
		if pad > 6 || (symbols + pad) % 8 != 0 {
			return 0, 0, .Invalid_Secret
		}
		if rem != 2 && rem != 4 && rem != 5 && rem != 7 {
			return 0, 0, .Invalid_Secret
		}
		if pad != 8 - rem {
			return 0, 0, .Invalid_Secret
		}
	} else if rem == 1 || rem == 3 || rem == 6 {
		return 0, 0, .Invalid_Secret
	}
	return symbols, pad, .None
}

// base32_decoded_len_for_symbols returns the decoded byte count for symbols.
@(private, require_results)
base32_decoded_len_for_symbols :: proc(symbols: int) -> int {
	return (symbols / 8) * 5 + ((symbols % 8) * 5) / 8
}

// decode_base32_secret decodes a tolerant base32 secret into dst with no
// heap allocation.
@(require_results)
decode_base32_secret :: proc(b32: string, dst: []u8) -> (n: int, err: Error) {
	symbols, _, serr := base32_scan(b32)
	if serr != .None {
		return 0, serr
	}
	need := base32_decoded_len_for_symbols(symbols)
	if len(dst) < need {
		return 0, .Buffer_Too_Small
	}

	acc: u64 = 0
	bits: uint = 0
	out := 0
	for i in 0 ..< len(b32) {
		c := b32[i]
		if c == ' ' || c == '-' || c == '=' {
			continue
		}
		v, ok := base32_value(c)
		if !ok {
			return 0, .Invalid_Secret
		}
		acc = (acc << 5) | u64(v)
		bits += 5
		if bits >= 8 {
			bits -= 8
			dst[out] = u8(acc >> bits)
			out += 1
		}
	}
	return out, .None
}

// encode_base32_secret encodes secret as unpadded uppercase RFC 4648 base32.
@(require_results)
encode_base32_secret :: proc(secret: []u8, dst: []u8) -> (string, Error) {
	need, size_ok := base32_encoded_len(len(secret))
	if !size_ok {
		return "", .Buffer_Too_Small
	}
	if len(dst) < need {
		return "", .Buffer_Too_Small
	}

	out := 0
	i := 0
	for i < len(secret) {
		remaining := min(5, len(secret) - i)
		block: u64 = 0
		for j in 0 ..< 5 {
			block <<= 8
			if j < remaining {
				block |= u64(secret[i + j])
			}
		}
		chars := (remaining * 8 + 4) / 5
		for j in 0 ..< chars {
			idx := int((block >> uint(35 - 5 * j)) & 31)
			dst[out] = BASE32_ALPHABET[idx]
			out += 1
		}
		i += remaining
	}
	return string(dst[:out]), .None
}
