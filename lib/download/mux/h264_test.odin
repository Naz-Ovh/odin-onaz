package mux

import "core:testing"

test_sps_320x240 :: proc() -> [25]u8 {
	return [25]u8{
		0x67, 0x64, 0x00, 0x0d, 0xac, 0xd9, 0x41, 0x41, 0xfb, 0x01, 0x10, 0x00, 0x00, 0x03, 0x00,
		0x10, 0x00, 0x00, 0x03, 0x03, 0x20, 0xf1, 0x42, 0x99, 0x60,
	}
}

test_bits_from_string :: proc(text: string, allocator := context.allocator) -> (packed: [dynamic]byte, err: Error) {
	out, aerr := make([dynamic]byte, 0, len(text) / 8 + 1, allocator)
	if aerr != nil {
		return {}, aerr
	}
	current: u8 = 0
	used := 0
	for ch in text {
		if ch == ' ' {
			continue
		}
		current = (current << 1) | u8(ch - '0')
		used += 1
		if used == 8 {
			if serr := safe_append(&out, current); serr != nil {
				delete(out)
				return {}, serr
			}
			current = 0
			used = 0
		}
	}
	if used > 0 {
		current = current << uint(8 - used)
		if serr := safe_append(&out, current); serr != nil {
			delete(out)
			return {}, serr
		}
	}
	return out, nil
}

@(test)
test_splits_annex_b_with_3_and_4_byte_start_codes :: proc(t: ^testing.T) {
	data := [18]byte{0, 0, 0, 1, 9, 0xf0, 0, 0, 1, 0x65, 1, 2, 0, 0, 0, 1, 0x41, 7}
	cursor := nal_cursor_new(data[:])
	nals, aerr := make([dynamic][]byte, 0, 4, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(nals)
	for {
		nal, ok := nal_next(&cursor)
		if !ok {
			break
		}
		testing.expect(t, safe_append(&nals, nal) == nil, "append nal failed")
	}
	testing.expect_value(t, len(nals), 3)
	if len(nals) == 3 {
		test_expect_bytes(t, nals[0], []byte{9, 0xf0}, "first nal mismatch")
		test_expect_bytes(t, nals[1], []byte{0x65, 1, 2}, "second nal mismatch")
		test_expect_bytes(t, nals[2], []byte{0x41, 7}, "third nal mismatch")
	}
	out, oerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, oerr == nil, "out alloc failed")
	if oerr != nil {
		return
	}
	defer delete(out)
	testing.expect(t, to_avcc(data[:], &out) == nil, "to_avcc failed")
	expected := []byte{0, 0, 0, 3, 0x65, 1, 2, 0, 0, 0, 2, 0x41, 7}
	test_expect_bytes(t, out[:], expected, "avcc bytes mismatch")
	avcc_total, avcc_err := avcc_size(data[:])
	testing.expect(t, avcc_err == nil, "avcc_size failed")
	testing.expect_value(t, avcc_total, len(out))
	start, has_start := first_start_code(data[:])
	testing.expect(t, has_start, "first start code missing")
	testing.expect_value(t, start, 0)
}

@(test)
test_unescapes_emulation_prevention :: proc(t: ^testing.T) {
	result, err := unescape([]byte{1, 0, 0, 3, 1, 0, 0, 3, 0, 0, 3}, context.allocator)
	testing.expect(t, err == nil, "unescape failed")
	if err != nil {
		return
	}
	defer delete(result)
	test_expect_bytes(t, result[:], []byte{1, 0, 0, 1, 0, 0, 0, 0}, "unescape mismatch")
	empty, empty_err := unescape([]byte{}, context.allocator)
	testing.expect(t, empty_err == nil, "empty unescape failed")
	if empty_err == nil {
		testing.expect_value(t, len(empty), 0)
		delete(empty)
	}
}

@(test)
test_parses_sps_dimensions :: proc(t: ^testing.T) {
	sps_bytes := test_sps_320x240()
	sps, err := parse_sps(sps_bytes[:], context.allocator)
	testing.expect(t, err == nil, "parse sps failed")
	if err != nil {
		return
	}
	testing.expect_value(t, sps.profile, u8(100))
	testing.expect_value(t, sps.level, u8(13))
	testing.expect_value(t, sps.width, u32(320))
	testing.expect_value(t, sps.height, u32(240))
	testing.expect_value(t, sps.sar.num, u32(1))
	testing.expect_value(t, sps.sar.den, u32(1))
	sps_slice := sps_bytes[:]
	sps_list := [][]byte{sps_slice}
	pps := []byte{0x68, 0xeb, 0xe3, 0xcb, 0x22, 0xc0}
	pps_list := [][]byte{pps}
	entry, _, entry_err := sample_entry(sps_list, pps_list, context.allocator)
	testing.expect(t, entry_err == nil, "sample entry failed")
	if entry_err != nil {
		return
	}
	defer delete(entry)
	testing.expect(t, len(entry) >= 8, "entry too short")
	if len(entry) >= 8 {
		testing.expect(t, bytes_equal_string(entry[4:8], "avc1"), "avc1 kind mismatch")
	}
	testing.expect(t, test_contains_bytes(entry[:], []byte{'a', 'v', 'c', 'C'}), "avcC missing")
}

@(test)
test_exp_golomb :: proc(t: ^testing.T) {
	data := [2]byte{0b1010_0110, 0b0100_0000}
	reader := bits_new(data[:])
	expected := [4]u32{0, 1, 2, 3}
	for want in expected {
		got, err := bits_ue(&reader)
		testing.expect(t, err == nil, "ue failed")
		testing.expect_value(t, got, want)
	}
	signed_data := [1]byte{0b0100_1100}
	signed_reader := bits_new(signed_data[:])
	first, first_err := bits_se(&signed_reader)
	testing.expect(t, first_err == nil, "se failed")
	testing.expect_value(t, first, i32(1))
	second, second_err := bits_se(&signed_reader)
	testing.expect(t, second_err == nil, "se failed")
	testing.expect_value(t, second, i32(-1))
}

@(test)
test_huge_sps_sizes_are_errors_not_overflows :: proc(t: ^testing.T) {
	// Baseline SPS whose pic_width_in_mbs_minus1 is 2^32 - 2: the width
	// in pixels overflows u32 (used to panic in debug builds).
	bit_text, berr := make([dynamic]byte, 0, 96, context.allocator)
	testing.expect(t, berr == nil, "alloc failed")
	if berr != nil {
		return
	}
	defer delete(bit_text)
	prefix := "1 1 011 1 0 "
	testing.expect(t, safe_append_slice(&bit_text, transmute([]byte)prefix) == nil, "append prefix failed")
	for _ in 0 ..< 31 {
		testing.expect(t, safe_append(&bit_text, byte('0')) == nil, "append bit failed")
	}
	testing.expect(t, safe_append(&bit_text, byte('1')) == nil, "append bit failed")
	for _ in 0 ..< 31 {
		testing.expect(t, safe_append(&bit_text, byte('1')) == nil, "append bit failed")
	}
	suffix := " 1 1 1 0 0"
	testing.expect(t, safe_append_slice(&bit_text, transmute([]byte)suffix) == nil, "append suffix failed")
	packed, perr := test_bits_from_string(string(bit_text[:]), context.allocator)
	testing.expect(t, perr == nil, "pack bits failed")
	if perr != nil {
		return
	}
	defer delete(packed)
	nal, nerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, nerr == nil, "nal alloc failed")
	if nerr != nil {
		return
	}
	defer delete(nal)
	testing.expect(t, safe_append_slice(&nal, []byte{0x67, 66, 0, 30}) == nil, "append header failed")
	testing.expect(t, safe_append_slice(&nal, packed[:]) == nil, "append packed failed")
	_, parse_err := parse_sps(nal[:], context.allocator)
	testing.expect(t, parse_err != nil, "huge sps accepted")
}

@(test)
test_h264_malformed_inputs :: proc(t: ^testing.T) {
	_, empty_err := parse_sps([]byte{}, context.allocator)
	testing.expect(t, empty_err == Mux_Error.Bad_Sps, "expected bad sps for empty")
	_, idr_err := parse_sps([]byte{0x65, 1, 2, 3}, context.allocator)
	testing.expect(t, idr_err == Mux_Error.Bad_Sps, "expected bad sps for IDR")
	truncated := []byte{0x67, 100, 0, 13, 0xac}
	_, trunc_err := parse_sps(truncated, context.allocator)
	testing.expect(t, trunc_err != nil, "truncated sps accepted")
	empty_reader := bits_new([]byte{})
	_, bit_err := bits_bit(&empty_reader)
	testing.expect(t, bit_err == Mux_Error.Bitstream_Ended, "expected bitstream ended")
	zero_data := [1]byte{0x00}
	zero_reader := bits_new(zero_data[:])
	_, ue_err := bits_ue(&zero_reader)
	testing.expect(t, ue_err == Mux_Error.Bitstream_Ended, "expected ended exp-golomb")
	cursor := nal_cursor_new([]byte{})
	_, has_nal := nal_next(&cursor)
	testing.expect(t, !has_nal, "empty stream yielded a nal")
	_, has_start := first_start_code([]byte{1, 2, 3})
	testing.expect(t, !has_start, "start code invented")
	_, _, no_sps_err := sample_entry([][]byte{}, [][]byte{{0x68}}, context.allocator)
	testing.expect(t, no_sps_err == Mux_Error.No_Sps, "expected no sps")
	sps_bytes := test_sps_320x240()
	sps_slice := sps_bytes[:]
	_, _, no_pps_err := sample_entry([][]byte{sps_slice}, [][]byte{}, context.allocator)
	testing.expect(t, no_pps_err == Mux_Error.No_Pps, "expected no pps")
}