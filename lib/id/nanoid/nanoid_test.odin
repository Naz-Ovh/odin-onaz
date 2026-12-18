#+build !freestanding
#+build !js
package nanoid

import "core:mem"
import "core:testing"

@(test)
test_alphabet_init :: proc(t: ^testing.T) {
	alpha, err := alphabet_init(DEFAULT_ALPHABET)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, alpha.len, u16(64))
	testing.expect_value(t, alpha.mask, u8(63))
	testing.expect(t, alpha.is_pow2)

	a2, e2 := alphabet_init("ab")
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, a2.mask, u8(1))
	testing.expect(t, a2.is_pow2)

	a3, e3 := alphabet_init("abc")
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, a3.mask, u8(3))
	testing.expect(t, !a3.is_pow2)

	all: [256]u8
	for i in 0 ..< 256 {
		all[i] = u8(i)
	}
	a256, e256 := alphabet_init(string(all[:]))
	testing.expect_value(t, e256, Error.None)
	testing.expect_value(t, a256.len, u16(256))

	_, e0 := alphabet_init("")
	testing.expect_value(t, e0, Error.Invalid_Alphabet)
	_, e1 := alphabet_init("a")
	testing.expect_value(t, e1, Error.Invalid_Alphabet)
	_, eb := alphabet_init(strings_repeat('x', 257))
	testing.expect_value(t, eb, Error.Invalid_Alphabet)
}

@(private)
strings_repeat :: proc(ch: u8, n: int) -> string {
	@(static) buf: [300]u8
	for i in 0 ..< n {
		buf[i] = ch
	}
	return string(buf[:n])
}

@(test)
test_recommended_step :: proc(t: ^testing.T) {
	testing.expect_value(t, recommended_step(64, 21), 21)
	testing.expect_value(t, recommended_step(256, 10), 10)
	testing.expect_value(t, recommended_step(4, 7), 7)
	testing.expect(t, recommended_step(3, 10) >= 10)
	testing.expect(t, recommended_step(129, 10) >= 10)
	testing.expect_value(t, recommended_step(1, 10), 0)
	testing.expect_value(t, recommended_step(64, 0), 0)
	testing.expect_value(t, recommended_step(257, 5), 0)
}

@(test)
test_from_entropy_default :: proc(t: ^testing.T) {
	entropy := []u8{0, 1, 2, 11, 12, 37, 38, 63}
	dst: [8]u8
	s, err := from_entropy_into(dst[:], entropy)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, "_-09azAZ")

	empty: [0]u8
	_, e0 := from_entropy_into(empty[:], entropy)
	testing.expect_value(t, e0, Error.Invalid_Length)
	_, e1 := from_entropy_into(dst[:], entropy[:7])
	testing.expect_value(t, e1, Error.Insufficient_Entropy)

	long_dst: [25]u8
	long_ent: [25]u8
	for i in 0 ..< 25 {
		long_ent[i] = u8(i * 7)
	}
	ls, le := from_entropy_into(long_dst[:], long_ent[:])
	testing.expect_value(t, le, Error.None)
	testing.expect_value(t, len(ls), 25)
	testing.expect(t, is_valid_default(ls))
}

@(test)
test_from_entropy_custom_pow2_and_rejection :: proc(t: ^testing.T) {
	alpha4, e4 := alphabet_init("0123")
	testing.expect_value(t, e4, Error.None)
	dst4: [4]u8
	s4, c4, err4 := from_entropy_custom_into(dst4[:], alpha4, []u8{3, 1, 2, 0})
	testing.expect_value(t, err4, Error.None)
	testing.expect_value(t, s4, "3120")
	testing.expect_value(t, c4, 4)

	_, _, short_err := from_entropy_custom_into(dst4[:], alpha4, []u8{0, 1, 2})
	testing.expect_value(t, short_err, Error.Insufficient_Entropy)

	alpha3, e3 := alphabet_init("abc")
	testing.expect_value(t, e3, Error.None)
	dst3: [3]u8
	s3, c3, err3 := from_entropy_custom_into(dst3[:], alpha3, []u8{3, 0, 1, 2})
	testing.expect_value(t, err3, Error.None)
	testing.expect_value(t, s3, "abc")
	testing.expect_value(t, c3, 4)

	part, cpart, perr := from_entropy_custom_into(dst3[:], alpha3, []u8{3, 0, 3})
	testing.expect_value(t, perr, Error.Insufficient_Entropy)
	testing.expect_value(t, part, "a")
	testing.expect_value(t, cpart, 3)

	empty: [0]u8
	_, _, e_len := from_entropy_custom_into(empty[:], alpha3, []u8{0})
	testing.expect_value(t, e_len, Error.Invalid_Length)
	_, _, e_alpha := from_entropy_custom_into(dst3[:], {}, []u8{0, 1, 2})
	testing.expect_value(t, e_alpha, Error.Invalid_Alphabet)
}

@(test)
test_from_entropy_custom_256 :: proc(t: ^testing.T) {
	buf: [256]u8
	for i in 0 ..< 256 {
		buf[i] = u8(i)
	}
	alpha, err := alphabet_init(string(buf[:]))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, alpha.len, u16(256))
	testing.expect_value(t, alpha.mask, u8(0xff))
	testing.expect(t, alpha.is_pow2)
	dst: [256]u8
	s, consumed, gerr := from_entropy_custom_into(dst[:], alpha, buf[:])
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, consumed, 256)
	testing.expect_value(t, len(s), 256)
	testing.expect_value(t, dst[0], u8(0))
	testing.expect_value(t, dst[255], u8(255))
}

@(test)
test_uniform_distribution :: proc(t: ^testing.T) {
	// Default alphabet: 256 entropy values cover every char exactly 4 times.
	dst: [256]u8
	ent: [256]u8
	for i in 0 ..< 256 {
		ent[i] = u8(i)
	}
	_, err := from_entropy_into(dst[:], ent[:])
	testing.expect_value(t, err, Error.None)
	counts: [256]int
	for b in dst {
		counts[b] += 1
	}
	alphabet := DEFAULT_ALPHABET
	for i in 0 ..< len(alphabet) {
		testing.expect_value(t, counts[alphabet[i]], 4)
	}

	// Non-power-of-two alphabet 3: rejection removes index 3, so counts match.
	alpha, aerr := alphabet_init("abc")
	testing.expect_value(t, aerr, Error.None)
	total := 3000
	out: [3000]u8
	src: [6000]u8
	for i in 0 ..< len(src) {
		src[i] = u8(i & 0xff)
	}
	// Feed entropy in chunks; 4-byte cycles yield 3 chars each.
	got := 0
	pos := 0
	for got < total {
		p, c, cerr := from_entropy_custom_into(out[got:], alpha, src[pos:len(src)])
		got += len(p)
		pos += c
		if cerr != .None && cerr != .Insufficient_Entropy {
			testing.expect_value(t, cerr, Error.None)
			return
		}
		if len(p) == 0 {
			break
		}
	}
	testing.expect_value(t, got, total)
	freq: [3]int
	for b in out[:total] {
		switch b {
		case 'a': freq[0] += 1
		case 'b': freq[1] += 1
		case 'c': freq[2] += 1
		case: testing.expectf(t, false, "unexpected char %v", b)
		}
	}
	testing.expect_value(t, freq[0], 1000)
	testing.expect_value(t, freq[1], 1000)
	testing.expect_value(t, freq[2], 1000)
}

@(test)
test_validators :: proc(t: ^testing.T) {
	testing.expect(t, is_valid_default("_-09azAZ"))
	testing.expect(t, !is_valid_default(""))
	testing.expect(t, !is_valid_default("abc!"))
	testing.expect(t, !is_valid_default("abc "))

	alpha, err := alphabet_init("abcdef")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, is_valid_custom("fedcba", alpha))
	testing.expect(t, !is_valid_custom("", alpha))
	testing.expect(t, !is_valid_custom("abcg", alpha))
	testing.expect(t, !is_valid_custom("abc", {}))
}

@(test)
test_os_generators :: proc(t: ^testing.T) {
	buf: [37]u8
	s, err := generate_into(buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(s), 37)
	testing.expect(t, is_valid_default(s))

	alpha, aerr := alphabet_init("abcdef")
	testing.expect_value(t, aerr, Error.None)
	cs, cerr := generate_custom_into(buf[:], alpha)
	testing.expect_value(t, cerr, Error.None)
	testing.expect(t, is_valid_custom(cs, alpha))

	fixed := new_fixed()
	testing.expect(t, is_valid_default(string(fixed[:])))

	s1, e1 := new()
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, len(s1), DEFAULT_LEN)
	testing.expect(t, is_valid_default(s1))
	delete(s1)

	s2, e2 := new_len(300)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(s2), 300)
	testing.expect(t, is_valid_default(s2))
	delete(s2)

	s3, e3 := new_custom(41, alpha)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(s3), 41)
	testing.expect(t, is_valid_custom(s3, alpha))
	delete(s3)

	_, ez := new_len(0)
	testing.expect_value(t, ez, Error.Invalid_Length)
	_, en := new_len(-5)
	testing.expect_value(t, en, Error.Invalid_Length)
	_, ec := new_custom(0, alpha)
	testing.expect_value(t, ec, Error.Invalid_Length)
	_, eb := new_custom(5, {})
	testing.expect_value(t, eb, Error.Invalid_Alphabet)
	_, eg := generate_into(nil)
	testing.expect_value(t, eg, Error.Invalid_Length)
}

@(test)
test_zero_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	alpha, aerr := alphabet_init(DEFAULT_ALPHABET)
	custom, cerr := alphabet_init("abcdef")
	buf1: [64]u8
	buf2: [64]u8
	s1, e1 := generate_into(buf1[:])
	cs, e2 := generate_custom_into(buf2[:], custom)
	fixed := new_fixed()
	step := recommended_step(64, DEFAULT_LEN)
	ok1 := is_valid_default(s1)
	ok2 := is_valid_custom(cs, custom)
	ok3 := is_valid_default(string(fixed[:]))

	context.allocator = old
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, ok1)
	testing.expect(t, ok2)
	testing.expect(t, ok3)
	testing.expect(t, step > 0)
	testing.expect(t, alpha.is_pow2)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.total_allocation_count, i64(0))
}
