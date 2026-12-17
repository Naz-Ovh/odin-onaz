package ws

import "core:testing"

expect_bytes :: proc(t: ^testing.T, got, want: []u8, what: string) {
	if len(got) != len(want) {
		testing.expectf(t, false, "%s: length %d != %d", what, len(got), len(want))
		return
	}
	for i in 0 ..< len(got) {
		if got[i] != want[i] {
			testing.expectf(t, false, "%s: byte %d is 0x%02x, want 0x%02x", what, i, got[i], want[i])
			return
		}
	}
	testing.expect(t, true, what)
}

@(test)
test_mask_apply_matches_byte_reference :: proc(t: ^testing.T) {
	key := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	src: [64]u8
	for i in 0 ..< len(src) {
		src[i] = u8(i * 37 + 11)
	}
	dst: [64]u8
	for n in 0 ..< len(src) + 1 {
		for offset in 0 ..< 12 {
			copy(dst[:n], src[:n])
			mask_apply(dst[:n], key, offset)
			ok := true
			for i in 0 ..< n {
				if dst[i] != (src[i] ~ key[(offset + i) & 3]) {
					ok = false
					break
				}
			}
			testing.expectf(t, ok, "mask mismatch at n=%d offset=%d", n, offset)
			mask_apply(dst[:n], key, offset)
			for i in 0 ..< n {
				if dst[i] != src[i] {
					ok = false
					break
				}
			}
			testing.expectf(t, ok, "mask roundtrip mismatch at n=%d offset=%d", n, offset)
		}
	}
}

@(test)
test_rfc6455_5_7_unmasked_and_masked_hello :: proc(t: ^testing.T) {
	unmasked := [7]u8{0x81, 0x05, 'H', 'e', 'l', 'l', 'o'}
	hdr, consumed, err := frame_header_decode(unmasked[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, consumed, 2)
	testing.expect(t, hdr.fin, "fin")
	testing.expect_value(t, hdr.opcode, Opcode.Text)
	testing.expect(t, !hdr.masked, "unmasked")
	testing.expect_value(t, hdr.payload_len, u64(5))
	expect_bytes(t, unmasked[consumed:consumed + int(hdr.payload_len)], transmute([]u8)string("Hello"), "unmasked payload")

	encoded: [7]u8
	n, eerr := frame_encode(encoded[:], .Text, transmute([]u8)string("Hello"), {}, true, false)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, n, 7)
	expect_bytes(t, encoded[:n], unmasked[:], "unmasked encode")

	masked_rfc := [11]u8{0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58}
	key := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	masked: [14]u8
	mn, merr := frame_encode(masked[:], .Text, transmute([]u8)string("Hello"), key, true)
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, mn, 11)
	expect_bytes(t, masked[:mn], masked_rfc[:], "masked encode")

	mhdr, mconsumed, mderr := frame_header_decode(masked_rfc[:])
	testing.expect_value(t, mderr, Error.None)
	testing.expect_value(t, mconsumed, 6)
	testing.expect(t, mhdr.fin && mhdr.masked, "masked header flags")
	testing.expect_value(t, mhdr.opcode, Opcode.Text)
	testing.expect_value(t, mhdr.payload_len, u64(5))
	testing.expect_value(t, mhdr.mask_key, key)
	decoded: [5]u8
	copy(decoded[:], masked_rfc[mconsumed:])
	mask_apply(decoded[:], mhdr.mask_key, 0)
	expect_bytes(t, decoded[:], transmute([]u8)string("Hello"), "masked payload")
}

@(test)
test_rfc6455_5_7_fragmented_and_ping :: proc(t: ^testing.T) {
	part1 := [5]u8{0x01, 0x03, 'H', 'e', 'l'}
	part2 := [4]u8{0x80, 0x02, 'l', 'o'}
	h1, c1, e1 := frame_header_decode(part1[:])
	testing.expect_value(t, e1, Error.None)
	testing.expect(t, !h1.fin && h1.opcode == .Text, "first fragment header")
	testing.expect_value(t, c1, 2)
	h2, c2, e2 := frame_header_decode(part2[:])
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, h2.fin && h2.opcode == .Continuation, "second fragment header")
	testing.expect_value(t, c2, 2)
	enc1: [16]u8
	n1, ee1 := frame_encode(enc1[:], .Text, transmute([]u8)string("Hel"), {}, false, false)
	testing.expect_value(t, ee1, Error.None)
	expect_bytes(t, enc1[:n1], part1[:], "first fragment encode")
	enc2: [16]u8
	n2, ee2 := frame_encode(enc2[:], .Continuation, transmute([]u8)string("lo"), {}, true, false)
	testing.expect_value(t, ee2, Error.None)
	expect_bytes(t, enc2[:n2], part2[:], "second fragment encode")

	ping := [7]u8{0x89, 0x05, 'H', 'e', 'l', 'l', 'o'}
	ph, pc, pe := frame_header_decode(ping[:])
	testing.expect_value(t, pe, Error.None)
	testing.expect(t, ph.fin && ph.opcode == .Ping && !ph.masked, "ping header")
	testing.expect_value(t, pc, 2)
	pong_rfc := [11]u8{0x8a, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58}
	key := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	pong: [14]u8
	pn, perr := frame_encode(pong[:], .Pong, transmute([]u8)string("Hello"), key, true)
	testing.expect_value(t, perr, Error.None)
	expect_bytes(t, pong[:pn], pong_rfc[:], "masked pong encode")
}

@(test)
test_rfc6455_5_7_length_forms :: proc(t: ^testing.T) {
	payload256: [256]u8
	for i in 0 ..< len(payload256) {
		payload256[i] = u8(i)
	}
	frame256: [4 + 256]u8
	n256, e256 := frame_encode(frame256[:], .Binary, payload256[:], {}, true, false)
	testing.expect_value(t, e256, Error.None)
	testing.expect_value(t, n256, 260)
	expect_bytes(t, frame256[:4], []u8{0x82, 0x7e, 0x01, 0x00}, "256-byte header")
	h256, c256, hd256 := frame_header_decode(frame256[:])
	testing.expect_value(t, hd256, Error.None)
	testing.expect_value(t, c256, 4)
	testing.expect_value(t, h256.payload_len, u64(256))
	expect_bytes(t, frame256[c256:n256], payload256[:], "256-byte payload")

	payload64k := make([]u8, 65536)
	defer delete(payload64k)
	for i in 0 ..< len(payload64k) {
		payload64k[i] = u8(i * 7)
	}
	frame64k := make([]u8, 10 + 65536)
	defer delete(frame64k)
	n64k, e64k := frame_encode(frame64k, .Binary, payload64k, {}, true, false)
	testing.expect_value(t, e64k, Error.None)
	testing.expect_value(t, n64k, 65546)
	expect_bytes(t, frame64k[:10], []u8{0x82, 0x7f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00}, "64 KiB header")
	h64k, c64k, hd64k := frame_header_decode(frame64k[:10])
	testing.expect_value(t, hd64k, Error.None)
	testing.expect_value(t, c64k, 10)
	testing.expect_value(t, h64k.payload_len, u64(65536))
	expect_bytes(t, frame64k[c64k:n64k], payload64k, "64 KiB payload")
}

@(test)
test_invalid_frame_headers_and_encode_errors :: proc(t: ^testing.T) {
	too_short := [1]u8{0x81}
	_, _, e1 := frame_header_decode(too_short[:])
	testing.expect_value(t, e1, Error.Need_More)
	truncated_len := [3]u8{0x81, 0x7e, 0x00}
	_, _, e2 := frame_header_decode(truncated_len[:])
	testing.expect_value(t, e2, Error.Need_More)
	rsv := [2]u8{0xc1, 0x00}
	_, _, e3 := frame_header_decode(rsv[:])
	testing.expect_value(t, e3, Error.Protocol)
	bad_opcode := [2]u8{0x83, 0x00}
	_, _, e4 := frame_header_decode(bad_opcode[:])
	testing.expect_value(t, e4, Error.Protocol)
	fragmented_ping := [2]u8{0x09, 0x00}
	_, _, e5 := frame_header_decode(fragmented_ping[:])
	testing.expect_value(t, e5, Error.Protocol)
	big_ping := [4]u8{0x89, 0x7e, 0x00, 0x7e}
	_, _, e6 := frame_header_decode(big_ping[:])
	testing.expect_value(t, e6, Error.Protocol)
	noncanonical := [4]u8{0x81, 0x7e, 0x00, 0x7d}
	_, _, e7 := frame_header_decode(noncanonical[:])
	testing.expect_value(t, e7, Error.Protocol)
	msb_len := [10]u8{0x82, 0x7f, 0x80, 0, 0, 0, 0, 0, 0, 0}
	_, _, e8 := frame_header_decode(msb_len[:])
	testing.expect_value(t, e8, Error.Protocol)
	short64 := [10]u8{0x82, 0x7f, 0, 0, 0, 0, 0, 0, 0xff, 0xff}
	_, _, e9 := frame_header_decode(short64[:])
	testing.expect_value(t, e9, Error.Protocol)

	big_control: [126]u8
	_, e10 := frame_encode(big_control[:], .Ping, big_control[:], [4]u8{1, 2, 3, 4}, true)
	testing.expect_value(t, e10, Error.Protocol)
	small := [2]u8{}
	_, e11 := frame_encode(small[:], .Text, transmute([]u8)string("abc"), [4]u8{1, 2, 3, 4}, true)
	testing.expect_value(t, e11, Error.Buffer_Too_Small)
	_, e12 := frame_encode(big_control[:], Opcode(3), nil, [4]u8{1, 2, 3, 4}, true)
	testing.expect_value(t, e12, Error.Protocol)
	_, e13 := frame_encode(big_control[:], .Ping, nil, [4]u8{1, 2, 3, 4}, false)
	testing.expect_value(t, e13, Error.Protocol)
}

@(test)
test_utf8_stream_split_and_invalid :: proc(t: ^testing.T) {
	valid := [12]u8{'a', 0xe2, 0x82, 0xac, 0xf0, 0x9d, 0x84, 0x9e, 0xc3, 0xa9, 'z', 0x00}
	for split in 0 ..< len(valid) + 1 {
		state: UTF8_State
		ok1 := utf8_validate_stream(&state, valid[:split])
		ok2 := utf8_validate_stream(&state, valid[split:])
		ok3 := utf8_validate_finish(&state)
		testing.expectf(t, ok1 && ok2 && ok3, "valid utf8 rejected at split %d", split)
	}
	invalid_list := [6][7]u8{
		{0xc0, 0x80, 0, 0, 0, 0, 0},
		{0xe0, 0x80, 0x80, 0, 0, 0, 0},
		{0xed, 0xa0, 0x80, 0, 0, 0, 0},
		{0xf4, 0x90, 0x80, 0x80, 0, 0, 0},
		{0xf5, 0x80, 0x80, 0x80, 0, 0, 0},
		{0x80, 0, 0, 0, 0, 0, 0},
	}
	lens := [6]int{2, 3, 3, 4, 4, 1}
	for idx in 0 ..< len(invalid_list) {
		item := invalid_list[idx]
		testing.expect(t, !utf8_validate(item[:lens[idx]]), "invalid utf8 accepted")
	}
	trunc := [2]u8{0xe2, 0x82}
	state: UTF8_State
	testing.expect(t, utf8_validate_stream(&state, trunc[:]), "prefix should stream")
	testing.expect(t, !utf8_validate_finish(&state), "truncated sequence must fail finish")
	testing.expect(t, !utf8_validate(trunc[:]), "truncated sequence must fail one-shot")
	split_bad := [3]u8{0xe0, 0x80, 0x80}
	s2: UTF8_State
	testing.expect(t, utf8_validate_stream(&s2, split_bad[:1]), "prefix first byte")
	testing.expect(t, !utf8_validate_stream(&s2, split_bad[1:]), "overlong sequence across chunks")
}

@(test)
test_close_code_ranges :: proc(t: ^testing.T) {
	valid := []u16{1000, 1001, 1002, 1003, 1007, 1008, 1009, 1010, 1011, 1012, 1013, 1014, 3000, 3999, 4000, 4999}
	for code in valid {
		testing.expectf(t, close_code_valid(code), "code %d should be valid", code)
	}
	invalid := []u16{0, 1, 999, 1004, 1005, 1006, 1015, 1016, 2999, 5000, 65535}
	for code in invalid {
		testing.expectf(t, !close_code_valid(code), "code %d should be invalid", code)
	}
}
