package ws_codec

// The SIMD paths must give the verdict and the bytes of the plain paths.

import "core:math/rand"
import "core:testing"

// Bytes that sit on the edges of the UTF-8 ranges come up often.
@(private = "file")
EDGES := [?]u8{
	0x00, 0x41, 0x7f, 0x80, 0x8f, 0x90, 0x9f, 0xa0, 0xbf, 0xc0, 0xc1, 0xc2, 0xdf, 0xe0, 0xe1,
	0xec, 0xed, 0xee, 0xef, 0xf0, 0xf1, 0xf3, 0xf4, 0xf5, 0xfe, 0xff,
}

@(private = "file")
PIECES := [?]string{
	"a", " ", "hello, plain ascii run ", "\u00e9", "\u07ff", "\u0800", "\u4e16\u754c", "\ud7ff",
	"\ue000", "\uffff", "\U00010000", "\U0001F600", "\U0010FFFF",
}

// fill writes mostly valid text, with a few edge bytes thrown in when damage is set.
@(private = "file")
fill :: proc(out: []u8, damage: bool) {
	i := 0
	for i < len(out) {
		piece := PIECES[rand.int_max(len(PIECES))]
		if rand.int_max(3) == 0 {
			piece = PIECES[0]
		}
		if i + len(piece) > len(out) {
			out[i] = 'z'
			i += 1
			continue
		}
		i += copy(out[i:], piece)
	}
	if damage && len(out) > 0 {
		for _ in 0 ..< 1 + rand.int_max(3) {
			out[rand.int_max(len(out))] = EDGES[rand.int_max(len(EDGES))]
		}
	}
}

@(private = "file")
plain_valid :: proc(data: []u8) -> bool {
	state: UTF8_State
	return utf8_scalar(&state, data) && utf8_validate_finish(&state)
}

@(test)
test_utf8_simd_matches_plain_at_every_length_and_offset :: proc(t: ^testing.T) {
	backing: [64 + 300]u8
	for length in 0 ..= 300 {
		for offset in 0 ..< 64 {
			data := backing[offset:offset + length]
			fill(data, rand.int_max(2) == 0)
			want := plain_valid(data)
			if !testing.expect_value(t, utf8_validate(data), want) {
				testing.expectf(t, false, "length %d offset %d: %x", length, offset, data)
				return
			}
		}
	}
}

@(test)
test_utf8_simd_matches_plain_on_every_short_sequence :: proc(t: ^testing.T) {
	// Every pair and every triple of edge bytes, placed across the block border.
	data: [96]u8
	for &b in data {
		b = 'a'
	}
	for at in ([?]int{0, 29, 30, 31, 32, 61, 62, 63, 64, 93}) {
		for a in EDGES {
			for b in EDGES {
				for c in EDGES {
					data[at], data[at + 1], data[at + 2] = a, b, c
					if utf8_validate(data[:]) != plain_valid(data[:]) || utf8_validate(data[:at + 3]) != plain_valid(data[:at + 3]) {
						testing.expectf(t, false, "at %d: %2x %2x %2x", at, a, b, c)
						return
					}
					data[at], data[at + 1], data[at + 2] = 'a', 'a', 'a'
				}
			}
		}
	}
}

@(test)
test_utf8_open_sequence_at_block_edge :: proc(t: ^testing.T) {
	// A sequence left open at a 32-byte block edge must be completed by a
	// continuation byte, not by ASCII, and a pure ASCII run stays valid.
	data: [64]u8
	for i in 0 ..< len(data) {
		data[i] = 'a'
	}
	testing.expect(t, utf8_validate(data[:40]))
	data[31] = 0xc3
	testing.expect(t, !utf8_validate(data[:]))
	testing.expect(t, !plain_valid(data[:]))
	data[32] = 0xa9
	testing.expect(t, utf8_validate(data[:]))
	// The same split through the fused unmask-and-validate path.
	key := [4]u8{1, 2, 3, 4}
	masked: [64]u8
	for x, i in data {
		masked[i] = x ~ key[i % 4]
	}
	testing.expect(t, unmask_validate_text(masked[:], key))
	testing.expectf(t, string(masked[:]) == string(data[:]), "unmasked bytes differ")
	data[30] = 0xe0
	data[31] = 0xa0
	data[32] = 'a'
	for x, i in data {
		masked[i] = x ~ key[i % 4]
	}
	testing.expect(t, !unmask_validate_text(masked[:], key))
}

@(test)
test_utf8_stream_matches_plain_at_every_split :: proc(t: ^testing.T) {
	data: [200]u8
	for _ in 0 ..< 60 {
		fill(data[:], rand.int_max(2) == 0)
		for split in 0 ..= len(data) {
			fast, plain: UTF8_State
			a := utf8_validate_stream(&fast, data[:split])
			b := utf8_scalar(&plain, data[:split])
			testing.expect_value(t, a, b)
			if a {
				testing.expect_value(t, fast.need, plain.need)
			}
			a = utf8_validate_stream(&fast, data[split:])
			b = utf8_scalar(&plain, data[split:])
			testing.expect_value(t, a, b)
			done := utf8_validate_finish(&fast)
			if !testing.expect_value(t, done, utf8_validate_finish(&plain)) || testing.failed(t) {
				testing.expectf(t, false, "split %d: %x", split, data[:])
				return
			}
		}
	}
}

@(test)
test_unmask_validate_matches_two_passes :: proc(t: ^testing.T) {
	clear: [300]u8
	one, two: [64 + 300]u8
	for length in 0 ..= 300 {
		for offset in 0 ..< 64 {
			key := [4]u8{u8(rand.uint32()), u8(rand.uint32()), u8(rand.uint32()), u8(rand.uint32())}
			fill(clear[:length], rand.int_max(3) == 0)
			a := one[offset:offset + length]
			b := two[offset:offset + length]
			for x, i in clear[:length] {
				a[i] = x ~ key[i % 4]
			}
			copy(b, a)
			mask_apply(b, key, 0)
			valid := unmask_validate_text(a, key)
			if !testing.expect_value(t, valid, plain_valid(b)) {
				return
			}
			if valid && !testing.expectf(t, string(a) == string(b), "length %d offset %d", length, offset) {
				return
			}
		}
	}
}

@(test)
test_mask_apply_matches_bytewise :: proc(t: ^testing.T) {
	fast: [64 + 300]u8
	plain: [300]u8
	for length in 0 ..= 300 {
		for offset in 0 ..< 64 {
			key := [4]u8{u8(rand.uint32()), u8(rand.uint32()), u8(rand.uint32()), u8(rand.uint32())}
			phase := rand.int_max(8)
			data := fast[offset:offset + length]
			for &b, i in data {
				b = u8(rand.uint32())
				plain[i] = b ~ key[(phase + i) % 4]
			}
			mask_apply(data, key, phase)
			if !testing.expectf(t, string(data) == string(plain[:length]), "length %d offset %d phase %d", length, offset, phase) {
				return
			}
		}
	}
}
