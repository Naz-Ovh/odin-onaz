// RIPEMD-160 tests: the designers' published vectors (Bosselaers page),
// streaming equivalence across block boundaries, and HASH160 pins.
package ripemd160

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

// stream_digest hashes data through the streaming Context in chunks of
// chunk bytes and returns the digest.
@(private, require_results)
stream_digest :: proc(data: []u8, chunk: int) -> Digest {
	ctx: Context
	init(&ctx)
	pos := 0
	for pos < len(data) {
		end := pos + chunk
		if end > len(data) {
			end = len(data)
		}
		update(&ctx, data[pos:end])
		pos = end
	}
	out: Digest
	final(&ctx, &out)
	return out
}

@(test)
test_official_vectors :: proc(t: ^testing.T) {
	cases := [6]struct {
		msg:  string,
		want: string,
	}{
		{"", "9c1185a5c5e9fc54612808977ee8f548b2258d31"},
		{"a", "0bdc9d2d256b3ee9daae347be6f4dc835a467ffe"},
		{"abc", "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc"},
		{"message digest", "5d0689ef49d2fae572b881b123a85ffa21595f36"},
		{"abcdefghijklmnopqrstuvwxyz", "f71c27109c692c1b56bbdceb5b9d2865b3708dbc"},
		{"12345678901234567890123456789012345678901234567890123456789012345678901234567890", "9b752e45573d4b39f4dbd3323cab82bf63326bfb"},
	}
	for c in cases {
		got := hash(transmute([]u8)c.msg)
		want: Digest
		testing.expect(t, hex_fill(c.want, want[:]))
		testing.expectf(t, bytes_match(got[:], want[:]), "ripemd160(%q) mismatch", c.msg)
	}
}

@(test)
test_streaming_matches_one_shot :: proc(t: ^testing.T) {
	msgs := [4]string{
		"",
		"abc",
		"abcdefghijklmnopqrstuvwxyz",
		"12345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890",
	}
	chunks := [5]int{1, 3, 55, 63, 64}
	for m in msgs {
		data := transmute([]u8)m
		want := hash(data)
		for chunk in chunks {
			got := stream_digest(data, chunk)
			testing.expectf(t, got == want, "chunk=%d len=%d mismatch", chunk, len(data))
		}
	}
}

@(test)
test_padding_boundaries :: proc(t: ^testing.T) {
	// Lengths around the 55/56-byte padding boundary and the 64-byte
	// block boundary: streaming (7-byte chunks) must match one-shot.
	for n in 0 ..< 130 {
		data := make([]u8, n)
		defer delete(data)
		for i in 0 ..< n {
			data[i] = u8(i)
		}
		want := hash(data)
		got := stream_digest(data, 7)
		testing.expectf(t, got == want, "len=%d mismatch", n)
	}
}

@(test)
test_hash160_vectors :: proc(t: ^testing.T) {
	cases := [3]struct {
		msg:  string,
		want: string,
	}{
		{"", "b472a266d0bd89c13706a4132ccfb16f7c3b9fcb"},
		{"abc", "bb1be98c142444d7a56aa3981c3942a978e4dc33"},
		{"message digest", "c0f5356420849b03a32ddfa5f9204f41392bad94"},
	}
	for c in cases {
		got := hash160(transmute([]u8)c.msg)
		want: Digest
		testing.expect(t, hex_fill(c.want, want[:]))
		testing.expectf(t, bytes_match(got[:], want[:]), "hash160(%q) mismatch", c.msg)
	}
}
