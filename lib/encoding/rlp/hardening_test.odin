// Hardening tests for malformed RLP inputs: canonicality, oversized
// declarations, bounded nesting, trailing bytes, deterministic fuzzing,
// and allocation-failure cleanup.
package rlp

import "base:runtime"
import "core:mem"
import "core:testing"

@(private, require_results)
hard_bytes_eq :: proc(a, b: []u8) -> bool {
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
hard_check_bytes :: proc(t: ^testing.T, got, want: []u8) {
	testing.expectf(t, hard_bytes_eq(got, want), "bytes mismatch: got %v want %v", got, want)
}

@(private)
hard_check_err :: proc(t: ^testing.T, got, want: Error) {
	testing.expectf(t, got == want, "error mismatch: got %v want %v", got, want)
}

@(private)
hard_check_no_err :: proc(t: ^testing.T, got: Error) {
	testing.expectf(t, got == .None, "unexpected error: got %v want None", got)
}

@(private)
hard_check_header_error :: proc(t: ^testing.T, input: []u8, want: Error) {
	h, consumed, err := header_decode(input)
	hard_check_err(t, err, want)
	testing.expect(t, h == Header{})
	testing.expect_value(t, consumed, 0)
}

@(private)
hard_check_cursor_unchanged :: proc(t: ^testing.T, input: []u8, want: Error) {
	d := decoder_init(input)
	_, e0 := decode_header(&d)
	hard_check_err(t, e0, want)
	testing.expect_value(t, d.pos, 0)
	d = decoder_init(input)
	_, e1 := decode_bytes(&d)
	hard_check_err(t, e1, want)
	testing.expect_value(t, d.pos, 0)
	out: [32]u8
	d = decoder_init(input)
	e3 := decode_fixed(&d, out[:])
	hard_check_err(t, e3, want)
	testing.expect_value(t, d.pos, 0)
	d = decoder_init(input)
	_, e4 := decode_bool(&d)
	hard_check_err(t, e4, want)
	testing.expect_value(t, d.pos, 0)
	d = decoder_init(input)
	_, e8 := decode_u64(&d)
	hard_check_err(t, e8, want)
	testing.expect_value(t, d.pos, 0)
	d = decoder_init(input)
	_, e10 := decode_u256_limbs(&d)
	hard_check_err(t, e10, want)
	testing.expect_value(t, d.pos, 0)
	d = decoder_init(input)
	_, e11 := decode_list(&d)
	hard_check_err(t, e11, want)
	testing.expect_value(t, d.pos, 0)
	d = decoder_init(input)
	_, e12 := decode_raw_item(&d)
	hard_check_err(t, e12, want)
	testing.expect_value(t, d.pos, 0)
}

@(test)
test_hardening_single_byte_canonicality :: proc(t: ^testing.T) {
	e: Encoder
	hard_check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	raw: [1]u8
	for v in 0 ..< 0x80 {
		raw[0] = u8(v)
		h, consumed, herr := header_decode(raw[:])
		hard_check_no_err(t, herr)
		testing.expect(t, !h.is_list)
		testing.expect_value(t, h.payload_len, 1)
		testing.expect_value(t, consumed, 1)
		hard_check_no_err(t, validate(raw[:]))
		d := decoder_init(raw[:])
		got, derr := decode_bytes(&d)
		hard_check_no_err(t, derr)
		hard_check_bytes(t, got, raw[:])
		testing.expect(t, decoder_is_empty(&d))
		encoder_reset(&e)
		hard_check_no_err(t, encode_bytes(&e, raw[:]))
		hard_check_bytes(t, encoder_bytes(&e), raw[:])
		testing.expect_value(t, bytes_encoded_len(raw[:]), 1)
	}
	for v in 0 ..< 0x80 {
		bad := [2]u8{0x81, u8(v)}
		h, consumed, herr := header_decode(bad[:])
		hard_check_err(t, herr, .Non_Canonical_Single_Byte)
		testing.expect(t, h == Header{})
		testing.expect_value(t, consumed, 0)
		hard_check_err(t, validate(bad[:]), .Non_Canonical_Single_Byte)
		d := decoder_init(bad[:])
		_, derr := decode_bytes(&d)
		hard_check_err(t, derr, .Non_Canonical_Single_Byte)
		testing.expect_value(t, d.pos, 0)
	}
	edge := [2]u8{0x81, 0x80}
	d := decoder_init(edge[:])
	got, derr := decode_bytes(&d)
	hard_check_no_err(t, derr)
	hard_check_bytes(t, got, []u8{0x80})
	testing.expect(t, decoder_is_empty(&d))
	empty := [1]u8{0x80}
	ed := decoder_init(empty[:])
	eb, eerr := decode_bytes(&ed)
	hard_check_no_err(t, eerr)
	testing.expect_value(t, len(eb), 0)
	hard_check_cursor_unchanged(t, []u8{0x81, 0x00}, .Non_Canonical_Single_Byte)
	hard_check_cursor_unchanged(t, []u8{0x81, 0x7f}, .Non_Canonical_Single_Byte)
}

@(test)
test_hardening_non_canonical_prefixes :: proc(t: ^testing.T) {
	buf: [58]u8
	// The long form is forbidden for payloads below 56 bytes.
	for n in 0 ..< 56 {
		for is_list in ([2]bool{false, true}) {
			base: u8 = 0xf7 if is_list else 0xb7
			buf[0] = base + 1
			buf[1] = u8(n)
			for i in 0 ..< n {
				buf[2 + i] = 0x61
			}
			hard_check_header_error(t, buf[:2 + n], .Non_Canonical_Size)
			hard_check_err(t, validate(buf[:2 + n]), .Non_Canonical_Size)
		}
	}
	// Leading zero byte in every length-of-length width (1..8).
	lead: [9]u8
	for ll in 1 ..< 9 {
		lead[0] = 0xb7 + u8(ll)
		lead[1] = 0x00
		for i in 2 ..< 1 + ll {
			lead[i] = 0x38
		}
		hard_check_header_error(t, lead[:1 + ll], .Non_Canonical_Size)
		lead[0] = 0xf7 + u8(ll)
		hard_check_header_error(t, lead[:1 + ll], .Non_Canonical_Size)
	}
	truncs := [][]u8{
		{0xb8},
		{0xb9, 0x01},
		{0xbf, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07},
		{0xf8},
		{0xf9, 0x01},
		{0xff, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07},
	}
	for input in truncs {
		hard_check_header_error(t, input, .Input_Too_Short)
	}
	huge_s := []u8{0xbf, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	huge_l := []u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	for input in ([2][]u8{huge_s, huge_l}) {
		hard_check_header_error(t, input, .Length_Overflow)
	}
	short_s := []u8{0x83, 'd', 'o'}
	short_l := []u8{0xc3, 0x83, 'd'}
	for input in ([2][]u8{short_s, short_l}) {
		hard_check_header_error(t, input, .Length_Overflow)
	}
	hard_check_err(t, validate([]u8{0xc3, 0x83, 'd', 'o'}), .Length_Overflow)
}

@(test)
test_hardening_long_length_boundaries :: proc(t: ^testing.T) {
	for is_list in ([2]bool{false, true}) {
		for n in ([2]int{55, 56}) {
			h := Header{is_list = is_list, payload_len = n}
			out: [9]u8
			got_n, herr := header_encode_buf(h, out[:])
			hard_check_no_err(t, herr)
			want: []u8
			if n == 55 {
				want = []u8{0xf7 if is_list else 0xb7}
			} else {
				want = []u8{0xf8 if is_list else 0xb8, 0x38}
			}
			testing.expect_value(t, got_n, len(want))
			hard_check_bytes(t, out[:got_n], want)
			_, small_err := header_encode_buf(h, out[:len(want) - 1])
			hard_check_err(t, small_err, .Buffer_Too_Small)
			full: [60]u8
			copy(full[:len(want)], want)
			for i in len(want) ..< len(want) + n {
				full[i] = 0x61
			}
			total := len(want) + n
			dh, consumed, derr := header_decode(full[:total])
			hard_check_no_err(t, derr)
			testing.expect_value(t, dh.is_list, is_list)
			testing.expect_value(t, dh.payload_len, n)
			testing.expect_value(t, consumed, len(want))
			hard_check_no_err(t, validate(full[:total]))
			hard_check_err(t, validate(full[:total - 1]), .Length_Overflow)
			full[total] = 0x00
			hard_check_err(t, validate(full[:total + 1]), .Trailing_Bytes)
			d := decoder_init(full[:total])
			if is_list {
				child, lerr := decode_list(&d)
				hard_check_no_err(t, lerr)
				testing.expect_value(t, len(child.data), n)
				testing.expect_value(t, d.pos, total)
			} else {
				payload, berr := decode_bytes(&d)
				hard_check_no_err(t, berr)
				testing.expect_value(t, len(payload), n)
				testing.expect_value(t, d.pos, total)
			}
		}
	}
	neg_out: [9]u8
	_, neg_err := header_encode_buf(Header{is_list = true, payload_len = -1}, neg_out[:])
	hard_check_err(t, neg_err, .Length_Overflow)
}

@(test)
test_hardening_oversized_prefixes :: proc(t: ^testing.T) {
	for v in 0 ..< 256 {
		one := [1]u8{u8(v)}
		h, consumed, err := header_decode(one[:])
		switch {
		case v < 0x80:
			hard_check_no_err(t, err)
			testing.expect(t, !h.is_list)
			testing.expect_value(t, h.payload_len, 1)
			testing.expect_value(t, consumed, 1)
			hard_check_no_err(t, validate(one[:]))
		case v == 0x80:
			hard_check_no_err(t, err)
			testing.expect(t, !h.is_list)
			testing.expect_value(t, h.payload_len, 0)
			testing.expect_value(t, consumed, 1)
			hard_check_no_err(t, validate(one[:]))
		case v == 0xc0:
			hard_check_no_err(t, err)
			testing.expect(t, h.is_list)
			testing.expect_value(t, h.payload_len, 0)
			testing.expect_value(t, consumed, 1)
			hard_check_no_err(t, validate(one[:]))
		case v >= 0x81 && v <= 0xb7:
			hard_check_err(t, err, .Length_Overflow)
			testing.expect(t, h == Header{})
			testing.expect_value(t, consumed, 0)
			hard_check_err(t, validate(one[:]), .Length_Overflow)
		case v >= 0xc1 && v <= 0xf7:
			hard_check_err(t, err, .Length_Overflow)
			testing.expect(t, h == Header{})
			testing.expect_value(t, consumed, 0)
			hard_check_err(t, validate(one[:]), .Length_Overflow)
		case v >= 0xb8 && v <= 0xbf, v >= 0xf8:
			hard_check_err(t, err, .Input_Too_Short)
			testing.expect(t, h == Header{})
			testing.expect_value(t, consumed, 0)
			hard_check_err(t, validate(one[:]), .Input_Too_Short)
		}
	}
	bad_inputs := [][]u8{
		{0xb8, 0x38},
		{0xf8, 0x38},
		{0xb9, 0x01, 0x00},
		{0xf9, 0x01, 0x00},
		{0xbf, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff},
		{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff},
	}
	for input in bad_inputs {
		hard_check_header_error(t, input, .Length_Overflow)
	}
	hard_check_cursor_unchanged(t, bad_inputs[0], .Length_Overflow)
	hard_check_cursor_unchanged(t, []u8{0xc3, 0x83, 'd'}, .Length_Overflow)
}

@(private)
hard_build_nested :: proc(t: ^testing.T, depth: int) -> (e: Encoder) {
	hard_check_no_err(t, encoder_init(&e, depth * 4 + 16))
	marks := make([]int, depth)
	defer delete(marks)
	for i in 0 ..< depth {
		marks[i] = list_begin(&e)
		testing.expect(t, marks[i] >= 0)
	}
	for i := depth - 1; i >= 0; i -= 1 {
		hard_check_no_err(t, list_end(&e, marks[i]))
	}
	return
}

@(test)
test_hardening_depth_boundary :: proc(t: ^testing.T) {
	e64 := hard_build_nested(t, 64)
	defer encoder_destroy(&e64)
	hard_check_no_err(t, validate(encoder_bytes(&e64)))
	d := decoder_init(encoder_bytes(&e64))
	for _ in 0 ..< 64 {
		child, err := decode_list(&d)
		hard_check_no_err(t, err)
		d = child
	}
	testing.expect_value(t, d.depth, 64)
	testing.expect(t, decoder_is_empty(&d))

	e65 := hard_build_nested(t, 65)
	defer encoder_destroy(&e65)
	hard_check_err(t, validate(encoder_bytes(&e65)), .Max_Depth_Exceeded)
	d65 := decoder_init(encoder_bytes(&e65))
	for _ in 0 ..< 64 {
		child, err := decode_list(&d65)
		hard_check_no_err(t, err)
		d65 = child
	}
	before := d65.pos
	_, over_err := decode_list(&d65)
	hard_check_err(t, over_err, .Max_Depth_Exceeded)
	testing.expect_value(t, d65.pos, before)
}

@(test)
test_hardening_extreme_nesting_bounded :: proc(t: ^testing.T) {
	deep := hard_build_nested(t, 512)
	defer encoder_destroy(&deep)
	hard_check_err(t, validate(encoder_bytes(&deep)), .Max_Depth_Exceeded)
	d := decoder_init(encoder_bytes(&deep))
	for _ in 0 ..< 64 {
		child, err := decode_list(&d)
		hard_check_no_err(t, err)
		d = child
	}
	testing.expect_value(t, d.depth, 64)
	before := d.pos
	_, over_err := decode_list(&d)
	hard_check_err(t, over_err, .Max_Depth_Exceeded)
	testing.expect_value(t, d.pos, before)
}

@(test)
test_hardening_trailing_bytes :: proc(t: ^testing.T) {
	long_s: [58]u8
	long_s[0] = 0xb8
	long_s[1] = 0x38
	for i in 2 ..< 58 {
		long_s[i] = 0x61
	}
	long_l: [58]u8
	long_l[0] = 0xf8
	long_l[1] = 0x38
	for i in 2 ..< 58 {
		long_l[i] = 0x61
	}
	bases := [][]u8{
		{0x00},
		{0x7f},
		{0x80},
		{0x83, 'd', 'o', 'g'},
		{0xc0},
		{0xc8, 0x83, 'c', 'a', 't', 0x83, 'd', 'o', 'g'},
		long_s[:],
		long_l[:],
	}
	suffixes := [][]u8{
		{0x00},
		{0x80},
		{0xc0},
		{0xff},
		{0xc1, 0xc0},
	}
	buf: [128]u8
	for base in bases {
		hard_check_no_err(t, validate(base))
		for suffix in suffixes {
			total := len(base) + len(suffix)
			copy(buf[:len(base)], base)
			copy(buf[len(base):total], suffix)
			hard_check_err(t, validate(buf[:total]), .Trailing_Bytes)
			d := decoder_init(buf[:total])
			raw, rerr := decode_raw_item(&d)
			hard_check_no_err(t, rerr)
			testing.expect_value(t, len(raw), len(base))
			hard_check_bytes(t, raw, base)
			testing.expect_value(t, d.pos, len(base))
		}
	}
	hard_check_err(t, validate({}), .Input_Too_Short)
}

@(test)
test_hardening_uint_canonicality :: proc(t: ^testing.T) {
	leading := [][]u8{
		{0x82, 0x00, 0x01},
		{0x82, 0x00, 0x00},
		{0x83, 0x00, 0x01, 0x02},
	}
	for input in leading {
		d := decoder_init(input)
		_, e8 := decode_u8(&d)
		hard_check_err(t, e8, .Non_Canonical_Int)
		testing.expect_value(t, d.pos, 0)
		d = decoder_init(input)
		_, e16 := decode_u16(&d)
		hard_check_err(t, e16, .Non_Canonical_Int)
		testing.expect_value(t, d.pos, 0)
		d = decoder_init(input)
		_, e32 := decode_u32(&d)
		hard_check_err(t, e32, .Non_Canonical_Int)
		testing.expect_value(t, d.pos, 0)
		d = decoder_init(input)
		_, e64 := decode_u64(&d)
		hard_check_err(t, e64, .Non_Canonical_Int)
		testing.expect_value(t, d.pos, 0)
		d = decoder_init(input)
		_, e128 := decode_u128(&d)
		hard_check_err(t, e128, .Non_Canonical_Int)
		testing.expect_value(t, d.pos, 0)
		d = decoder_init(input)
		_, e256 := decode_u256_limbs(&d)
		hard_check_err(t, e256, .Non_Canonical_Int)
		testing.expect_value(t, d.pos, 0)
		d = decoder_init(input)
		b, berr := decode_bytes(&d)
		hard_check_no_err(t, berr)
		hard_check_bytes(t, b, input[1:])
	}
	zero := [1]u8{0x80}
	d := decoder_init(zero[:])
	v64, e64 := decode_u64(&d)
	hard_check_no_err(t, e64)
	testing.expect_value(t, v64, u64(0))
	testing.expect_value(t, d.pos, 1)
	d = decoder_init([]u8{0x00})
	_, zerr := decode_u64(&d)
	hard_check_err(t, zerr, .Non_Canonical_Int)
	testing.expect_value(t, d.pos, 0)
}

@(private)
hard_check_oversize :: proc(t: ^testing.T, payload_len: int, kind: int) {
	payload: [40]u8
	payload[0] = 0x80 + u8(payload_len)
	payload[1] = 0x01
	for i in 2 ..< 1 + payload_len {
		payload[i] = 0xff
	}
	input := payload[:1 + payload_len]
	d := decoder_init(input)
	switch kind {
	case 0:
		_, err := decode_u8(&d)
		hard_check_err(t, err, .Int_Overflow)
	case 1:
		_, err := decode_u16(&d)
		hard_check_err(t, err, .Int_Overflow)
	case 2:
		_, err := decode_u32(&d)
		hard_check_err(t, err, .Int_Overflow)
	case 3:
		_, err := decode_u64(&d)
		hard_check_err(t, err, .Int_Overflow)
	case 4:
		_, err := decode_u128(&d)
		hard_check_err(t, err, .Int_Overflow)
	case 5:
		_, err := decode_u256_limbs(&d)
		hard_check_err(t, err, .Int_Overflow)
	}
	testing.expect_value(t, d.pos, 0)
	hard_check_no_err(t, validate(input))
}

@(test)
test_hardening_uint_width_bounds :: proc(t: ^testing.T) {
	hard_check_oversize(t, 2, 0)
	hard_check_oversize(t, 3, 1)
	hard_check_oversize(t, 5, 2)
	hard_check_oversize(t, 9, 3)
	hard_check_oversize(t, 17, 4)
	hard_check_oversize(t, 33, 5)
	max_u8 := [2]u8{0x81, 0xff}
	d := decoder_init(max_u8[:])
	v8, e8 := decode_u8(&d)
	hard_check_no_err(t, e8)
	testing.expect_value(t, v8, u8(0xff))
	testing.expect_value(t, d.pos, 2)
}

@(private)
hard_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private, require_results)
hard_mutate :: proc(buf: []u8, rng: ^u64) -> []u8 {
	x := hard_next(rng)
	if x & 7 == 0 {
		return buf[:int((x >> 3) % u64(len(buf) + 1))]
	}
	flips := int(x >> 8) % 5 + 1
	for _ in 0 ..< flips {
		y := hard_next(rng)
		idx := int(y % u64(len(buf)))
		buf[idx] ~= u8((y >> 32) | 1)
	}
	if x & 8 != 0 {
		idx := int(hard_next(rng) % u64(len(buf)))
		val := u8(0xff if x & 16 != 0 else 0x00)
		end := min(len(buf), idx + 12)
		for i in idx ..< end {
			buf[i] = val
		}
	}
	return buf
}

@(private)
hard_check_cursor :: proc(t: ^testing.T, d: ^Decoder, err: Error, data_len: int) {
	if err != .None {
		testing.expect_value(t, d.pos, 0)
	} else {
		testing.expect(t, d.pos > 0 && d.pos <= data_len)
	}
}

@(private)
hard_check_decode_invariants :: proc(t: ^testing.T, data: []u8) {
	h, consumed, herr := header_decode(data)
	if herr != .None {
		testing.expect(t, h == Header{})
		testing.expect_value(t, consumed, 0)
	} else {
		testing.expect(t, consumed >= 1 && consumed <= len(data))
		testing.expect(t, h.payload_len >= 0)
		_, total_end := payload_range(data, h, consumed)
		testing.expect(t, total_end >= consumed && total_end <= len(data))
	}
	d := decoder_init(data)
	_, e0 := decode_bytes(&d)
	hard_check_cursor(t, &d, e0, len(data))
	d = decoder_init(data)
	_, e1 := decode_string(&d)
	hard_check_cursor(t, &d, e1, len(data))
	out: [32]u8
	d = decoder_init(data)
	e2 := decode_fixed(&d, out[:])
	hard_check_cursor(t, &d, e2, len(data))
	d = decoder_init(data)
	_, e3 := decode_bool(&d)
	hard_check_cursor(t, &d, e3, len(data))
	d = decoder_init(data)
	_, e4 := decode_u8(&d)
	hard_check_cursor(t, &d, e4, len(data))
	d = decoder_init(data)
	_, e5 := decode_u16(&d)
	hard_check_cursor(t, &d, e5, len(data))
	d = decoder_init(data)
	_, e6 := decode_u32(&d)
	hard_check_cursor(t, &d, e6, len(data))
	d = decoder_init(data)
	_, e7 := decode_u64(&d)
	hard_check_cursor(t, &d, e7, len(data))
	d = decoder_init(data)
	_, e8 := decode_u128(&d)
	hard_check_cursor(t, &d, e8, len(data))
	d = decoder_init(data)
	_, e9 := decode_u256_limbs(&d)
	hard_check_cursor(t, &d, e9, len(data))
	d = decoder_init(data)
	child, e10 := decode_list(&d)
	hard_check_cursor(t, &d, e10, len(data))
	if e10 == .None {
		testing.expect_value(t, child.depth, 1)
		testing.expect(t, len(child.data) <= len(data))
	}
	d = decoder_init(data)
	raw, e11 := decode_raw_item(&d)
	hard_check_cursor(t, &d, e11, len(data))
	if e11 == .None {
		testing.expect_value(t, len(raw), d.pos)
		hard_check_bytes(t, raw, data[:d.pos])
	}
	verr := validate(data)
	if verr == .None {
		d = decoder_init(data)
		raw2, rerr := decode_raw_item(&d)
		hard_check_no_err(t, rerr)
		hard_check_bytes(t, raw2, data)
		testing.expect(t, decoder_is_empty(&d))
	}
}

@(test)
test_hardening_deterministic_malformed_corpus :: proc(t: ^testing.T) {
	rng: u64 = 0x9E3779B97F4A7C15
	buf: [160]u8
	header_bytes := [?]u8{
		0x00, 0x01, 0x7f, 0x80, 0x81, 0x82, 0xb7,
		0xb8, 0xbf, 0xc0, 0xc1, 0xf7, 0xf8, 0xff,
	}
	for _ in 0 ..< 256 {
		x := hard_next(&rng)
		n := int(x % u64(len(buf) + 1))
		for i in 0 ..< n {
			y := hard_next(&rng)
			if y & 3 == 0 {
				buf[i] = header_bytes[int((y >> 8) % u64(len(header_bytes)))]
			} else {
				buf[i] = u8(y >> 16)
			}
		}
		hard_check_decode_invariants(t, buf[:n])
	}
	seed := [10]u8{0xc8, 0x83, 'c', 'a', 't', 0x83, 'd', 'o', 'g', 0x01}
	work: [16]u8
	for _ in 0 ..< 256 {
		copy(work[:len(seed)], seed[:])
		data := hard_mutate(work[:len(seed)], &rng)
		hard_check_decode_invariants(t, data)
	}
}

@(private)
Hard_Fail_Alloc_State :: struct {
	backing:   runtime.Allocator,
	remaining: int,
}

@(private)
hard_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Hard_Fail_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if st.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
		st.remaining -= 1
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	return st.backing.procedure(
		st.backing.data, mode, size, alignment, old_memory, old_size, location,
	)
}

@(private)
hard_expect_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
@(private)
hard_sweep_alloc_helpers :: proc(
	t: ^testing.T,
	track: ^mem.Tracking_Allocator,
	state: ^Hard_Fail_Alloc_State,
	kind: int,
	data: []u8,
	items: [][]u8,
) {
	saw_ok, saw_oom := false, false
	for limit in 0 ..< 64 {
		mem.tracking_allocator_reset(track)
		state.remaining = limit
		alloc := runtime.Allocator{procedure = hard_fail_alloc_proc, data = state}
		out: []u8
		err: Error
		switch kind {
		case 0:
			out, err = encode_bytes_alloc(data, alloc)
		case 1:
			out, err = encode_u64_alloc(~u64(0), alloc)
		case 2:
			out, err = encode_list_items_alloc(items, alloc)
		}
		if err == .None {
			saw_ok = true
			delete(out, alloc)
		} else {
			saw_oom = true
			hard_check_err(t, err, .Alloc_Failed)
			testing.expect(t, out == nil)
		}
		hard_expect_clean(t, track)
	}
	testing.expect(t, saw_ok && saw_oom)
}

@(test)
test_hardening_oom_alloc_helpers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Hard_Fail_Alloc_State{}
	state.backing = mem.tracking_allocator(&track)
	data: [96]u8
	for i in 0 ..< len(data) {
		data[i] = u8('a' + i % 26)
	}
	items := [2][]u8{data[:], data[:8]}
	hard_sweep_alloc_helpers(t, &track, &state, 0, data[:], items[:])
	hard_sweep_alloc_helpers(t, &track, &state, 1, data[:], items[:])
	hard_sweep_alloc_helpers(t, &track, &state, 2, data[:], items[:])
}

@(private)
hard_try_encoder_oom :: proc(t: ^testing.T, fail_alloc: runtime.Allocator) -> (ok: bool, oom: bool) {
	e: Encoder
	if err := encoder_init(&e, 0, fail_alloc); err != .None {
		hard_check_err(t, err, .Alloc_Failed)
		return false, true
	}
	defer encoder_destroy(&e)
	mark := list_begin(&e)
	if mark < 0 {
		return false, true
	}
	payload: [96]u8
	for i in 0 ..< len(payload) {
		payload[i] = u8('a' + i % 26)
	}
	if err := encode_bytes(&e, payload[:]); err != .None {
		hard_check_err(t, err, .Alloc_Failed)
		return false, true
	}
	if err := encode_string(&e, "tail"); err != .None {
		hard_check_err(t, err, .Alloc_Failed)
		return false, true
	}
	if err := list_end(&e, mark); err != .None {
		hard_check_err(t, err, .Alloc_Failed)
		return false, true
	}
	return true, false
}

@(test)
test_hardening_oom_encoder_growth :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Hard_Fail_Alloc_State{}
	state.backing = mem.tracking_allocator(&track)
	saw_ok, saw_oom := false, false
	for limit in 0 ..< 128 {
		mem.tracking_allocator_reset(&track)
		state.remaining = limit
		alloc := runtime.Allocator{procedure = hard_fail_alloc_proc, data = &state}
		ok, oom := hard_try_encoder_oom(t, alloc)
		if ok {
			saw_ok = true
		}
		if oom {
			saw_oom = true
		}
		hard_expect_clean(t, &track)
	}
	testing.expect(t, saw_ok && saw_oom)

	// Re-initialising releases the old buffer before a failing reserve.
	mem.tracking_allocator_reset(&track)
	state.remaining = 64
	alloc := runtime.Allocator{procedure = hard_fail_alloc_proc, data = &state}
	e: Encoder
	hard_check_no_err(t, encoder_init(&e, 16, alloc))
	hard_check_no_err(t, encode_string(&e, "kept"))
	state.remaining = 0
	rerr := encoder_init(&e, 64, alloc)
	hard_check_err(t, rerr, .Alloc_Failed)
	testing.expect_value(t, len(encoder_bytes(&e)), 0)
	encoder_destroy(&e)
	hard_expect_clean(t, &track)
}
