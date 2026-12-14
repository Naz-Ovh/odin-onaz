// Tests for the low-level proto3 wire codec: protobuf.dev encoding-spec
// examples, zigzag and sign-extension edges, fixed/float wire types,
// packed fields, unknown-field skipping, nested-message backfill, and
// the strict rejection cases (truncation, field 0, varints over 10
// bytes, invalid wire types, length overflow, depth bombs), plus
// non-minimal varints accepted by default and rejected in strict mode
// and .proto-reserved field numbers accepted on the wire.
package protobuf

import "core:testing"

@(private, require_results)
t_bytes_eq :: proc(a, b: []u8) -> bool {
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
t_check_bytes :: proc(t: ^testing.T, got, want: []u8) {
	testing.expectf(t, t_bytes_eq(got, want), "bytes mismatch: got %v want %v", got, want)
}

@(private)
t_check_err :: proc(t: ^testing.T, got, want: Error) {
	testing.expectf(t, got == want, "error mismatch: got %v want %v", got, want)
}

@(private)
t_check_no_err :: proc(t: ^testing.T, got: Error) {
	testing.expectf(t, got == .None, "unexpected error: got %v want None", got)
}

// t_encode runs fn against a fresh encoder and returns a copy of the
// bytes (the caller deletes it).
@(private, require_results)
t_encode :: proc(t: ^testing.T, fn: proc(e: ^Encoder) -> Error) -> []u8 {
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	t_check_no_err(t, fn(&e))
	src := encoder_bytes(&e)
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

@(private, require_results)
t_enc_uint150 :: proc(e: ^Encoder) -> Error {
	return put_uint64(e, 1, 150)
}

@(private, require_results)
t_enc_testing :: proc(e: ^Encoder) -> Error {
	return put_string(e, 2, "testing")
}

@(private, require_results)
t_enc_packed :: proc(e: ^Encoder) -> Error {
	return put_packed_uint32(e, 4, []u32{3, 270, 86942})
}

@(test)
test_spec_varint_example :: proc(t: ^testing.T) {
	// protobuf.dev Encoding: field 1, varint 150 -> 08 96 01.
	got := t_encode(t, t_enc_uint150)
	defer delete(got)
	t_check_bytes(t, got, []u8{0x08, 0x96, 0x01})
	d := decoder_init(got)
	field, wire, ok, err := next_field(&d)
	t_check_no_err(t, err)
	testing.expect(t, ok)
	testing.expect_value(t, field, u32(1))
	testing.expect_value(t, wire, Wire_Type.Varint)
	v, verr := get_uint64(&d)
	t_check_no_err(t, verr)
	testing.expect_value(t, v, u64(150))
	testing.expect(t, decoder_is_empty(&d))
	testing.expect_value(t, tag_len(1, .Varint), 1)
	testing.expect_value(t, varint_len(150), 2)
}

@(test)
test_spec_string_example :: proc(t: ^testing.T) {
	// protobuf.dev Encoding: field 2, "testing" -> 12 07 74..67.
	got := t_encode(t, t_enc_testing)
	defer delete(got)
	t_check_bytes(t, got, []u8{0x12, 0x07, 't', 'e', 's', 't', 'i', 'n', 'g'})
	d := decoder_init(got)
	_, _, ok, err := next_field(&d)
	t_check_no_err(t, err)
	testing.expect(t, ok)
	s, serr := get_string(&d)
	t_check_no_err(t, serr)
	testing.expect_value(t, s, "testing")
}

@(test)
test_spec_packed_example :: proc(t: ^testing.T) {
	// protobuf.dev Encoding: field 4 packed -> 22 06 03 8e 02 9e a7 05.
	got := t_encode(t, t_enc_packed)
	defer delete(got)
	t_check_bytes(t, got, []u8{0x22, 0x06, 0x03, 0x8e, 0x02, 0x9e, 0xa7, 0x05})
	d := decoder_init(got)
	field, wire, ok, err := next_field(&d)
	t_check_no_err(t, err)
	testing.expect(t, ok)
	testing.expect_value(t, field, u32(4))
	testing.expect_value(t, wire, Wire_Type.Len)
	sub, serr := sub_decoder(&d)
	t_check_no_err(t, serr)
	want := []u64{3, 270, 86942}
	idx := 0
	for !decoder_is_empty(&sub) {
		v, verr := packed_read_varint(&sub)
		t_check_no_err(t, verr)
		testing.expect_value(t, v, want[idx])
		idx += 1
	}
	testing.expect_value(t, idx, 3)
}

@(test)
test_int32_negative_ten_bytes :: proc(t: ^testing.T) {
	// int32 -1 sign-extends: tag + ten varint bytes (ff x9, 01).
	got := t_encode(t, proc(e: ^Encoder) -> Error { return put_int32(e, 1, -1) })
	defer delete(got)
	t_check_bytes(t, got, []u8{0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01})
	neg_one: i64 = -1
	testing.expect_value(t, varint_len(u64(neg_one)), 10)
	d := decoder_init(got)
	_, _, ok, err := next_field(&d)
	t_check_no_err(t, err)
	testing.expect(t, ok)
	v, verr := get_int32(&d)
	t_check_no_err(t, verr)
	testing.expect_value(t, v, i32(-1))
	// int64 -2 round-trips the same way.
	got64 := t_encode(t, proc(e: ^Encoder) -> Error { return put_int64(e, 3, -2) })
	defer delete(got64)
	d64 := decoder_init(got64)
	_, _, ok64, err64 := next_field(&d64)
	t_check_no_err(t, err64)
	testing.expect(t, ok64)
	v64, verr64 := get_int64(&d64)
	t_check_no_err(t, verr64)
	testing.expect_value(t, v64, i64(-2))
}

@(test)
test_zigzag_edges :: proc(t: ^testing.T) {
	// zigzag: 0->0, -1->1, 1->2, -2->3, max->2^64-2-ish, min->2^64-1.
	cases32 := []struct {
		v:   i32,
		enc: u32,
	}{
		{0, 0},
		{-1, 1},
		{1, 2},
		{-2, 3},
		{2147483647, 4294967294},
		{-2147483648, 4294967295},
	}
	for tc in cases32 {
		testing.expect_value(t, zigzag32_encode(tc.v), tc.enc)
		testing.expect_value(t, zigzag32_decode(tc.enc), tc.v)
	}
	cases64 := []struct {
		v:   i64,
		enc: u64,
	}{
		{0, 0},
		{-1, 1},
		{1, 2},
		{-2, 3},
		{9223372036854775807, 18446744073709551614},
		{-9223372036854775808, 18446744073709551615},
	}
	for tc in cases64 {
		testing.expect_value(t, zigzag64_encode(tc.v), tc.enc)
		testing.expect_value(t, zigzag64_decode(tc.enc), tc.v)
	}
	// Wire round-trip for sint32/sint64 extremes and small values.
	e: Encoder
	t_check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	t_check_no_err(t, put_sint32(&e, 1, -2147483648))
	t_check_no_err(t, put_sint64(&e, 2, -100))
	t_check_no_err(t, put_sint64(&e, 3, 100))
	d := decoder_init(encoder_bytes(&e))
	_, _, ok1, _ := next_field(&d)
	testing.expect(t, ok1)
	s32, _ := get_sint32(&d)
	testing.expect_value(t, s32, i32(-2147483648))
	_, _, ok2, _ := next_field(&d)
	testing.expect(t, ok2)
	s64a, _ := get_sint64(&d)
	testing.expect_value(t, s64a, i64(-100))
	_, _, ok3, _ := next_field(&d)
	testing.expect(t, ok3)
	s64b, _ := get_sint64(&d)
	testing.expect_value(t, s64b, i64(100))
}

@(test)
test_fixed_and_float_wire :: proc(t: ^testing.T) {
	got := t_encode(t, proc(e: ^Encoder) -> Error {
		if err := put_fixed32(e, 1, 0x01020304); err != .None {
			return err
		}
		if err := put_double(e, 2, 1.0); err != .None {
			return err
		}
		if err := put_float(e, 3, -2.5); err != .None {
			return err
		}
		if err := put_sfixed64(e, 4, -3); err != .None {
			return err
		}
		return put_sfixed32(e, 5, -4)
	})
	defer delete(got)
	want := []u8{
		0x0d, 0x04, 0x03, 0x02, 0x01,
		0x11, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf0, 0x3f,
		0x1d, 0x00, 0x00, 0x20, 0xc0,
		0x21, 0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0x2d, 0xfc, 0xff, 0xff, 0xff,
	}
	t_check_bytes(t, got, want)
	d := decoder_init(got)
	_, wire1, ok1, _ := next_field(&d)
	testing.expect(t, ok1)
	testing.expect_value(t, wire1, Wire_Type.I32)
	fx, _ := get_fixed32(&d)
	testing.expect_value(t, fx, u32(0x01020304))
	_, wire2, ok2, _ := next_field(&d)
	testing.expect(t, ok2)
	testing.expect_value(t, wire2, Wire_Type.I64)
	dbl, _ := get_double(&d)
	testing.expectf(t, dbl == 1.0, "double mismatch: %v", dbl)
	_, _, ok3, _ := next_field(&d)
	testing.expect(t, ok3)
	flt, _ := get_float(&d)
	testing.expectf(t, flt == -2.5, "float mismatch: %v", flt)
	_, _, ok4, _ := next_field(&d)
	testing.expect(t, ok4)
	sf64, _ := get_sfixed64(&d)
	testing.expect_value(t, sf64, i64(-3))
	_, _, ok5, _ := next_field(&d)
	testing.expect(t, ok5)
	sf32, _ := get_sfixed32(&d)
	testing.expect_value(t, sf32, i32(-4))
	testing.expect(t, decoder_is_empty(&d))
}

@(test)
test_default_omission_helpers :: proc(t: ^testing.T) {
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	// Every default is skipped: the buffer stays empty.
	t_check_no_err(t, put_uint64_field(&e, 1, 0))
	t_check_no_err(t, put_int32_field(&e, 2, 0))
	t_check_no_err(t, put_sint64_field(&e, 3, 0))
	t_check_no_err(t, put_bool_field(&e, 4, false))
	t_check_no_err(t, put_enum_field(&e, 5, 0))
	t_check_no_err(t, put_fixed32_field(&e, 6, 0))
	t_check_no_err(t, put_double_field(&e, 7, 0))
	t_check_no_err(t, put_float_field(&e, 8, 0))
	t_check_no_err(t, put_string_field(&e, 9, ""))
	t_check_no_err(t, put_bytes_field(&e, 10, nil))
	t_check_no_err(t, put_packed_uint32_field(&e, 11, nil))
	t_check_no_err(t, put_message_field(&e, 12, nil, false))
	testing.expect_value(t, len(encoder_bytes(&e)), 0)
	// Non-defaults write; a present empty message writes a zero length.
	t_check_no_err(t, put_uint64_field(&e, 1, 7))
	t_check_no_err(t, put_bool_field(&e, 4, true))
	t_check_no_err(t, put_message_field(&e, 12, nil, true))
	t_check_bytes(t, encoder_bytes(&e), []u8{0x08, 0x07, 0x20, 0x01, 0x62, 0x00})
}

@(test)
test_skip_unknown_fields :: proc(t: ^testing.T) {
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	t_check_no_err(t, put_uint64(&e, 1, 150))
	t_check_no_err(t, put_string(&e, 99, "skip me"))
	t_check_no_err(t, put_fixed64(&e, 100, 0x0102030405060708))
	t_check_no_err(t, put_string(&e, 2, "keep"))
	t_check_no_err(t, validate(encoder_bytes(&e)))
	d := decoder_init(encoder_bytes(&e))
	_, _, ok1, _ := next_field(&d)
	testing.expect(t, ok1)
	v, _ := get_uint64(&d)
	testing.expect_value(t, v, u64(150))
	f99, _, ok99, _ := next_field(&d)
	testing.expect(t, ok99)
	testing.expect_value(t, f99, u32(99))
	t_check_no_err(t, skip(&d))
	f100, _, ok100, _ := next_field(&d)
	testing.expect(t, ok100)
	testing.expect_value(t, f100, u32(100))
	t_check_no_err(t, skip(&d))
	_, _, ok2, _ := next_field(&d)
	testing.expect(t, ok2)
	s, _ := get_string(&d)
	testing.expect_value(t, s, "keep")
	testing.expect(t, decoder_is_empty(&d))
}

@(test)
test_nested_message_backfill :: proc(t: ^testing.T) {
	// Two-pass equivalence: message_begin/end must byte-match
	// put_message with a pre-encoded payload, including a payload
	// long enough to force a two-byte length varint and a shift.
	long_buf: [140]u8
	for i in 0 ..< len(long_buf) {
		long_buf[i] = 'a'
	}
	long_s := string(long_buf[:])
	// Inner payload built once, by hand.
	e_inner: Encoder
	t_check_no_err(t, encoder_init(&e_inner, 256))
	defer encoder_destroy(&e_inner)
	t_check_no_err(t, put_string(&e_inner, 2, long_s))
	inner := make([]u8, len(encoder_bytes(&e_inner)))
	copy(inner, encoder_bytes(&e_inner))
	defer delete(inner)
	// Same message via reserve-and-backfill.
	e_outer: Encoder
	t_check_no_err(t, encoder_init(&e_outer, 256))
	defer encoder_destroy(&e_outer)
	mark, berr := message_begin(&e_outer, 1)
	t_check_no_err(t, berr)
	t_check_no_err(t, put_string(&e_outer, 2, long_s))
	t_check_no_err(t, message_end(&e_outer, mark))
	outer := encoder_bytes(&e_outer)
	// Directly wrapped pre-encoded payload must match byte for byte.
	e_direct: Encoder
	t_check_no_err(t, encoder_init(&e_direct, 256))
	defer encoder_destroy(&e_direct)
	t_check_no_err(t, put_message(&e_direct, 1, inner))
	t_check_bytes(t, outer, encoder_bytes(&e_direct))
	// Inner is 143 bytes (tag + 2-byte length + 140), so the outer
	// length varint is 8f 01: the reserved byte had to shift.
	testing.expect_value(t, len(inner), 143)
	testing.expect_value(t, outer[1], u8(0x8f))
	testing.expect_value(t, outer[2], u8(0x01))
	d := decoder_init(outer)
	_, _, ok, err := next_field(&d)
	t_check_no_err(t, err)
	testing.expect(t, ok)
	sub, serr := sub_decoder(&d)
	t_check_no_err(t, serr)
	_, _, ok2, _ := next_field(&sub)
	testing.expect(t, ok2)
	s, gerr := get_string(&sub)
	t_check_no_err(t, gerr)
	testing.expect_value(t, len(s), 140)
	// Zero-copy: the string aliases the input (outer tag+len = 3,
	// inner tag+len = 3, payload at offset 6).
	testing.expect(t, raw_data(s) == raw_data(outer[6:]))
}

@(test)
test_negative_truncated :: proc(t: ^testing.T) {
	// Varint value cut mid-continuation.
	d1 := decoder_init([]u8{0x08, 0x96})
	_, _, ok1, _ := next_field(&d1)
	testing.expect(t, ok1)
	_, err1 := get_uint64(&d1)
	t_check_err(t, err1, .Truncated)
	testing.expect_value(t, d1.pos, 1)
	// Length-delimited payload shorter than its prefix promises.
	d2 := decoder_init([]u8{0x12, 0x07, 't', 'e'})
	_, _, ok2, _ := next_field(&d2)
	testing.expect(t, ok2)
	_, err2 := get_string(&d2)
	t_check_err(t, err2, .Truncated)
	// Fixed64 with only 3 bytes left.
	d3 := decoder_init([]u8{0x09, 0x01, 0x02, 0x03})
	_, _, ok3, _ := next_field(&d3)
	testing.expect(t, ok3)
	_, err3 := get_fixed64(&d3)
	t_check_err(t, err3, .Truncated)
	// Tag varint itself truncated.
	d4 := decoder_init([]u8{0x96})
	_, _, ok4, err4 := next_field(&d4)
	testing.expect(t, !ok4)
	t_check_err(t, err4, .Truncated)
	// validate agrees.
	t_check_err(t, validate([]u8{0x08, 0x96}), .Truncated)
	t_check_err(t, validate([]u8{0x12, 0x05, 'a'}), .Truncated)
}

@(test)
test_negative_field_and_wire :: proc(t: ^testing.T) {
	// Field number 0.
	d0 := decoder_init([]u8{0x00, 0x01})
	_, _, ok0, err0 := next_field(&d0)
	testing.expect(t, !ok0)
	t_check_err(t, err0, .Invalid_Field_Number)
	// Wire type 6 (invalid) and 3 (deprecated sgroup).
	d6 := decoder_init([]u8{0x0e, 0x01})
	_, _, ok6, err6 := next_field(&d6)
	testing.expect(t, !ok6)
	t_check_err(t, err6, .Invalid_Wire_Type)
	d3 := decoder_init([]u8{0x0b, 0x01})
	_, _, ok3, err3 := next_field(&d3)
	testing.expect(t, !ok3)
	t_check_err(t, err3, .Invalid_Wire_Type)
	// Field 19000 is reserved only in .proto definitions: the encoder
	// keeps rejecting it, but on the wire it is a legal field number
	// the decoder returns like any other (and a caller skips it as
	// unknown).
	e: Encoder
	t_check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	t_check_err(t, put_uint64(&e, 19000, 1), .Invalid_Field_Number)
	t_check_err(t, put_uint64(&e, 0, 1), .Invalid_Field_Number)
	t_check_err(t, put_uint64(&e, MAX_FIELD_NUMBER + 1, 1), .Invalid_Field_Number)
	t_check_err(t, put_tag(&e, 1, .Sgroup), .Invalid_Wire_Type)
	t_check_no_err(t, put_varint(&e, tag_value(19000, .Varint)))
	t_check_no_err(t, put_varint(&e, 7))
	t_check_no_err(t, put_varint(&e, tag_value(1, .Varint)))
	t_check_no_err(t, put_varint(&e, 150))
	dr := decoder_init(encoder_bytes(&e))
	fr, _, okr, errr := next_field(&dr)
	t_check_no_err(t, errr)
	testing.expect(t, okr)
	testing.expect_value(t, fr, u32(19000))
	t_check_no_err(t, skip(&dr))
	_, _, ok_after, err_after := next_field(&dr)
	t_check_no_err(t, err_after)
	testing.expect(t, ok_after)
	after_v, after_err := get_uint64(&dr)
	t_check_no_err(t, after_err)
	testing.expect_value(t, after_v, u64(150))
	testing.expect(t, decoder_is_empty(&dr))
	// Field above 2^29 - 1 on the wire.
	e2: Encoder
	t_check_no_err(t, encoder_init(&e2))
	defer encoder_destroy(&e2)
	t_check_no_err(t, put_varint(&e2, tag_value(MAX_FIELD_NUMBER + 1, .Varint)))
	t_check_no_err(t, put_varint(&e2, 1))
	dbig := decoder_init(encoder_bytes(&e2))
	_, _, okbig, errbig := next_field(&dbig)
	testing.expect(t, !okbig)
	t_check_err(t, errbig, .Invalid_Field_Number)
}

@(test)
test_negative_overlong_varint :: proc(t: ^testing.T) {
	// 150 written in four bytes instead of two: non-minimal. The
	// default decoder accepts padded varints (as protoc/upb/prost
	// readers do); strict_varint restores canonical-only decoding.
	d1 := decoder_init([]u8{0x08, 0x96, 0x81, 0x80, 0x00})
	_, _, ok1, _ := next_field(&d1)
	testing.expect(t, ok1)
	v1, err1 := get_uint64(&d1)
	t_check_no_err(t, err1)
	testing.expect_value(t, v1, u64(150))
	d1s := decoder_init([]u8{0x08, 0x96, 0x81, 0x80, 0x00})
	d1s.strict_varint = true
	_, _, ok1s, _ := next_field(&d1s)
	testing.expect(t, ok1s)
	_, err1s := get_uint64(&d1s)
	t_check_err(t, err1s, .Overlong_Varint)
	testing.expect_value(t, d1s.pos, 1)
	// Padded to the full 10 bytes (10th byte 0x00): accepted by
	// default, rejected in strict mode.
	padded10 := []u8{0x08, 0x96, 0x81, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x00}
	d10 := decoder_init(padded10)
	_, _, ok10, _ := next_field(&d10)
	testing.expect(t, ok10)
	v10, err10 := get_uint64(&d10)
	t_check_no_err(t, err10)
	testing.expect_value(t, v10, u64(150))
	d10s := decoder_init(padded10)
	d10s.strict_varint = true
	_, _, ok10s, _ := next_field(&d10s)
	testing.expect(t, ok10s)
	_, err10s := get_uint64(&d10s)
	t_check_err(t, err10s, .Overlong_Varint)
	// Strictness also covers tag and length varints, and sub-decoders
	// inherit the flag.
	dtag := decoder_init([]u8{0x88, 0x80, 0x00, 0x01})
	ftag, _, oktag, errtag := next_field(&dtag)
	t_check_no_err(t, errtag)
	testing.expect(t, oktag)
	testing.expect_value(t, ftag, u32(1))
	dtags := decoder_init([]u8{0x88, 0x80, 0x00, 0x01})
	dtags.strict_varint = true
	_, _, oktags, errtags := next_field(&dtags)
	testing.expect(t, !oktags)
	t_check_err(t, errtags, .Overlong_Varint)
	dlen := decoder_init([]u8{0x12, 0x82, 0x80, 0x00, 'a', 'b'})
	_, _, oklen, _ := next_field(&dlen)
	testing.expect(t, oklen)
	slen, errlen := get_string(&dlen)
	t_check_no_err(t, errlen)
	testing.expect_value(t, slen, "ab")
	dlens := decoder_init([]u8{0x12, 0x82, 0x80, 0x00, 'a', 'b'})
	dlens.strict_varint = true
	_, _, oklens, _ := next_field(&dlens)
	testing.expect(t, oklens)
	_, errlens := get_string(&dlens)
	t_check_err(t, errlens, .Overlong_Varint)
	// Eleven continuation bytes: overlong in both modes.
	long_input := []u8{0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01}
	d2 := decoder_init(long_input)
	_, _, ok2, _ := next_field(&d2)
	testing.expect(t, ok2)
	_, err2 := get_uint64(&d2)
	t_check_err(t, err2, .Overlong_Varint)
	d2s := decoder_init(long_input)
	d2s.strict_varint = true
	_, _, ok2s, _ := next_field(&d2s)
	testing.expect(t, ok2s)
	_, err2s := get_uint64(&d2s)
	t_check_err(t, err2s, .Overlong_Varint)
	// A 10-byte varint whose last byte exceeds 01 overflows 64 bits.
	ovf := []u8{0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x02}
	d3 := decoder_init(ovf)
	_, _, ok3, _ := next_field(&d3)
	testing.expect(t, ok3)
	_, err3 := get_uint64(&d3)
	t_check_err(t, err3, .Int_Overflow)
	// Canonical max u64 (9 x ff, 01) is accepted.
	max_ok := []u8{0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01}
	d4 := decoder_init(max_ok)
	_, _, ok4, _ := next_field(&d4)
	testing.expect(t, ok4)
	maxv, err4 := get_uint64(&d4)
	t_check_no_err(t, err4)
	testing.expect_value(t, maxv, u64(18446744073709551615))
}

@(test)
test_negative_length_overflow_and_wrong_wire :: proc(t: ^testing.T) {
	// Length prefix claiming more than the input holds.
	d1 := decoder_init([]u8{0x12, 0xff, 0xff, 0xff, 0xff, 0x0f, 'a'})
	_, _, ok1, _ := next_field(&d1)
	testing.expect(t, ok1)
	_, err1 := get_bytes(&d1)
	t_check_err(t, err1, .Truncated)
	// Length prefix that does not fit an int on this platform is
	// Length_Overflow only when it exceeds max(int); the canonical
	// 2^64-1 length must never wrap the cursor.
	huge := []u8{0x12, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01}
	d2 := decoder_init(huge)
	_, _, ok2, _ := next_field(&d2)
	testing.expect(t, ok2)
	_, err2 := get_bytes(&d2)
	testing.expect(t, err2 == .Truncated || err2 == .Length_Overflow)
	// Wire mismatch: reading a varint field as fixed64.
	e: Encoder
	t_check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	t_check_no_err(t, put_uint64(&e, 1, 5))
	d3 := decoder_init(encoder_bytes(&e))
	_, _, ok3, _ := next_field(&d3)
	testing.expect(t, ok3)
	_, err3 := get_fixed64(&d3)
	t_check_err(t, err3, .Wrong_Wire_Type)
	// Invalid UTF-8 in a string field.
	t_check_err(t, put_string(&e, 2, "\xff\xfe"), .Invalid_Utf8)
	bad_utf8 := []u8{0x12, 0x02, 0xff, 0xfe}
	d4 := decoder_init(bad_utf8)
	_, _, ok4, _ := next_field(&d4)
	testing.expect(t, ok4)
	_, err4 := get_string(&d4)
	t_check_err(t, err4, .Invalid_Utf8)
	// ...but the same bytes are fine as bytes.
	d5 := decoder_init(bad_utf8)
	_, _, ok5, _ := next_field(&d5)
	testing.expect(t, ok5)
	raw, err5 := get_bytes(&d5)
	t_check_no_err(t, err5)
	t_check_bytes(t, raw, []u8{0xff, 0xfe})
}

@(test)
test_depth_bomb :: proc(t: ^testing.T) {
	// 150 levels of field-1 messages wrapping an empty message.
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 512))
	defer encoder_destroy(&e)
	marks: [160]int
	depth := 150
	for i in 0 ..< depth {
		mark, berr := message_begin(&e, 1)
		t_check_no_err(t, berr)
		marks[i] = mark
	}
	for i := depth - 1; i >= 0; i -= 1 {
		t_check_no_err(t, message_end(&e, marks[i]))
	}
	// Descending reaches the cap: exactly MAX_DEPTH is allowed.
	d := decoder_init(encoder_bytes(&e))
	levels := 0
	got_err: Error
	for !decoder_is_empty(&d) {
		_, _, ok, nerr := next_field(&d)
		t_check_no_err(t, nerr)
		if !ok {
			break
		}
		child, serr := sub_decoder(&d)
		if serr != .None {
			got_err = serr
			break
		}
		d = child
		levels += 1
	}
	t_check_err(t, got_err, .Max_Depth_Exceeded)
	testing.expect_value(t, levels, MAX_DEPTH)
	// A bomb under the cap decodes cleanly (10 levels).
	e2: Encoder
	t_check_no_err(t, encoder_init(&e2, 64))
	defer encoder_destroy(&e2)
	marks2: [16]int
	for i in 0 ..< 10 {
		m, berr := message_begin(&e2, 1)
		t_check_no_err(t, berr)
		marks2[i] = m
	}
	for i := 9; i >= 0; i -= 1 {
		t_check_no_err(t, message_end(&e2, marks2[i]))
	}
	d2 := decoder_init(encoder_bytes(&e2))
	levels2 := 0
	for !decoder_is_empty(&d2) {
		_, _, ok, nerr := next_field(&d2)
		t_check_no_err(t, nerr)
		if !ok {
			break
		}
		child, serr := sub_decoder(&d2)
		t_check_no_err(t, serr)
		d2 = child
		levels2 += 1
	}
	testing.expect_value(t, levels2, 10)
}

@(test)
test_packed_fixed_iteration :: proc(t: ^testing.T) {
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	t_check_no_err(t, put_packed_fixed32(&e, 7, []u32{1, 0x02030405}))
	t_check_no_err(t, put_packed_double(&e, 8, []f64{1.5}))
	d := decoder_init(encoder_bytes(&e))
	_, _, ok1, _ := next_field(&d)
	testing.expect(t, ok1)
	sub1, _ := sub_decoder(&d)
	f1, _ := packed_read_fixed32(&sub1)
	testing.expect_value(t, f1, u32(1))
	f2, _ := packed_read_fixed32(&sub1)
	testing.expect_value(t, f2, u32(0x02030405))
	testing.expect(t, decoder_is_empty(&sub1))
	_, _, ok2, _ := next_field(&d)
	testing.expect(t, ok2)
	sub2, _ := sub_decoder(&d)
	dbits, derr := packed_read_fixed64(&sub2)
	t_check_no_err(t, derr)
	testing.expectf(t, transmute(f64)dbits == 1.5, "packed double mismatch: %v", transmute(f64)dbits)
	// Truncated packed fixed element.
	bad_sub := decoder_init([]u8{0x01, 0x02})
	_, berr := packed_read_fixed32(&bad_sub)
	t_check_err(t, berr, .Truncated)
	testing.expect_value(t, bad_sub.pos, 0)
}
