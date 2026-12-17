// Tests use the Bitcoin Core base58_encode_decode.json vectors (MIT),
// invalid-character and Base58Check cases, and round trips.
package base58

import "core:testing"

@(private, require_results)
hex_value :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return 10 + (c - 'a'), true
	}
	if c >= 'A' && c <= 'F' {
		return 10 + (c - 'A'), true
	}
	return 0, false
}

@(private, require_results)
hex_decode :: proc(s: string, dst: []u8) -> int {
	if len(s) % 2 != 0 || len(dst) < len(s) / 2 {
		return -1
	}
	for i in 0 ..< len(s) / 2 {
		hi, ok_hi := hex_value(s[2 * i])
		lo, ok_lo := hex_value(s[2 * i + 1])
		if !ok_hi || !ok_lo {
			return -1
		}
		dst[i] = (hi << 4) | lo
	}
	return len(s) / 2
}

@(private, require_results)
bytes_match :: proc(a, b: []u8) -> bool {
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
check_vector :: proc(t: ^testing.T, hex: string, encoded: string) {
	raw: [512]u8
	raw_len := hex_decode(hex, raw[:])
	testing.expectf(t, raw_len >= 0, "bad hex in test vector")
	data := raw[:raw_len]
	got := encode(data)
	defer delete(got)
	testing.expectf(t, got == encoded, "encode(%s) = %s want %s", hex, got, encoded)
	decoded, err := decode(encoded)
	defer delete(decoded)
	testing.expectf(t, err == .None, "decode(%s) err %v", encoded, err)
	testing.expectf(t, bytes_match(decoded, data), "decode(%s) mismatch", encoded)
	enc_buf: [1024]u8
	n, eerr := encode_into(enc_buf[:], data)
	testing.expectf(t, eerr == .None && string(enc_buf[:n]) == encoded, "encode_into mismatch for %s", hex)
	dec_buf: [512]u8
	dn, derr := decode_into(dec_buf[:], encoded)
	testing.expectf(t, derr == .None && bytes_match(dec_buf[:dn], data), "decode_into mismatch for %s", hex)
	testing.expectf(t, encoded_len_max(len(data)) >= n, "encoded_len_max too small for %s", hex)
	testing.expectf(t, decoded_len_max(len(encoded)) >= dn, "decoded_len_max too small for %s", hex)
}

@(test)
test_bitcoin_core_vectors :: proc(t: ^testing.T) {
	check_vector(t, "", "")
	check_vector(t, "61", "2g")
	check_vector(t, "626262", "a3gV")
	check_vector(t, "636363", "aPEr")
	check_vector(t, "73696d706c792061206c6f6e6720737472696e67", "2cFupjhnEsSn59qHXstmK2ffpLv2")
	check_vector(t, "00eb15231dfceb60925886b67d065299925915aeb172c06647", "1NS17iag9jJgTHD1VXjvLCEnZuQ3rJDE9L")
	check_vector(t, "516b6fcd0f", "ABnLTmg")
	check_vector(t, "bf4f89001e670274dd", "3SEo3LWLoPntC")
	check_vector(t, "572e4794", "3EFU7m")
	check_vector(t, "ecac89cad93923c02321", "EJDM8drfXA6uyA")
	check_vector(t, "10c8511e", "Rt5zm")
	check_vector(t, "00000000000000000000", "1111111111")
	check_vector(t, "00000000000000000000000000000000000000000000000000000000000000000000000000000000", "1111111111111111111111111111111111111111")
	check_vector(t, "00000000000000000000000000000000000000000000000000000000000000000000000000000001", "1111111111111111111111111111111111111112")
	check_vector(t, "0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000ec39d04c37e71e5d591881f6", "111111111111111111111111111111111111111111111111111111111111111111111111111111111111115TYzLYH1udmLdzCLM")
	check_vector(t, "000111d38e5fc9071ffcd20b4a763cc9ae4f252bb4e48fd66a835e252ada93ff480d6dd43dc62a641155a5", "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
	check_vector(t, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff", "1cWB5HCBdLjAuqGGReWE3R3CguuwSjw6RHn39s2yuDRTS5NsBgNiFpWgAnEx6VQi8csexkgYw3mdYrMHr8x9i7aEwP8kZ7vccXWqKDvGv3u1GxFKPuAkn8JCPPGDMf3vMMnbzm6Nh9zh1gcNsMvH3ZNLmP5fSG6DGbbi2tuwMWPthr4boWwCxf7ewSgNQeacyozhKDDQQ1qL5fQFUW52QKUZDZ5fw3KXNQJMcNTcaB723LchjeKun7MuGW5qyCBZYzA1KjofN1gYBV3NqyhQJ3Ns746GNuf9N2pQPmHz4xpnSrrfCvy6TVVz5d4PdrjeshsWQwpZsZGzvbdAdN8MKV5QsBDY")
	check_vector(t, "271F359E", "zzzzy")
	check_vector(t, "271F359F", "zzzzz")
	check_vector(t, "271F35A0", "211111")
	check_vector(t, "271F35A1", "211112")
}

@(test)
test_leading_zeros_and_empty :: proc(t: ^testing.T) {
	check_vector(t, "00", "1")
	check_vector(t, "0000", "11")
	check_vector(t, "0061", "12g")
	s := encode({})
	defer delete(s)
	testing.expect_value(t, s, "")
	d, err := decode("")
	defer delete(d)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(d), 0)
	one, oerr := decode("1")
	defer delete(one)
	testing.expect_value(t, oerr, Error.None)
	testing.expect(t, bytes_match(one, {0}))
}

@(test)
test_invalid_characters :: proc(t: ^testing.T) {
	cases := [8]string{"0", "O", "I", "l", " ", "2g0", "12l", "-1"}
	for c in cases {
		got, err := decode(c)
		defer delete(got)
		testing.expectf(t, err == .Invalid_Character, "decode(%q) err=%v want Invalid_Character", c, err)
		buf: [16]u8
		_, ierr := decode_into(buf[:], c)
		testing.expectf(t, ierr == .Invalid_Character, "decode_into(%q) err=%v", c, ierr)
	}
}

@(test)
test_buffer_too_small :: proc(t: ^testing.T) {
	small: [2]u8
	n, err := encode_into(small[:], transmute([]u8)string("simply a long string"))
	testing.expect_value(t, n, 0)
	testing.expect_value(t, err, Error.Buffer_Too_Small)
	dn, derr := decode_into(small[:], "2cFupjhnEsSn59qHXstmK2ffpLv2")
	testing.expect_value(t, dn, 0)
	testing.expect_value(t, derr, Error.Buffer_Too_Small)
	zero1: [0]u8
	zn, zerr := encode_into(zero1[:], {})
	testing.expect_value(t, zn, 0)
	testing.expect_value(t, zerr, Error.None)
}

@(test)
test_check_vectors :: proc(t: ^testing.T) {
	// Payload 0x00 || 010966776006953d5567439e5e39f86a0d273bee.
	payload: [21]u8
	n0 := hex_decode("00", payload[:1])
	testing.expect_value(t, n0, 1)
	n1 := hex_decode("010966776006953d5567439e5e39f86a0d273bee", payload[1:])
	testing.expect_value(t, n1, 20)
	enc := check_encode(payload[:])
	defer delete(enc)
	testing.expect_value(t, enc, "16UwLL9Risc3QfPqBUvKofHmBQ7wMtjvM")
	dec, err := check_decode(enc)
	defer delete(dec)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, bytes_match(dec, payload[:]))
	// Low-level forms agree.
	ebuf: [64]u8
	en, eerr := check_encode_into(ebuf[:], payload[:])
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, string(ebuf[:en]), enc)
	dbuf: [64]u8
	dn, derr := check_decode_into(dbuf[:], enc)
	testing.expect_value(t, derr, Error.None)
	testing.expect(t, bytes_match(dbuf[:dn], payload[:]))
	// Corrupted checksum and truncated forms are rejected.
	bad, berr := check_decode("16UwLL9Risc3QfPqBUvKofHmBQ7wMtjvN")
	defer delete(bad)
	testing.expect_value(t, berr, Error.Invalid_Checksum)
	short, serr := check_decode("1")
	defer delete(short)
	testing.expect_value(t, serr, Error.Invalid_Length)
	empty_enc := check_encode({})
	defer delete(empty_enc)
	empty_dec, e2err := check_decode(empty_enc)
	defer delete(empty_dec)
	testing.expect_value(t, e2err, Error.None)
	testing.expect_value(t, len(empty_dec), 0)
}

@(test)
test_round_trips :: proc(t: ^testing.T) {
	data: [96]u8
	for len_ in 0 ..< 96 {
		for i in 0 ..< len_ {
			data[i] = u8((i * 37 + len_ * 11) % 256)
		}
		if len_ >= 2 {
			data[0] = 0
		}
		if len_ >= 3 {
			data[1] = 0
		}
		enc := encode(data[:len_])
		dec, err := decode(enc)
		testing.expectf(t, err == .None, "roundtrip len=%d err=%v enc=%s", len_, err, enc)
		testing.expectf(t, bytes_match(dec, data[:len_]), "roundtrip len=%d mismatch enc=%s", len_, enc)
		delete(dec)
		delete(enc)
	}
}
