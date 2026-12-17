// Low-level BCS tests: diem/bcs specification vectors, ULEB128 canonicality,
// integer byte order, strings, options, zero-copy decoding, depth limits.
package bcs

import "core:testing"

@(private, require_results)
bytes_eq :: proc(a, b: []u8) -> bool {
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

@(private)
check_bytes :: proc(t: ^testing.T, got, want: []u8) {
	testing.expectf(t, bytes_eq(got, want), "bytes mismatch: got %v want %v", got, want)
}

@(private)
check_err :: proc(t: ^testing.T, got, want: Error) {
	testing.expectf(t, got == want, "error mismatch: got %v want %v", got, want)
}

@(private)
check_no_err :: proc(t: ^testing.T, got: Error) {
	testing.expectf(t, got == .None, "unexpected error: got %v want None", got)
}

@(private)
check_u64_roundtrip :: proc(t: ^testing.T, v: u64, want: []u8) {
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_u64(&e, v))
	check_bytes(t, encoder_bytes(&e), want)
	d := decoder_init(encoder_bytes(&e))
	got, err := get_u64(&d)
	check_no_err(t, err)
	testing.expect_value(t, got, v)
	check_no_err(t, finish(&d))
}

@(test)
test_spec_primitive_vectors :: proc(t: ^testing.T) {
	// Diem BCS README boolean and integer table.
	check_u64_roundtrip(t, 0x12345678ABCDEF00, []u8{0x00, 0xEF, 0xCD, 0xAB, 0x78, 0x56, 0x34, 0x12})

	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_bool(&e, true))
	check_bytes(t, encoder_bytes(&e), []u8{1})
	encoder_reset(&e)
	check_no_err(t, put_bool(&e, false))
	check_bytes(t, encoder_bytes(&e), []u8{0})
	encoder_reset(&e)
	check_no_err(t, put_u8(&e, 1))
	check_bytes(t, encoder_bytes(&e), []u8{0x01})
	encoder_reset(&e)
	check_no_err(t, put_u16(&e, 4660))
	check_bytes(t, encoder_bytes(&e), []u8{0x34, 0x12})
	encoder_reset(&e)
	check_no_err(t, put_u32(&e, 305419896))
	check_bytes(t, encoder_bytes(&e), []u8{0x78, 0x56, 0x34, 0x12})
	encoder_reset(&e)
	check_no_err(t, put_i8(&e, -1))
	check_bytes(t, encoder_bytes(&e), []u8{0xFF})
	encoder_reset(&e)
	check_no_err(t, put_i16(&e, -4660))
	check_bytes(t, encoder_bytes(&e), []u8{0xCC, 0xED})
	encoder_reset(&e)
	check_no_err(t, put_i32(&e, -305419896))
	check_bytes(t, encoder_bytes(&e), []u8{0x88, 0xA9, 0xCB, 0xED})
	encoder_reset(&e)
	check_no_err(t, put_i64(&e, -1311768467750121216))
	check_bytes(t, encoder_bytes(&e), []u8{0x00, 0x11, 0x32, 0x54, 0x87, 0xA9, 0xCB, 0xED})
	d_signed := decoder_init(encoder_bytes(&e))
	got_i64, signed_err := get_i64(&d_signed)
	check_no_err(t, signed_err)
	testing.expect_value(t, got_i64, i64(-1311768467750121216))
	d_i8 := decoder_init([]u8{0xFF})
	got_i8, i8_err := get_i8(&d_i8)
	check_no_err(t, i8_err)
	testing.expect_value(t, got_i8, i8(-1))

	d := decoder_init([]u8{0x02})
	_, berr := get_bool(&d)
	check_err(t, berr, .Invalid_Boolean)
	testing.expect_value(t, remaining_len(&d), 1)

	d2 := decoder_init([]u8{0x01, 0x02})
	b, err := get_bool(&d2)
	check_no_err(t, err)
	testing.expect(t, b)
	v16, err2 := get_u16(&d2)
	check_err(t, err2, .Input_Too_Short)
	testing.expect_value(t, v16, u16(0))
	testing.expect_value(t, remaining_len(&d2), 1)
}

@(test)
test_spec_uleb128_vectors :: proc(t: ^testing.T) {
	cases := []struct {
		value: u32,
		bytes: []u8,
	}{
		{0, []u8{0x00}},
		{1, []u8{0x01}},
		{127, []u8{0x7F}},
		{128, []u8{0x80, 0x01}},
		{16384, []u8{0x80, 0x80, 0x01}},
		{2097152, []u8{0x80, 0x80, 0x80, 0x01}},
		{268435456, []u8{0x80, 0x80, 0x80, 0x80, 0x01}},
		{9487, []u8{0x8F, 0x4A}},
		{0xFFFF_FFFF, []u8{0xFF, 0xFF, 0xFF, 0xFF, 0x0F}},
	}
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	for c in cases {
		encoder_reset(&e)
		check_no_err(t, put_uleb128(&e, c.value))
		check_bytes(t, encoder_bytes(&e), c.bytes)
		d := decoder_init(encoder_bytes(&e))
		got, err := get_uleb128(&d)
		check_no_err(t, err)
		testing.expect_value(t, got, c.value)
		check_no_err(t, finish(&d))
	}
}

@(test)
test_uleb128_rejections_and_caps :: proc(t: ^testing.T) {
	invalid := []struct {
		input: []u8,
		err:   Error,
	}{
		{[]u8{0x80, 0x00}, .Non_Canonical_ULEB128},
		{[]u8{0x81, 0x00}, .Non_Canonical_ULEB128},
		{[]u8{0x80}, .Input_Too_Short},
		{[]u8{0x80, 0x80, 0x80, 0x80, 0x80, 0x01}, .ULEB128_Overflow},
		{[]u8{0x80, 0x80, 0x80, 0x80, 0x10}, .ULEB128_Overflow},
		{[]u8{0xFF, 0xFF, 0xFF, 0xFF, 0x1F}, .ULEB128_Overflow},
	}
	for c in invalid {
		d := decoder_init(c.input)
		_, err := get_uleb128(&d)
		check_err(t, err, c.err)
		testing.expect_value(t, remaining_len(&d), len(c.input))
	}

	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_uleb128(&e, 0xFFFF_FFFF))
	d := decoder_init(encoder_bytes(&e))
	_, serr := get_seq_len(&d)
	check_err(t, serr, .Sequence_Too_Long)
	testing.expect_value(t, remaining_len(&d), 5)
	check_err(t, put_seq_len(&e, MAX_SEQUENCE_LENGTH + 1), .Sequence_Too_Long)
	check_err(t, put_seq_len(&e, -1), .Sequence_Too_Long)
	encoder_reset(&e)
	check_no_err(t, put_seq_len(&e, 9487))
	check_bytes(t, encoder_bytes(&e), []u8{0x8F, 0x4A})
}

@(test)
test_spec_strings_and_sequences :: proc(t: ^testing.T) {
	utf8_str := "çå∞≠¢õß∂ƒ∫"
	want_str := []u8{
		24, 0xc3, 0xa7, 0xc3, 0xa5, 0xe2, 0x88, 0x9e, 0xe2, 0x89, 0xa0, 0xc2,
		0xa2, 0xc3, 0xb5, 0xc3, 0x9f, 0xe2, 0x88, 0x82, 0xc6, 0x92, 0xe2, 0x88, 0xab,
	}
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_string(&e, utf8_str))
	check_bytes(t, encoder_bytes(&e), want_str)
	testing.expect_value(t, len(utf8_str), 24)
	input := encoder_bytes(&e)
	d := decoder_init(input)
	got, err := get_string(&d)
	check_no_err(t, err)
	testing.expect_value(t, got, utf8_str)
	testing.expect(t, raw_data(transmute([]u8)got) == raw_data(input[1:]), "string must alias input")
	check_no_err(t, finish(&d))

	encoder_reset(&e)
	check_no_err(t, put_bytes(&e, []u8{0xC0, 0xDE}))
	check_bytes(t, encoder_bytes(&e), []u8{2, 0xC0, 0xDE})
	bytes_input := encoder_bytes(&e)
	d2 := decoder_init(bytes_input)
	got_bytes, berr := get_bytes(&d2)
	check_no_err(t, berr)
	check_bytes(t, got_bytes, []u8{0xC0, 0xDE})
	testing.expect(t, raw_data(got_bytes) == raw_data(bytes_input[1:]), "bytes must alias input")
	check_no_err(t, finish(&d2))

	// Fixed [u16; 3] = [1, 2, 3], and variable Vec<u16> = [1, 2].
	encoder_reset(&e)
	check_no_err(t, put_u16(&e, 1))
	check_no_err(t, put_u16(&e, 2))
	check_no_err(t, put_u16(&e, 3))
	check_bytes(t, encoder_bytes(&e), []u8{1, 0, 2, 0, 3, 0})
	encoder_reset(&e)
	check_no_err(t, put_seq_len(&e, 2))
	check_no_err(t, put_u16(&e, 1))
	check_no_err(t, put_u16(&e, 2))
	check_bytes(t, encoder_bytes(&e), []u8{2, 1, 0, 2, 0})

	bad_utf8 := []u8{2, 0xC3, 0x28}
	d3 := decoder_init(bad_utf8)
	_, uerr := get_string(&d3)
	check_err(t, uerr, .Invalid_UTF8)
	testing.expect_value(t, remaining_len(&d3), len(bad_utf8))

	bad_source := string(bad_utf8[1:])
	check_err(t, put_string(&e, bad_source), .Invalid_UTF8)
}

@(test)
test_spec_options_and_fixed_arrays :: proc(t: ^testing.T) {
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_option_tag(&e, true))
	check_no_err(t, put_u8(&e, 8))
	check_bytes(t, encoder_bytes(&e), []u8{1, 8})
	encoder_reset(&e)
	check_no_err(t, put_option_tag(&e, false))
	check_bytes(t, encoder_bytes(&e), []u8{0})

	d := decoder_init([]u8{2})
	_, err := get_option_tag(&d)
	check_err(t, err, .Invalid_Option_Tag)
	testing.expect_value(t, remaining_len(&d), 1)

	out: [3]u8
	encoder_reset(&e)
	check_no_err(t, put_raw(&e, []u8{0xAA, 0xBB, 0xCC}))
	d2 := decoder_init(encoder_bytes(&e))
	check_no_err(t, get_fixed(&d2, out[:]))
	testing.expect_value(t, out, [3]u8{0xAA, 0xBB, 0xCC})
	check_no_err(t, finish(&d2))
	short_out: [4]u8
	d3 := decoder_init([]u8{1, 2, 3})
	check_err(t, get_fixed(&d3, short_out[:]), .Input_Too_Short)
	testing.expect_value(t, remaining_len(&d3), 3)
}

@(test)
test_u128_u256_byte_order :: proc(t: ^testing.T) {
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	v128: u128 = 0x0102030405060708090A0B0C0D0E0F10
	want128 := []u8{
		0x10, 0x0F, 0x0E, 0x0D, 0x0C, 0x0B, 0x0A, 0x09,
		0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01,
	}
	check_no_err(t, put_u128(&e, v128))
	check_bytes(t, encoder_bytes(&e), want128)
	d := decoder_init(encoder_bytes(&e))
	got128, err := get_u128(&d)
	check_no_err(t, err)
	testing.expect_value(t, got128, v128)
	check_no_err(t, finish(&d))

	limbs := U256{
		0x0807060504030201,
		0x1817161514131211,
		0x2827262524232221,
		0x3837363534333231,
	}
	want256: [32]u8
	for li in 0 ..< 4 {
		for bi in 0 ..< 8 {
			want256[li * 8 + bi] = u8(li * 16 + bi + 1)
		}
	}
	encoder_reset(&e)
	check_no_err(t, put_u256(&e, limbs))
	check_bytes(t, encoder_bytes(&e), want256[:])
	d2 := decoder_init(encoder_bytes(&e))
	got256, err2 := get_u256(&d2)
	check_no_err(t, err2)
	testing.expect_value(t, got256, limbs)
	check_no_err(t, finish(&d2))
}

@(test)
test_finish_and_truncation :: proc(t: ^testing.T) {
	d := decoder_init([]u8{1, 2})
	v, err := get_u8(&d)
	check_no_err(t, err)
	testing.expect_value(t, v, u8(1))
	check_err(t, finish(&d), .Trailing_Bytes)
	_, err2 := get_u8(&d)
	check_no_err(t, err2)
	check_no_err(t, finish(&d))

	d2 := decoder_init([]u8{3, 0xAA, 0xBB})
	_, berr := get_bytes(&d2)
	check_err(t, berr, .Input_Too_Short)
	testing.expect_value(t, remaining_len(&d2), 3)

	d3 := decoder_init([]u8{0x80, 0x00})
	_, lerr := get_bytes(&d3)
	check_err(t, lerr, .Non_Canonical_ULEB128)
	testing.expect_value(t, remaining_len(&d3), 2)
}

@(test)
test_decoder_depth_cap :: proc(t: ^testing.T) {
	d := decoder_init(nil)
	for _ in 0 ..< MAX_DEPTH {
		check_no_err(t, decoder_enter_container(&d))
	}
	testing.expect_value(t, d.depth, MAX_DEPTH)
	check_err(t, decoder_enter_container(&d), .Max_Depth_Exceeded)
	testing.expect_value(t, d.depth, MAX_DEPTH)
	decoder_leave_container(&d)
	testing.expect_value(t, d.depth, MAX_DEPTH - 1)
	check_no_err(t, decoder_enter_container(&d))
	testing.expect_value(t, d.depth, MAX_DEPTH)
}
