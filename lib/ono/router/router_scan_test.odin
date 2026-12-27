package router

import "core:testing"

@(private)
SCAN_ALPHABET := [?]u8{'/', 'a', 0, 0xaf, 0xff, 0x2e, 0x30, 'x'}

// find_slash reads in blocks and a masked tail; it must agree with a byte loop for every length and start.
@(test)
test_find_slash_matches_byte_loop :: proc(t: ^testing.T) {
	rng := Rng{state = 0x1234_5678_9abc_def1}
	for n in 0 ..= 70 {
		for _ in 0 ..< 150 {
			buf := make([]u8, n) // Exactly n bytes, so that a read past the end shows in the memory checks.
			defer delete(buf)
			slash_percent := rng_below(&rng, 12) * 3
			for &b in buf {
				b = '/' if rng_chance(&rng, slash_percent) else SCAN_ALPHABET[rng_below(&rng, len(SCAN_ALPHABET))]
			}
			for start in 0 ..= n {
				want := n
				for i in start ..< n {
					if buf[i] == '/' {
						want = i
						break
					}
				}
				got := find_slash(raw_data(buf), n, start)
				if got != want {
					testing.expectf(t, false, "find_slash n=%d start=%d: got %d want %d in %v", n, start, got, want, buf)
					return
				}
			}
		}
	}
}

// text_matches compares eight bytes at once for a short text; it must agree with a plain comparison.
@(test)
test_text_matches_matches_plain_compare :: proc(t: ^testing.T) {
	rng := Rng{state = 0x0fed_cba9_8765_4321}
	for tl in 0 ..= 40 {
		for avail in 0 ..= 40 {
			for _ in 0 ..< 12 {
				text := make([]u8, tl + TEXT_PAD) // The padding is zero, as in the compiled tables.
				path := make([]u8, avail)
				defer delete(text)
				defer delete(path)
				for i in 0 ..< tl {
					text[i] = SCAN_ALPHABET[rng_below(&rng, len(SCAN_ALPHABET))]
				}
				copy(path, text[:tl])
				for i in tl ..< avail {
					path[i] = SCAN_ALPHABET[rng_below(&rng, len(SCAN_ALPHABET))]
				}
				if tl > 0 && avail > 0 && rng_chance(&rng, 60) {
					path[rng_below(&rng, avail)] ~= u8(1 + rng_below(&rng, 255))
				}
				want := avail >= tl
				for i in 0 ..< min(tl, avail) {
					want &&= path[i] == text[i]
				}
				got := text_matches(raw_data(path), raw_data(text), avail, tl)
				if got != want {
					testing.expectf(t, false, "text_matches tl=%d avail=%d: got %v want %v, text %v path %v", tl, avail, got, want, text[:tl], path)
					return
				}
			}
		}
	}
}
