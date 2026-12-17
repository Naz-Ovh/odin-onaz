package sui_core

import "core:encoding/hex"
import "core:testing"
import "core:mem"

// Test helper: lowercase hex string of data (caller frees with allocator).
bytes_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	res, err := hex.encode(data, allocator)
	if err != nil {
		return ""
	}
	return string(res)
}

// Test helper: lower-case one ASCII letter for BIP-173 case-insensitive
// comparison.
ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c - 'A' + 'a'
	}
	return c
}

expect_wipe :: proc(t: ^testing.T, kp: ^Keypair) {
	keypair_wipe(kp)
	bytes := mem.slice_ptr(cast(^u8)kp, size_of(kp^))
	for b in bytes {
		testing.expect_value(t, b, u8(0))
	}
}

expect_address_hex :: proc(t: ^testing.T, got: Address, want: string) {
	buf: [66]u8
	testing.expect_value(t, address_to_hex_buf(got, &buf), want)
}

wipe_string :: proc(s: string) {
	if len(s) > 0 {
		bytes := transmute([]u8)s
		mem.zero_explicit(raw_data(bytes), len(bytes))
	}
}
