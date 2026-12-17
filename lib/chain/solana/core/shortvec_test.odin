package solana_core

import "core:testing"

@(test)
test_shortvec_edge_values :: proc(t: ^testing.T) {
	Case :: struct {
		value: u16,
		bytes: []u8,
	}
	cases := []Case{
		{0, []u8{0x00}},
		{127, []u8{0x7f}},
		{128, []u8{0x80, 0x01}},
		{16383, []u8{0xff, 0x7f}},
		{16384, []u8{0x80, 0x80, 0x01}},
		{65535, []u8{0xff, 0xff, 0x03}},
	}
	for c in cases {
		testing.expect_value(t, shortvec_encoded_len(c.value), len(c.bytes))
		buf: [3]u8
		n, err := shortvec_encode_into(buf[:], c.value)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, n, len(c.bytes))
		testing.expect(t, bytes_eq_test(buf[:n], c.bytes))
		value, consumed, derr := shortvec_decode(c.bytes)
		testing.expect_value(t, derr, Error.None)
		testing.expect_value(t, value, c.value)
		testing.expect_value(t, consumed, len(c.bytes))
	}
}

@(test)
test_shortvec_alloc_and_errors :: proc(t: ^testing.T) {
	encoded, err := shortvec_encode(16384)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)
	testing.expect(t, bytes_eq_test(encoded, []u8{0x80, 0x80, 0x01}))
	small: [1]u8
	n, serr := shortvec_encode_into(small[:], 128)
	testing.expect_value(t, serr, Error.Buffer_Too_Small)
	testing.expect_value(t, n, 0)
	testing.expect_value(t, small[0], u8(0))
}

@(test)
test_shortvec_strict_decode :: proc(t: ^testing.T) {
	invalid := []([]u8){
		{},
		{0x80},
		{0x80, 0x80},
		{0x80, 0x00},       // non-canonical 0
		{0x81, 0x00},       // non-canonical 1
		{0xff, 0x00},       // non-canonical 127
		{0xff, 0x80, 0x00}, // non-canonical, top byte zero
		{0x80, 0x80, 0x00}, // non-canonical 16384 with zero top byte
		{0xff, 0xff, 0x04}, // overflows u16
		{0x80, 0x80, 0x80}, // continuation past 3 bytes
		{0xff, 0xff, 0x80}, // continuation past 3 bytes
		{0xff, 0xff, 0x7f}, // overflows u16
	}
	for bytes in invalid {
		_, consumed, err := shortvec_decode(bytes)
		testing.expectf(t, err == .Invalid_Shortvec, "bytes %v err=%v", bytes, err)
		testing.expect_value(t, consumed, 0)
	}
	// Trailing bytes are left for the caller.
	trailing := []u8{0x80, 0x01, 0xaa, 0xbb}
	value, consumed, err := shortvec_decode(trailing)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, value, u16(128))
	testing.expect_value(t, consumed, 2)
}
