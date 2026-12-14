package sui_core

import "core:testing"

@(test)
test_address_hex_parse_and_format :: proc(t: ^testing.T) {
	full := "0xafedf3bc60bd296aa6830d7c48ca44e0f7a32478ae4bd7b9a6ac1dc81ff7b29b"
	addr, err := address_from_hex(full)
	testing.expect_value(t, err, Error.None)
	buf: [66]u8
	testing.expect_value(t, address_to_hex_buf(addr, &buf), full)
	allocated := address_to_hex(addr)
	defer delete(allocated)
	testing.expect_value(t, allocated, full)
	testing.expect_value(t, len(allocated), 66)

	// Uppercase with 0X prefix parses to the same address.
	upper, uerr := address_from_hex("0XAFEDF3BC60BD296AA6830D7C48CA44E0F7A32478AE4BD7B9A6AC1DC81FF7B29B")
	testing.expect_value(t, uerr, Error.None)
	testing.expect(t, upper == addr)

	// Short form is left-padded.
	short, serr := address_from_hex("0x2")
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, address_to_hex_buf(short, &buf),
		"0x0000000000000000000000000000000000000000000000000000000000000002")
	no_prefix, nerr := address_from_hex("2")
	testing.expect_value(t, nerr, Error.None)
	testing.expect(t, no_prefix == short)

	odd, oerr := address_from_hex("abc")
	testing.expect_value(t, oerr, Error.None)
	testing.expect_value(t, address_to_hex_buf(odd, &buf),
		"0x0000000000000000000000000000000000000000000000000000000000000abc")

	zero, zerr := address_from_hex("0x")
	testing.expect_value(t, zerr, Error.None)
	testing.expect(t, zero == ADDRESS_ZERO)
}

@(test)
test_address_negative_cases :: proc(t: ^testing.T) {
	_, err := address_from_hex("")
	testing.expect_value(t, err, Error.Invalid_Address_Length)
	too_long := "0x" + "1" + "1111111111111111111111111111111111111111111111111111111111111111"
	_, lerr := address_from_hex(too_long)
	testing.expect_value(t, lerr, Error.Invalid_Address_Length)
	_, herr := address_from_hex("0xfg")
	testing.expect_value(t, herr, Error.Invalid_Hex)
	_, berr := address_from_hex("0x0x1")
	testing.expect_value(t, berr, Error.Invalid_Hex)
}

@(test)
test_address_from_pubkey :: proc(t: ^testing.T) {
	// @mysten/sui publickey.test.ts pk1.toSuiBytes() (its Ed25519 public
	// key prefixed by flag 0x00) and the expected Sui address.
	pub_hex := "5ae220b4b2f65e977c12ede61579ff5170b6c22c006168c37b5e7c61af018083"
	addr_form, aerr := address_from_hex(pub_hex)
	testing.expect_value(t, aerr, Error.None)
	pub := address_bytes(addr_form)
	got := address_from_pubkey(pub)
	buf: [66]u8
	testing.expect_value(t, address_to_hex_buf(got, &buf),
		"0xafedf3bc60bd296aa6830d7c48ca44e0f7a32478ae4bd7b9a6ac1dc81ff7b29b")
}
