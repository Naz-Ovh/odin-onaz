// Blowfish tests: Schneier's official vectors, key-size limits,
// in-place encryption, reset, and Eksblowfish salt behaviour.
package blowfish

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
hex_fill :: proc(s: string, dst: []u8) -> bool {
	if len(s) != 2 * len(dst) {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_value(s[2 * i])
		lo, ok_lo := hex_value(s[2 * i + 1])
		if !ok_hi || !ok_lo {
			return false
		}
		dst[i] = (hi << 4) | lo
	}
	return true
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

@(test)
test_official_vectors :: proc(t: ^testing.T) {
	cases := [?]struct {
		key, pt, ct: string,
	}{
		{"0000000000000000", "0000000000000000", "4EF997456198DD78"},
		{"FFFFFFFFFFFFFFFF", "FFFFFFFFFFFFFFFF", "51866FD5B85ECB8A"},
		{"3000000000000000", "1000000000000001", "7D856F9A613063F2"},
		{"1111111111111111", "1111111111111111", "2466DD878B963C9D"},
		{"0123456789ABCDEF", "1111111111111111", "61F9C3802281B096"},
		{"1111111111111111", "0123456789ABCDEF", "7D0CC630AFDA1EC7"},
		{"FEDCBA9876543210", "0123456789ABCDEF", "0ACEAB0FC6A0A28D"},
		{"7CA110454A1A6E57", "01A1D6D039776742", "59C68245EB05282B"},
		{"0131D9619DC1376E", "5CD54CA83DEF57DA", "B1B8CC0B250F09A0"},
		{"07A1133E4A0B2686", "0248D43806F67172", "1730E5778BEA1DA4"},
		{"3849674C2602319E", "51454B582DDF440A", "A25E7856CF2651EB"},
		{"04B915BA43FEB5B6", "42FD443059577FA2", "353882B109CE8F1A"},
	}
	for c in cases {
		key, pt, want: [8]u8
		testing.expect(t, hex_fill(c.key, key[:]))
		testing.expect(t, hex_fill(c.pt, pt[:]))
		testing.expect(t, hex_fill(c.ct, want[:]))
		cipher: Cipher
		testing.expect_value(t, init(&cipher, key[:]), Error.None)
		got: [8]u8
		encrypt_block(&cipher, got[:], pt[:])
		testing.expectf(t, bytes_match(got[:], want[:]), "encrypt %s mismatch: %X", c.key, got)
		back: [8]u8
		decrypt_block(&cipher, back[:], got[:])
		testing.expectf(t, bytes_match(back[:], pt[:]), "decrypt %s mismatch: %X", c.key, back)
		reset(&cipher)
	}
}

@(test)
test_key_sizes_and_in_place :: proc(t: ^testing.T) {
	cipher: Cipher
	testing.expect_value(t, init(&cipher, nil), Error.Invalid_Key_Size)
	key73: [73]u8
	testing.expect_value(t, init(&cipher, key73[:]), Error.Invalid_Key_Size)

	// All-zero keys cycle zero words, so every valid key length matches
	// the official all-zero vector.
	want: [8]u8
	testing.expect(t, hex_fill("4EF997456198DD78", want[:]))
	for key_len in ([?]int{1, 8, 56, 72}) {
		key := make([]u8, key_len)
		defer delete(key)
		testing.expect_value(t, init(&cipher, key), Error.None)
		block: [8]u8
		encrypt_block(&cipher, block[:], block[:])
		testing.expectf(t, bytes_match(block[:], want[:]), "key_len=%d mismatch", key_len)
		decrypt_block(&cipher, block[:], block[:])
		expect_zero: [8]u8
		testing.expect(t, bytes_match(block[:], expect_zero[:]))
		reset(&cipher)
	}
	testing.expect_value(t, init_salted(&cipher, []u8{1}, nil), Error.Invalid_Salt_Size)
	testing.expect_value(t, init_salted(&cipher, nil, []u8{1}), Error.Invalid_Key_Size)
}

@(test)
test_salted_differs_and_reset_zeroes :: proc(t: ^testing.T) {
	key := []u8{'s', 'e', 'c', 'r', 'e', 't'}
	salt := []u8{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	plain: [8]u8
	plain_c := make([]u8, len(plain))
	defer delete(plain_c)
	for i in 0 ..< len(plain) {
		plain[i] = u8(i * 17 + 3)
	}
	a, b: Cipher
	testing.expect_value(t, init(&a, key), Error.None)
	testing.expect_value(t, init_salted(&b, key, salt), Error.None)
	ct_a, ct_b: [8]u8
	encrypt_block(&a, ct_a[:], plain[:])
	encrypt_block(&b, ct_b[:], plain[:])
	testing.expect(t, !bytes_match(ct_a[:], ct_b[:]))
	// Uninitialized ciphers leave buffers untouched.
	zero: Cipher
	copy(plain_c, plain[:])
	encrypt_block(&zero, plain_c, plain_c)
	testing.expect(t, bytes_match(plain_c, plain[:]))
	reset(&a)
	testing.expect(t, !a.initialized)
	testing.expect(t, a.p == {} && a.s == {})
}
