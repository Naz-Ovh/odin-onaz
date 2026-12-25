// Tests for the canonical RLP codec: Yellow Paper vectors, alloy-rlp edge
// cases, list boundary forms, integer canonicality, depth limits, and
// zero-copy cursor behaviour.
package rlp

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
fill_bytes :: proc(buf: []u8, b: u8) {
	for i in 0 ..< len(buf) {
		buf[i] = b
	}
}

@(private)
check_u64_enc :: proc(t: ^testing.T, v: u64, want: []u8) {
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_u64(&e, v))
	check_bytes(t, encoder_bytes(&e), want)
	testing.expect_value(t, u64_encoded_len(v), len(want))
	d := decoder_init(encoder_bytes(&e))
	got, err := decode_u64(&d)
	check_no_err(t, err)
	testing.expect_value(t, got, v)
	testing.expect(t, decoder_is_empty(&d))
}

@(private)
check_u128_enc :: proc(t: ^testing.T, v: u128, want: []u8) {
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_u128(&e, v))
	check_bytes(t, encoder_bytes(&e), want)
	testing.expect_value(t, u128_encoded_len(v), len(want))
	d := decoder_init(encoder_bytes(&e))
	got, err := decode_u128(&d)
	check_no_err(t, err)
	testing.expect_value(t, got, v)
}

@(private)
check_u256_enc :: proc(t: ^testing.T, limbs: [4]u64, want: []u8) {
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_u256_limbs(&e, limbs))
	check_bytes(t, encoder_bytes(&e), want)
	testing.expect_value(t, u256_limbs_encoded_len(limbs), len(want))
	d := decoder_init(encoder_bytes(&e))
	got, err := decode_u256_limbs(&d)
	check_no_err(t, err)
	testing.expect_value(t, got, limbs)
}

@(private, require_results)
make_nested_encoder :: proc(t: ^testing.T, depth: int) -> (e: Encoder) {
	check_no_err(t, encoder_init(&e))
	marks: [128]int
	for i in 0 ..< depth {
		marks[i] = list_begin(&e)
		testing.expect(t, marks[i] >= 0)
	}
	for i := depth - 1; i >= 0; i -= 1 {
		check_no_err(t, list_end(&e, marks[i]))
	}
	return
}

@(test)
test_yellow_paper_vectors :: proc(t: ^testing.T) {
	// "dog" -> 83 64 6f 67, "" -> 80, [] -> c0.
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_string(&e, "dog"))
	check_bytes(t, encoder_bytes(&e), []u8{0x83, 'd', 'o', 'g'})
	encoder_reset(&e)
	check_no_err(t, encode_string(&e, ""))
	check_bytes(t, encoder_bytes(&e), []u8{0x80})
	encoder_reset(&e)
	mark := list_begin(&e)
	testing.expect(t, mark >= 0)
	check_no_err(t, list_end(&e, mark))
	check_bytes(t, encoder_bytes(&e), []u8{0xc0})
	// ["cat", "dog"] -> c8 83 63 61 74 83 64 6f 67.
	encoder_reset(&e)
	outer := list_begin(&e)
	check_no_err(t, encode_string(&e, "cat"))
	check_no_err(t, encode_string(&e, "dog"))
	check_no_err(t, list_end(&e, outer))
	check_bytes(t, encoder_bytes(&e), []u8{0xc8, 0x83, 'c', 'a', 't', 0x83, 'd', 'o', 'g'})
	check_no_err(t, validate(encoder_bytes(&e)))
}

@(test)
test_nested_empty_lists :: proc(t: ^testing.T) {
	// [ [], [[]], [ [], [[]] ] ] -> c7 c0 c1 c0 c3 c0 c1 c0.
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	outer := list_begin(&e)
	a := list_begin(&e)
	check_no_err(t, list_end(&e, a))
	b := list_begin(&e)
	b_inner := list_begin(&e)
	check_no_err(t, list_end(&e, b_inner))
	check_no_err(t, list_end(&e, b))
	c := list_begin(&e)
	c_a := list_begin(&e)
	check_no_err(t, list_end(&e, c_a))
	c_b := list_begin(&e)
	c_b_inner := list_begin(&e)
	check_no_err(t, list_end(&e, c_b_inner))
	check_no_err(t, list_end(&e, c_b))
	check_no_err(t, list_end(&e, c))
	check_no_err(t, list_end(&e, outer))
	check_bytes(t, encoder_bytes(&e), []u8{0xc7, 0xc0, 0xc1, 0xc0, 0xc3, 0xc0, 0xc1, 0xc0})
	check_no_err(t, validate(encoder_bytes(&e)))
}

@(test)
test_long_string_vector :: proc(t: ^testing.T) {
	// The 56-byte Yellow Paper string uses the long form b8 38.
	s := "Lorem ipsum dolor sit amet, consectetur adipisicing elit"
	testing.expect_value(t, len(s), 56)
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_string(&e, s))
	got := encoder_bytes(&e)
	testing.expect_value(t, len(got), 58)
	testing.expect_value(t, got[0], u8(0xb8))
	testing.expect_value(t, got[1], u8(0x38))
	check_bytes(t, got[2:], transmute([]u8)s)
	check_no_err(t, validate(got))
	d := decoder_init(got)
	str, err := decode_string(&d)
	check_no_err(t, err)
	testing.expect_value(t, str, s)
}

@(test)
test_string_boundaries :: proc(t: ^testing.T) {
	// 55-byte string: short form (header 0xb7, total 56).
	// 56-byte string: long form (header b8 38, total 58).
	for n in 0 ..< 300 {
		data: [300]u8
		fill_bytes(data[:n], 'a')
		e: Encoder
		check_no_err(t, encoder_init(&e))
		check_no_err(t, encode_bytes(&e, data[:n]))
		got := encoder_bytes(&e)
		testing.expect_value(t, len(got), bytes_encoded_len(data[:n]))
		if n == 0 {
			check_bytes(t, got, []u8{0x80})
		}
		if n == 1 {
			check_bytes(t, got, []u8{'a'})
		}
		if n == 55 {
			testing.expect_value(t, got[0], u8(0xb7))
			testing.expect_value(t, len(got), 56)
		}
		if n == 56 {
			testing.expect_value(t, got[0], u8(0xb8))
			testing.expect_value(t, got[1], u8(0x38))
		}
		if n == 255 {
			testing.expect_value(t, got[0], u8(0xb8))
			testing.expect_value(t, got[1], u8(0xff))
		}
		if n == 256 {
			testing.expect_value(t, got[0], u8(0xb9))
			testing.expect_value(t, got[1], u8(0x01))
			testing.expect_value(t, got[2], u8(0x00))
			testing.expect_value(t, len(got), 259)
		}
		check_no_err(t, validate(got))
		d := decoder_init(got)
		back, derr := decode_bytes(&d)
		check_no_err(t, derr)
		check_bytes(t, back, data[:n])
		encoder_destroy(&e)
	}
}

@(test)
test_single_byte_strings :: proc(t: ^testing.T) {
	// Bytes below 0x80 encode as themselves (including 0x00); 0x80 and above
	// need the 0x81 prefix form.
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_bytes(&e, []u8{0x00}))
	check_bytes(t, encoder_bytes(&e), []u8{0x00})
	encoder_reset(&e)
	check_no_err(t, encode_bytes(&e, []u8{0x7f}))
	check_bytes(t, encoder_bytes(&e), []u8{0x7f})
	encoder_reset(&e)
	check_no_err(t, encode_bytes(&e, []u8{0x80}))
	check_bytes(t, encoder_bytes(&e), []u8{0x81, 0x80})
	d := decoder_init(encoder_bytes(&e))
	got, err := decode_bytes(&d)
	check_no_err(t, err)
	check_bytes(t, got, []u8{0x80})
}

@(test)
test_integer_vectors :: proc(t: ^testing.T) {
	check_u64_enc(t, 0, []u8{0x80})
	check_u64_enc(t, 1, []u8{0x01})
	check_u64_enc(t, 15, []u8{0x0f})
	check_u64_enc(t, 127, []u8{0x7f})
	check_u64_enc(t, 128, []u8{0x81, 0x80})
	check_u64_enc(t, 255, []u8{0x81, 0xff})
	check_u64_enc(t, 256, []u8{0x82, 0x01, 0x00})
	check_u64_enc(t, 1024, []u8{0x82, 0x04, 0x00})
	check_u64_enc(t, 0x0102030405060708, []u8{0x88, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08})
	max_u64: u64 = 0xFFFF_FFFF_FFFF_FFFF
	check_u64_enc(t, max_u64, []u8{0x88, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff})
	// Narrower widths share the integer encoding.
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_u8(&e, 0))
	check_bytes(t, encoder_bytes(&e), []u8{0x80})
	encoder_reset(&e)
	check_no_err(t, encode_u8(&e, 255))
	check_bytes(t, encoder_bytes(&e), []u8{0x81, 0xff})
	encoder_reset(&e)
	check_no_err(t, encode_u16(&e, 0x0102))
	check_bytes(t, encoder_bytes(&e), []u8{0x82, 0x01, 0x02})
	encoder_reset(&e)
	check_no_err(t, encode_u32(&e, 1024))
	check_bytes(t, encoder_bytes(&e), []u8{0x82, 0x04, 0x00})
	d := decoder_init([]u8{0x82, 0x01, 0x02})
	v16, err := decode_u16(&d)
	check_no_err(t, err)
	testing.expect_value(t, v16, u16(0x0102))
}

@(test)
test_u128_vectors :: proc(t: ^testing.T) {
	check_u128_enc(t, 0, []u8{0x80})
	check_u128_enc(t, 1, []u8{0x01})
	check_u128_enc(t, 128, []u8{0x81, 0x80})
	max_u128: u128 = 0xFFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF
	want_max := []u8{0x90, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	check_u128_enc(t, max_u128, want_max)
	two64: u128 = u128(1) << 64
	check_u128_enc(t, two64, []u8{0x89, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})
}

@(test)
test_u256_vectors :: proc(t: ^testing.T) {
	check_u256_enc(t, [4]u64{0, 0, 0, 0}, []u8{0x80})
	check_u256_enc(t, [4]u64{1, 0, 0, 0}, []u8{0x01})
	check_u256_enc(t, [4]u64{127, 0, 0, 0}, []u8{0x7f})
	check_u256_enc(t, [4]u64{128, 0, 0, 0}, []u8{0x81, 0x80})
	check_u256_enc(t, [4]u64{255, 0, 0, 0}, []u8{0x81, 0xff})
	check_u256_enc(t, [4]u64{0, 1, 0, 0}, []u8{0x89, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})
	want_max: [33]u8
	want_max[0] = 0xa0
	fill_bytes(want_max[1:], 0xff)
	check_u256_enc(t, [4]u64{0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}, want_max[:])
	top := [4]u64{0, 0, 0, 0x8000_0000_0000_0000}
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_u256_limbs(&e, top))
	got := encoder_bytes(&e)
	testing.expect_value(t, len(got), 33)
	testing.expect_value(t, got[0], u8(0xa0))
	testing.expect_value(t, got[1], u8(0x80))
}

@(test)
test_bool_codec :: proc(t: ^testing.T) {
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_bool(&e, false))
	check_bytes(t, encoder_bytes(&e), []u8{0x80})
	encoder_reset(&e)
	check_no_err(t, encode_bool(&e, true))
	check_bytes(t, encoder_bytes(&e), []u8{0x01})
	d := decoder_init([]u8{0x80, 0x01})
	f, ferr := decode_bool(&d)
	check_no_err(t, ferr)
	testing.expect(t, !f)
	tr, terr := decode_bool(&d)
	check_no_err(t, terr)
	testing.expect(t, tr)
	// 0x00, 0x02, and multi-byte payloads are not bools; the cursor stays.
	bad_inputs := [][]u8{{0x00}, {0x02}, {0x82, 0x01, 0x00}}
	for bad in bad_inputs {
		bd := decoder_init(bad)
		_, berr := decode_bool(&bd)
		check_err(t, berr, .Non_Canonical_Int)
		testing.expect_value(t, bd.pos, 0)
	}
	ld := decoder_init([]u8{0xc0})
	_, lerr := decode_bool(&ld)
	check_err(t, lerr, .Unexpected_List)
}

@(test)
test_list_header_boundaries :: proc(t: ^testing.T) {
	// Exactly 55, 56, and >255 payload bytes via both list styles.
	cases := []struct{payload: int}{
		{0},
		{55},
		{56},
		{255},
		{256},
		{259},
	}
	for tc in cases {
		// One string item whose encoded size is tc.payload: a payload of
		// 0 means an empty list instead.
		e_hdr: Encoder
		check_no_err(t, encoder_init(&e_hdr))
		e_open: Encoder
		check_no_err(t, encoder_init(&e_open))
		if tc.payload == 0 {
			check_no_err(t, encode_list_header(&e_hdr, 0))
			mark := list_begin(&e_open)
			check_no_err(t, list_end(&e_open, mark))
		} else {
			// Build the item first to learn its true encoded length, then
			// size the list payload from that measurement.
			e_item: Encoder
			check_no_err(t, encoder_init(&e_item))
			data: [512]u8
			fill_bytes(data[:], 'a')
			// Pick a string length whose encoding lands on tc.payload
			// where possible; otherwise use the measured length.
			str_len := tc.payload - 1
			if tc.payload >= 57 {
				str_len = tc.payload - 2
			}
			if tc.payload >= 258 {
				str_len = tc.payload - 3
			}
			check_no_err(t, encode_bytes(&e_item, data[:str_len]))
			measured := len(encoder_bytes(&e_item))
			check_no_err(t, encode_list_header(&e_hdr, measured))
			check_no_err(t, encode_raw(&e_hdr, encoder_bytes(&e_item)))
			mark := list_begin(&e_open)
			check_no_err(t, encode_bytes(&e_open, data[:str_len]))
			check_no_err(t, list_end(&e_open, mark))
			testing.expect_value(t, measured, tc.payload)
			encoder_destroy(&e_item)
		}
		check_bytes(t, encoder_bytes(&e_hdr), encoder_bytes(&e_open))
		check_no_err(t, validate(encoder_bytes(&e_hdr)))
		testing.expect_value(t, len(encoder_bytes(&e_open)), list_header_len(tc.payload) + tc.payload)
		encoder_destroy(&e_hdr)
		encoder_destroy(&e_open)
	}
	// Spot-check the long-form list prefixes at the boundaries.
	testing.expect_value(t, list_header_len(0), 1)
	testing.expect_value(t, list_header_len(55), 1)
	testing.expect_value(t, list_header_len(56), 2)
	testing.expect_value(t, list_header_len(255), 2)
	testing.expect_value(t, list_header_len(256), 3)
	testing.expect_value(t, list_header_len(-1), 0)
}

@(test)
test_header_codec :: proc(t: ^testing.T) {
	out: [9]u8
	n, err := header_encode_buf(Header{is_list = false, payload_len = 0}, out[:])
	check_no_err(t, err)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, out[0], u8(0x80))
	n, err = header_encode_buf(Header{is_list = false, payload_len = 3}, out[:])
	check_no_err(t, err)
	testing.expect_value(t, out[0], u8(0x83))
	n, err = header_encode_buf(Header{is_list = true, payload_len = 55}, out[:])
	check_no_err(t, err)
	testing.expect_value(t, out[0], u8(0xf7))
	n, err = header_encode_buf(Header{is_list = true, payload_len = 56}, out[:])
	check_no_err(t, err)
	testing.expect_value(t, n, 2)
	check_bytes(t, out[:n], []u8{0xf8, 0x38})
	n, err = header_encode_buf(Header{is_list = false, payload_len = 256}, out[:])
	check_no_err(t, err)
	check_bytes(t, out[:n], []u8{0xb9, 0x01, 0x00})
	_, err = header_encode_buf(Header{is_list = false, payload_len = 56}, out[:1])
	check_err(t, err, .Buffer_Too_Small)
	_, err = header_encode_buf(Header{is_list = false, payload_len = -1}, out[:])
	check_err(t, err, .Length_Overflow)
	h, consumed, derr := header_decode([]u8{0x83, 'd', 'o', 'g'})
	check_no_err(t, derr)
	testing.expect(t, !h.is_list)
	testing.expect_value(t, h.payload_len, 3)
	testing.expect_value(t, consumed, 1)
	h, consumed, derr = header_decode([]u8{0x00})
	check_no_err(t, derr)
	testing.expect_value(t, h.payload_len, 1)
	testing.expect_value(t, consumed, 1)
	long_input: [259]u8
	long_input[0] = 0xb9
	long_input[1] = 0x01
	long_input[2] = 0x00
	fill_bytes(long_input[3:], 'a')
	h, consumed, derr = header_decode(long_input[:])
	check_no_err(t, derr)
	testing.expect_value(t, h.payload_len, 256)
	testing.expect_value(t, consumed, 3)
}

@(test)
test_length_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, bytes_encoded_len({}), 1)
	testing.expect_value(t, bytes_encoded_len([]u8{'d', 'o', 'g'}), 4)
	testing.expect_value(t, bytes_encoded_len([]u8{0x00}), 1)
	testing.expect_value(t, bytes_encoded_len([]u8{0x80}), 2)
	testing.expect_value(t, u64_encoded_len(0), 1)
	testing.expect_value(t, u64_encoded_len(127), 1)
	testing.expect_value(t, u64_encoded_len(128), 2)
	testing.expect_value(t, u64_encoded_len(255), 2)
	testing.expect_value(t, u64_encoded_len(256), 3)
	testing.expect_value(t, u64_encoded_len(0xFFFF_FFFF_FFFF_FFFF), 9)
	testing.expect_value(t, u128_encoded_len(0), 1)
	testing.expect_value(t, u128_encoded_len(0xFFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF), 17)
	testing.expect_value(t, u256_limbs_encoded_len([4]u64{0, 0, 0, 0}), 1)
	testing.expect_value(t, u256_limbs_encoded_len([4]u64{1, 0, 0, 0}), 1)
	testing.expect_value(t, u256_limbs_encoded_len([4]u64{0xFFFF_FFFF_FFFF_FFFF, 0, 0, 0}), 9)
	data55: [55]u8
	testing.expect_value(t, bytes_encoded_len(data55[:]), 56)
	data56: [56]u8
	testing.expect_value(t, bytes_encoded_len(data56[:]), 58)
	data256: [256]u8
	testing.expect_value(t, bytes_encoded_len(data256[:]), 259)
}

@(test)
test_canonical_rejections :: proc(t: ^testing.T) {
	// Non-canonical single byte: 0x81 <b<0x80>.
	single_bad := [][]u8{{0x81, 0x00}, {0x81, 0x7f}}
	for input in single_bad {
		_, _, err := header_decode(input)
		check_err(t, err, .Non_Canonical_Single_Byte)
		check_err(t, validate(input), .Non_Canonical_Single_Byte)
	}
	// Long form for a 55-byte string payload.
	long55: [57]u8
	long55[0] = 0xb8
	long55[1] = 0x37
	fill_bytes(long55[2:], 'a')
	_, _, err := header_decode(long55[:])
	check_err(t, err, .Non_Canonical_Size)
	check_err(t, validate(long55[:]), .Non_Canonical_Size)
	// Long form for a 55-byte list payload.
	long_list55: [57]u8
	long_list55[0] = 0xf8
	long_list55[1] = 0x37
	fill_bytes(long_list55[2:], 0xc0)
	_, _, lerr := header_decode(long_list55[:])
	check_err(t, lerr, .Non_Canonical_Size)
	// Leading zero in the length-of-length.
	lead_zero: [59]u8
	lead_zero[0] = 0xb9
	lead_zero[1] = 0x00
	lead_zero[2] = 0x38
	fill_bytes(lead_zero[3:], 'a')
	_, _, zerr := header_decode(lead_zero[:])
	check_err(t, zerr, .Non_Canonical_Size)
	_, _, zerr2 := header_decode([]u8{0xb8, 0x00})
	check_err(t, zerr2, .Non_Canonical_Size)
	// Truncated prefixes.
	_, _, terr := header_decode({})
	check_err(t, terr, .Input_Too_Short)
	_, _, terr = header_decode([]u8{0xb8})
	check_err(t, terr, .Input_Too_Short)
	_, _, terr = header_decode([]u8{0xb9, 0x01})
	check_err(t, terr, .Input_Too_Short)
	check_err(t, validate({}), .Input_Too_Short)
	// Payload longer than the remaining input.
	_, _, perr := header_decode([]u8{0x83, 'd', 'o'})
	check_err(t, perr, .Length_Overflow)
	// Huge 8-byte length prefix overflowing int.
	huge := []u8{0xbf, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	_, _, herr := header_decode(huge)
	check_err(t, herr, .Length_Overflow)
	huge_list := []u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	_, _, herr = header_decode(huge_list)
	check_err(t, herr, .Length_Overflow)
	// Non-canonical integer payloads nested in a list fail validation too.
	check_err(t, validate([]u8{0xc2, 0x81, 0x00}), .Non_Canonical_Single_Byte)
	// A child payload overrunning its parent list is rejected.
	check_err(t, validate([]u8{0xc3, 0x83, 'd', 'o'}), .Length_Overflow)
}

@(test)
test_int_canonicality :: proc(t: ^testing.T) {
	// 0x00 as an integer is Non_Canonical_Int; as bytes it is [0x00].
	d := decoder_init([]u8{0x00})
	_, err := decode_u64(&d)
	check_err(t, err, .Non_Canonical_Int)
	testing.expect_value(t, d.pos, 0)
	b, berr := decode_bytes(&d)
	check_no_err(t, berr)
	check_bytes(t, b, []u8{0x00})
	// Leading zero byte in a multi-byte integer.
	d2 := decoder_init([]u8{0x82, 0x00, 0x01})
	_, err2 := decode_u64(&d2)
	check_err(t, err2, .Non_Canonical_Int)
	testing.expect_value(t, d2.pos, 0)
	// The same bytes decode fine as a byte string.
	b2, berr2 := decode_bytes(&d2)
	check_no_err(t, berr2)
	check_bytes(t, b2, []u8{0x00, 0x01})
	// Canonical wins over overflow: a leading zero is reported first even
	// when the payload is also too wide for the target.
	d3 := decoder_init([]u8{0x82, 0x00, 0x01})
	_, err3 := decode_u8(&d3)
	check_err(t, err3, .Non_Canonical_Int)
	// Genuine overflows (no leading zero) report Int_Overflow.
	d4 := decoder_init([]u8{0x82, 0x01, 0x00})
	_, err4 := decode_u8(&d4)
	check_err(t, err4, .Int_Overflow)
	big9 := []u8{0x89, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00}
	d5 := decoder_init(big9)
	_, err5 := decode_u64(&d5)
	check_err(t, err5, .Int_Overflow)
	big17: [18]u8
	big17[0] = 0x91
	fill_bytes(big17[1:], 0xff)
	big17[1] = 0x01
	d6 := decoder_init(big17[:])
	_, err6 := decode_u128(&d6)
	check_err(t, err6, .Int_Overflow)
	big33: [34]u8
	big33[0] = 0xa1
	fill_bytes(big33[1:], 0xff)
	big33[1] = 0x01
	d7 := decoder_init(big33[:])
	_, err7 := decode_u256_limbs(&d7)
	check_err(t, err7, .Int_Overflow)
	// Lists are not integers.
	d8 := decoder_init([]u8{0xc0})
	_, err8 := decode_u64(&d8)
	check_err(t, err8, .Unexpected_List)
}

@(test)
test_unexpected_kinds :: proc(t: ^testing.T) {
	d := decoder_init([]u8{0xc0})
	_, err := decode_bytes(&d)
	check_err(t, err, .Unexpected_List)
	testing.expect_value(t, d.pos, 0)
	d2 := decoder_init([]u8{0x80})
	_, err2 := decode_list(&d2)
	check_err(t, err2, .Unexpected_String)
	testing.expect_value(t, d2.pos, 0)
	d3 := decoder_init([]u8{0x83, 'd', 'o', 'g'})
	_, err3 := decode_list(&d3)
	check_err(t, err3, .Unexpected_String)
}

@(test)
test_decode_fixed :: proc(t: ^testing.T) {
	addr: [20]u8
	for i in 0 ..< 20 {
		addr[i] = u8(i + 1)
	}
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, encode_bytes(&e, addr[:]))
	d := decoder_init(encoder_bytes(&e))
	out: [20]u8
	check_no_err(t, decode_fixed(&d, out[:]))
	testing.expect_value(t, out, addr)
	testing.expect(t, decoder_is_empty(&d))
	// Shorter and longer payloads are exact-length mismatches.
	short := decoder_init(encoder_bytes(&e))
	small: [19]u8
	check_err(t, decode_fixed(&short, small[:]), .Length_Overflow)
	testing.expect_value(t, short.pos, 0)
	big: [21]u8
	check_err(t, decode_fixed(&short, big[:]), .Length_Overflow)
	// A list is never a fixed byte string.
	ld := decoder_init([]u8{0xc0})
	check_err(t, decode_fixed(&ld, out[:]), .Unexpected_List)
}

@(test)
test_zero_copy_cursor :: proc(t: ^testing.T) {
	input := []u8{0xc8, 0x83, 'c', 'a', 't', 0x83, 'd', 'o', 'g', 0x21}
	d := decoder_init(input)
	child, err := decode_list(&d)
	check_no_err(t, err)
	testing.expect_value(t, child.depth, 1)
	testing.expect_value(t, len(child.data), 8)
	testing.expect_value(t, decoder_remaining(&d)[0], u8(0x21))
	s1, serr := decode_string(&child)
	check_no_err(t, serr)
	testing.expect_value(t, s1, "cat")
	// The string view aliases the input bytes (no copy).
	testing.expect(t, raw_data(s1) == raw_data(input[2:]))
	b2, berr := decode_bytes(&child)
	check_no_err(t, berr)
	check_bytes(t, b2, []u8{'d', 'o', 'g'})
	testing.expect(t, raw_data(b2) == raw_data(input[6:]))
	testing.expect(t, decoder_is_empty(&child))
	// Parent resumes right after the list payload.
	s3, serr3 := decode_string(&d)
	check_no_err(t, serr3)
	testing.expect_value(t, s3, "!")
	testing.expect(t, decoder_is_empty(&d))
}

@(test)
test_decode_header_advances :: proc(t: ^testing.T) {
	d := decoder_init([]u8{0x83, 'd', 'o', 'g'})
	h, err := decode_header(&d)
	check_no_err(t, err)
	testing.expect(t, !h.is_list)
	testing.expect_value(t, h.payload_len, 3)
	testing.expect_value(t, d.pos, 1)
	check_bytes(t, decoder_remaining(&d), []u8{'d', 'o', 'g'})
}

@(test)
test_decode_raw_item :: proc(t: ^testing.T) {
	input := []u8{0x83, 'd', 'o', 'g', 0xc0, 0x01}
	d := decoder_init(input)
	raw1, err := decode_raw_item(&d)
	check_no_err(t, err)
	check_bytes(t, raw1, []u8{0x83, 'd', 'o', 'g'})
	raw2, err2 := decode_raw_item(&d)
	check_no_err(t, err2)
	check_bytes(t, raw2, []u8{0xc0})
	raw3, err3 := decode_raw_item(&d)
	check_no_err(t, err3)
	check_bytes(t, raw3, []u8{0x01})
	testing.expect(t, decoder_is_empty(&d))
	_, err4 := decode_raw_item(&d)
	check_err(t, err4, .Input_Too_Short)
}

@(test)
test_validate_trailing_and_empty :: proc(t: ^testing.T) {
	check_err(t, validate({}), .Input_Too_Short)
	check_err(t, validate([]u8{0x83, 'd', 'o', 'g', 0x00}), .Trailing_Bytes)
	check_err(t, validate([]u8{0xc0, 0xc0}), .Trailing_Bytes)
	check_no_err(t, validate([]u8{0x00}))
	check_no_err(t, validate([]u8{0x80}))
	check_no_err(t, validate([]u8{0xc0}))
}

@(test)
test_depth_limits :: proc(t: ^testing.T) {
	e64 := make_nested_encoder(t, 64)
	defer encoder_destroy(&e64)
	check_no_err(t, validate(encoder_bytes(&e64)))
	e65 := make_nested_encoder(t, 65)
	defer encoder_destroy(&e65)
	check_err(t, validate(encoder_bytes(&e65)), .Max_Depth_Exceeded)
	// Iterative decode_list agrees with validate at the boundary.
	d := decoder_init(encoder_bytes(&e64))
	for _ in 0 ..< 64 {
		child, err := decode_list(&d)
		check_no_err(t, err)
		d = child
	}
	testing.expect_value(t, d.depth, 64)
	d65 := decoder_init(encoder_bytes(&e65))
	for _ in 0 ..< 64 {
		child, err := decode_list(&d65)
		check_no_err(t, err)
		d65 = child
	}
	_, err65 := decode_list(&d65)
	check_err(t, err65, .Max_Depth_Exceeded)
}

@(test)
test_alloc_helpers :: proc(t: ^testing.T) {
	dog, derr := encode_bytes_alloc(transmute([]u8)string("dog"))
	check_no_err(t, derr)
	defer delete(dog)
	check_bytes(t, dog, []u8{0x83, 'd', 'o', 'g'})
	num, nerr := encode_u64_alloc(1024)
	check_no_err(t, nerr)
	defer delete(num)
	check_bytes(t, num, []u8{0x82, 0x04, 0x00})
	zero, zerr := encode_u64_alloc(0)
	check_no_err(t, zerr)
	defer delete(zero)
	check_bytes(t, zero, []u8{0x80})
	cat, cerr := encode_bytes_alloc(transmute([]u8)string("cat"))
	check_no_err(t, cerr)
	defer delete(cat)
	items := [][]u8{cat, dog}
	list, lerr := encode_list_items_alloc(items)
	check_no_err(t, lerr)
	defer delete(list)
	check_bytes(t, list, []u8{0xc8, 0x83, 'c', 'a', 't', 0x83, 'd', 'o', 'g'})
	check_no_err(t, validate(list))
	empty_list, elerr := encode_list_items_alloc(nil)
	check_no_err(t, elerr)
	defer delete(empty_list)
	check_bytes(t, empty_list, []u8{0xc0})
}

@(test)
test_encoder_reuse_and_errors :: proc(t: ^testing.T) {
	e: Encoder
	check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	check_no_err(t, encode_raw(&e, []u8{0x83, 'd', 'o', 'g'}))
	check_bytes(t, encoder_bytes(&e), []u8{0x83, 'd', 'o', 'g'})
	encoder_reset(&e)
	testing.expect_value(t, len(encoder_bytes(&e)), 0)
	check_no_err(t, encode_u64(&e, 15))
	check_bytes(t, encoder_bytes(&e), []u8{0x0f})
	// Invalid arguments map onto the nearest Error cases.
	check_err(t, encode_list_header(&e, -1), .Length_Overflow)
	check_err(t, list_end(&e, -1), .Alloc_Failed)
	check_err(t, list_end(&e, 9999), .Buffer_Too_Small)
	check_err(t, encode_bytes(nil, []u8{0x01}), .Alloc_Failed)
	testing.expect_value(t, list_begin(nil), -1)
	// The zero-value encoder works with the context allocator.
	z: Encoder
	defer encoder_destroy(&z)
	check_no_err(t, encode_string(&z, "cat"))
	check_bytes(t, encoder_bytes(&z), []u8{0x83, 'c', 'a', 't'})
}

@(test)
test_sequence_decoding :: proc(t: ^testing.T) {
	e: Encoder
	check_no_err(t, encoder_init(&e, 32))
	defer encoder_destroy(&e)
	check_no_err(t, encode_u64(&e, 1024))
	check_no_err(t, encode_bool(&e, true))
	check_no_err(t, encode_string(&e, "dog"))
	data := encoder_bytes(&e)
	d := decoder_init(data)
	v, verr := decode_u64(&d)
	check_no_err(t, verr)
	testing.expect_value(t, v, u64(1024))
	b, berr := decode_bool(&d)
	check_no_err(t, berr)
	testing.expect(t, b)
	s, serr := decode_string(&d)
	check_no_err(t, serr)
	testing.expect_value(t, s, "dog")
	testing.expect(t, decoder_is_empty(&d))
}

@(test)
test_hardening_encode_list_items_overflow_rejected :: proc(t: ^testing.T) {
	dummy: u8 = 0
	huge := ([^]u8)(&dummy)[:max(int)]
	items := [1][]u8{huge}
	out, err := encode_list_items_alloc(items[:])
	hard_check_err(t, err, .Length_Overflow)
	testing.expect(t, out == nil)
}
