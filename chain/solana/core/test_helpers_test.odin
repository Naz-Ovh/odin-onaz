package solana_core

import "core:testing"

@(private = "package", require_results)
hex_nibble_test :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	case:
		return 0, false
	}
}

@(private = "package", require_results)
hex_fill_test :: proc(dst: []u8, s: string) -> bool {
	if len(s) != 2 * len(dst) {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, hi_ok := hex_nibble_test(s[2 * i])
		lo, lo_ok := hex_nibble_test(s[2 * i + 1])
		if !hi_ok || !lo_ok {
			return false
		}
		dst[i] = (hi << 4) | lo
	}
	return true
}

@(private = "package", require_results)
hex_encode_test :: proc(data: []u8) -> string {
	digits := "0123456789abcdef"
	out, aerr := make([]u8, len(data) * 2)
	if aerr != nil {
		return ""
	}
	for b, i in data {
		out[2 * i] = digits[b >> 4]
		out[2 * i + 1] = digits[b & 0x0f]
	}
	return string(out)
}

@(private = "package", require_results)
hex_bytes_test :: proc(t: ^testing.T, s: string) -> []u8 {
	testing.expect_value(t, len(s) % 2, 0)
	out, aerr := make([]u8, len(s) / 2)
	testing.expect_value(t, aerr, nil)
	testing.expectf(t, hex_fill_test(out, s), "bad hex: %s", s)
	return out
}

@(private = "package", require_results)
bytes_eq_test :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private = "package", require_results)
pubkey_with_prefix :: proc(prefix: u8) -> Pubkey {
	out: Pubkey
	out[0] = prefix
	return out
}
