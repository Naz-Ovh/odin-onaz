#+build !freestanding
#+build !js
package ulid

import "core:mem"
import "core:strings"
import "core:testing"

@(private)
expect_ulid :: proc(t: ^testing.T, got, want: Ulid) {
	testing.expect(t, got == want)
}

@(private)
expect_parse_error :: proc(t: ^testing.T, s: string, want: Error) {
	_, err := parse(s)
	testing.expect_value(t, err, want)
}

@(private)
expect_strict_parse_error :: proc(t: ^testing.T, s: string, want: Error) {
	_, err := parse_strict(s)
	testing.expect_value(t, err, want)
}

@(test)
test_parts_layout_and_inspectors :: proc(t: ^testing.T) {
	testing.expect(t, is_nil(NIL))
	testing.expect(t, is_nil(Ulid{}))
	testing.expect(t, is_max(MAX))
	testing.expect(t, !is_nil(MAX))
	testing.expect(t, !is_max(NIL))
	testing.expect_value(t, compare(NIL, MAX), -1)
	testing.expect_value(t, compare(MAX, NIL), 1)
	testing.expect_value(t, compare(MAX, MAX), 0)

	r := [10]u8{0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99}
	u, err := from_parts(0x0123456789ab, r)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, u[0], u8(0x01))
	testing.expect_value(t, u[1], u8(0x23))
	testing.expect_value(t, u[2], u8(0x45))
	testing.expect_value(t, u[3], u8(0x67))
	testing.expect_value(t, u[4], u8(0x89))
	testing.expect_value(t, u[5], u8(0xab))
	testing.expect_value(t, timestamp_ms(u), u64(0x0123456789ab))
	testing.expect(t, entropy(u) == r)
	testing.expect(t, from_bytes(to_bytes(u)) == u)

	zero, err0 := from_parts(0, [10]u8{})
	testing.expect_value(t, err0, Error.None)
	expect_ulid(t, zero, NIL)

	u_max, errm := from_parts(MAX_TIMESTAMP_MS, [10]u8{
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	})
	testing.expect_value(t, errm, Error.None)
	expect_ulid(t, u_max, MAX)
	testing.expect_value(t, timestamp_ms(MAX), MAX_TIMESTAMP_MS)
	testing.expect(t, entropy(MAX) == [10]u8{
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	})

	bad, errm2 := from_parts(MAX_TIMESTAMP_MS + 1, r)
	testing.expect_value(t, errm2, Error.Clock_Overflow)
	expect_ulid(t, bad, NIL)
}

@(test)
test_spec_vectors :: proc(t: ^testing.T) {
	buf: [27]u8
	s, err := encode_into(NIL, buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, "00000000000000000000000000")
	testing.expect_value(t, len(s), ENCODED_LEN)
	s2, err2 := encode_into(MAX, buf[:])
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, s2, "7ZZZZZZZZZZZZZZZZZZZZZZZZZ")

	short: [ENCODED_LEN - 1]u8
	_, serr := encode_into(NIL, short[:])
	testing.expect_value(t, serr, Error.Buffer_Too_Small)
	_, serr0 := encode_into(NIL, nil)
	testing.expect_value(t, serr0, Error.Buffer_Too_Small)

	spec := "01ARZ3NDEKTSV4RRFFQ69G5FAV"
	u, perr := parse(spec)
	testing.expect_value(t, perr, Error.None)
	want_bytes := [16]u8{
		0x01, 0x56, 0x3e, 0x3a, 0xb5, 0xd3, 0xd6, 0x76,
		0x4c, 0x61, 0xef, 0xb9, 0x93, 0x02, 0xbd, 0x5b,
	}
	expect_ulid(t, u, want_bytes)
	testing.expect_value(t, timestamp_ms(u), u64(1469922850259))
	testing.expect(t, entropy(u) == [10]u8{
		0xd6, 0x76, 0x4c, 0x61, 0xef, 0xb9, 0x93, 0x02, 0xbd, 0x5b,
	})
	out, e := encode_into(u, buf[:])
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, out, spec)

	from_zero, fz := from_parts(0, [10]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10})
	testing.expect_value(t, fz, Error.None)
	zs, ze := encode_into(from_zero, buf[:])
	testing.expect_value(t, ze, Error.None)
	testing.expect_value(t, zs, "0000000000041061050R3GG28A")

	from_one, fo := from_parts(1, [10]u8{})
	testing.expect_value(t, fo, Error.None)
	one_s, one_e := encode_into(from_one, buf[:])
	testing.expect_value(t, one_e, Error.None)
	testing.expect_value(t, one_s, "00000000010000000000000000")

	from_maxts, fmt := from_parts(MAX_TIMESTAMP_MS, [10]u8{})
	testing.expect_value(t, fmt, Error.None)
	maxts_s, maxts_e := encode_into(from_maxts, buf[:])
	testing.expect_value(t, maxts_e, Error.None)
	testing.expect_value(t, maxts_s, "7ZZZZZZZZZ0000000000000000")

	ps, pse := parse_strict(spec)
	testing.expect_value(t, pse, Error.None)
	expect_ulid(t, ps, u)
}

@(test)
test_parse_errors_and_crockford :: proc(t: ^testing.T) {
	expect_parse_error(t, "", .Invalid_Length)
	expect_parse_error(t, "0000000000000000000000000", .Invalid_Length)
	expect_parse_error(t, "000000000000000000000000000", .Invalid_Length)
	expect_strict_parse_error(t, "", .Invalid_Length)

	valid := "01ARZ3NDEKTSV4RRFFQ69G5FAV"
	buf: [ENCODED_LEN]u8
	for i in 0 ..< ENCODED_LEN {
		copy(buf[:], valid)
		buf[i] = 'U'
		_, err := parse(string(buf[:]))
		testing.expect_value(t, err, Error.Invalid_Character)
		_, serr := parse_strict(string(buf[:]))
		testing.expect_value(t, serr, Error.Invalid_Character)
		buf[i] = 'u'
		_, uerr := parse(string(buf[:]))
		testing.expect_value(t, uerr, Error.Invalid_Character)
	}

	expect_parse_error(t, "80000000000000000000000000", .Overflow)
	expect_parse_error(t, "Z0000000000000000000000000", .Overflow)
	expect_strict_parse_error(t, "80000000000000000000000000", .Overflow)
	seven, e7 := parse("7ZZZZZZZZZZZZZZZZZZZZZZZZZ")
	testing.expect_value(t, e7, Error.None)
	expect_ulid(t, seven, MAX)

	su, se := parse_strict(valid)
	testing.expect_value(t, se, Error.None)

	lower := "01arz3ndektsv4rrffq69g5fav"
	lu, le := parse(lower)
	testing.expect_value(t, le, Error.None)
	expect_ulid(t, lu, su)
	expect_strict_parse_error(t, lower, .Invalid_Character)

	alias_cases := []string{
		"O1ARZ3NDEKTSV4RRFFQ69G5FAV",
		"o1arz3ndektsv4rrffq69g5fav",
		"0IARZ3NDEKTSV4RRFFQ69G5FAV",
		"0iARZ3NDEKTSV4RRFFQ69G5FAV",
		"0LARZ3NDEKTSV4RRFFQ69G5FAV",
		"0larz3ndektsv4rrffq69g5fav",
	}
	for c in alias_cases {
		got, gerr := parse(c)
		testing.expect_value(t, gerr, Error.None)
		expect_ulid(t, got, su)
		expect_strict_parse_error(t, c, .Invalid_Character)
	}
	expect_parse_error(t, "01ARZ3NDEKTSV4RRFFQ69G5FAU", .Invalid_Character)
}

@(test)
test_gen_next_monotonic_and_overflow :: proc(t: ^testing.T) {
	r0 := [10]u8{}
	r1 := [10]u8{9, 9, 9, 9, 9, 9, 9, 9, 9, 9}
	g: Generator
	u0, e0 := gen_next(&g, 100, r0)
	testing.expect_value(t, e0, Error.None)
	testing.expect_value(t, timestamp_ms(u0), u64(100))
	testing.expect(t, entropy(u0) == r0)
	testing.expect(t, g.has_last)
	expect_ulid(t, g.last, u0)

	u1, e1 := gen_next(&g, 100, r1)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, timestamp_ms(u1), u64(100))
	testing.expect(t, entropy(u1) == [10]u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 1})
	testing.expect(t, compare(u0, u1) < 0)

	// Clock rollback still increments the prior timestamp's entropy.
	u2, e2 := gen_next(&g, 50, r1)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, timestamp_ms(u2), u64(100))
	testing.expect(t, entropy(u2) == [10]u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 2})
	testing.expect(t, compare(u1, u2) < 0)

	// Carry propagates from the last entropy byte toward byte 6.
	carry_g: Generator
	carry_start := [10]u8{0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff}
	c0, ce0 := gen_next(&carry_g, 100, carry_start)
	testing.expect_value(t, ce0, Error.None)
	c1, ce1 := gen_next(&carry_g, 100, r1)
	testing.expect_value(t, ce1, Error.None)
	testing.expect(t, entropy(c1) == [10]u8{0, 0, 0, 0, 0, 0, 0, 1, 0, 0})
	testing.expect(t, compare(c0, c1) < 0)
	expect_ulid(t, carry_g.last, c1)

	// A new millisecond ignores prior entropy and uses fresh randomness.
	u3, e3 := gen_next(&g, 101, r1)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, timestamp_ms(u3), u64(101))
	testing.expect(t, entropy(u3) == r1)
	testing.expect(t, compare(u2, u3) < 0)

	// Entropy overflow does not mutate generator state.
	ov: Generator
	all_ff := [10]u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	first, fe := gen_next(&ov, 100, all_ff)
	testing.expect_value(t, fe, Error.None)
	testing.expect_value(t, timestamp_ms(first), u64(100))
	saved := ov.last
	o1, oe := gen_next(&ov, 100, r0)
	testing.expect_value(t, oe, Error.Overflow)
	expect_ulid(t, o1, NIL)
	expect_ulid(t, ov.last, saved)
	_, oe2 := gen_next(&ov, 50, r0)
	testing.expect_value(t, oe2, Error.Overflow)
	expect_ulid(t, ov.last, saved)

	// Out-of-range timestamps fail without mutating generator state.
	fresh: Generator
	_, ce := gen_next(&fresh, MAX_TIMESTAMP_MS + 1, r0)
	testing.expect_value(t, ce, Error.Clock_Overflow)
	testing.expect(t, !fresh.has_last)
	expect_ulid(t, fresh.last, NIL)

	before := g.last
	_, ge := gen_next(&g, MAX_TIMESTAMP_MS + 1, r0)
	testing.expect_value(t, ge, Error.Clock_Overflow)
	expect_ulid(t, g.last, before)
	testing.expect(t, g.has_last)
}

@(test)
test_lexicographic_sort :: proc(t: ^testing.T) {
	ids: [64]Ulid
	texts: [64][ENCODED_LEN]u8
	g: Generator
	r := [10]u8{0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0, 0x11, 0x22}
	for i in 0 ..< 64 {
		ms := 1000 + u64(i / 8)
		u, err := gen_next(&g, ms, r)
		testing.expect_value(t, err, Error.None)
		ids[i] = u
		_, e := encode_into(u, texts[i][:])
		testing.expect_value(t, e, Error.None)
		if i > 0 {
			testing.expect(t, compare(ids[i - 1], ids[i]) < 0)
			testing.expect(t, strings.compare(
				string(texts[i - 1][:]), string(texts[i][:]),
			) < 0)
		}
	}
	for i in 0 ..< 64 {
		for j in 0 ..< 64 {
			c := compare(ids[i], ids[j])
			sc := strings.compare(string(texts[i][:]), string(texts[j][:]))
			if i < j {
				testing.expect(t, c < 0 && sc < 0)
			} else if i == j {
				testing.expect(t, c == 0 && sc == 0)
			} else {
				testing.expect(t, c > 0 && sc > 0)
			}
		}
	}
}

@(test)
test_zero_allocation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	r := [10]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}
	u, e0 := from_parts(123456789, r)
	raw := to_bytes(u)
	u2 := from_bytes(raw)
	buf: [64]u8
	text, e1 := encode_into(u2, buf[:])
	parsed, e2 := parse(text)
	strict, e3 := parse_strict(text)
	g: Generator
	sum: u64 = 0
	gen_err: Error = .None
	for i in 0 ..< 128 {
		gen, ge := gen_next(&g, 1000 + u64(i / 16), r)
		if ge != .None {
			gen_err = ge
		}
		sum += u64(gen[0]) + u64(gen[15])
	}
	_ = timestamp_ms(u)
	_ = entropy(u)
	_ = is_nil(NIL)
	_ = is_max(MAX)
	_ = compare(u, parsed)
	context.allocator = old

	testing.expect_value(t, e0, Error.None)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, gen_err, Error.None)
	expect_ulid(t, parsed, u)
	expect_ulid(t, strict, u)
	testing.expect(t, sum != 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.total_allocation_count, i64(0))

	context.allocator = mem.tracking_allocator(&track)
	owned, oe := to_string(u)
	context.allocator = old
	testing.expect_value(t, oe, Error.None)
	testing.expect_value(t, owned, string(text))
	testing.expect_value(t, track.total_allocation_count, i64(1))
	delete(owned, mem.tracking_allocator(&track))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_os_helpers :: proc(t: ^testing.T) {
	for _ in 0 ..< 16 {
		u, err := new()
		testing.expect_value(t, err, Error.None)
		testing.expect(t, timestamp_ms(u) > 1_577_836_800_000)
		testing.expect(t, !is_nil(u))
	}
	g: Generator
	prev: Ulid
	for i in 0 ..< 64 {
		cur, err := gen_new(&g)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, timestamp_ms(cur) > 1_577_836_800_000)
		if i > 0 {
			testing.expect(t, compare(prev, cur) < 0)
		}
		prev = cur
	}
}

@(test)
test_simd_scalar_equivalence :: proc(t: ^testing.T) {
	a_buf, b_buf: [ENCODED_LEN]u8
	base := "01ARZ3NDEKTSV4RRFFQ69G5FAV"
	text: [ENCODED_LEN]u8
	// Every byte value in every encoded byte position, both encoders and parsers.
	for v in 0 ..< 256 {
		for pos in 0 ..< len(Ulid) {
			u := Ulid{
				0x9a, 0x0f, 0x7c, 0x11, 0x88, 0x22, 0xd3, 0x44,
				0xee, 0x55, 0x01, 0x66, 0xab, 0x77, 0xcd, 0x80,
			}
			u[pos] = u8(v)
			s1, e1 := encode_into(u, a_buf[:])
			s2, e2 := encode_scalar(u, b_buf[:])
			testing.expect_value(t, e1, e2)
			testing.expect_value(t, s1, s2)
			p1, pe1 := parse(s1)
			p2, pe2 := parse_with_lut(s1, &TOLERANT_LUT)
			testing.expect_value(t, pe1, pe2)
			expect_ulid(t, p1, p2)
			ps1, pse1 := parse_strict(s1)
			ps2, pse2 := parse_with_lut(s1, &STRICT_LUT)
			testing.expect_value(t, pse1, pse2)
			expect_ulid(t, ps1, ps2)
		}
	}
	// Every single-byte mutation at every character position, SIMD vs LUT.
	for v in 0 ..< 256 {
		for pos in 0 ..< ENCODED_LEN {
			copy(text[:], base)
			text[pos] = u8(v)
			s := string(text[:])
			g1, e1 := parse(s)
			g2, e2 := parse_with_lut(s, &TOLERANT_LUT)
			testing.expect_value(t, e1, e2)
			expect_ulid(t, g1, g2)
			gs1, se1 := parse_strict(s)
			gs2, se2 := parse_with_lut(s, &STRICT_LUT)
			testing.expect_value(t, se1, se2)
			expect_ulid(t, gs1, gs2)
		}
	}
}

@(test)
test_gen_next_carry_boundaries :: proc(t: ^testing.T) {
	cases := [][10]u8{
		{0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
		{0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff},
		{0, 0, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff},
		{0, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff, 0xff},
		{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe},
	}
	for ent in cases {
		g: Generator
		first, e0 := gen_next(&g, 42, ent)
		testing.expect_value(t, e0, Error.None)
		next, e1 := gen_next(&g, 42, [10]u8{})
		testing.expect_value(t, e1, Error.None)
		want := ent
		i := len(want) - 1
		for i >= 0 && want[i] == 0xff {
			want[i] = 0
			i -= 1
		}
		if i >= 0 {
			want[i] += 1
		}
		testing.expect_value(t, entropy(next), want)
		testing.expect_value(t, timestamp_ms(next), u64(42))
		testing.expect(t, compare(first, next) < 0)
	}
	// Max timestamp accepts fresh MAX once, then same-ms overflow preserves state.
	g: Generator
	all_ff := [10]u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	first, e0 := gen_next(&g, MAX_TIMESTAMP_MS, all_ff)
	testing.expect_value(t, e0, Error.None)
	expect_ulid(t, first, MAX)
	saved := g.last
	_, oe := gen_next(&g, MAX_TIMESTAMP_MS, [10]u8{})
	testing.expect_value(t, oe, Error.Overflow)
	expect_ulid(t, g.last, saved)
	_, oe2 := gen_next(&g, MAX_TIMESTAMP_MS - 1, [10]u8{})
	testing.expect_value(t, oe2, Error.Overflow)
	expect_ulid(t, g.last, saved)
}

@(test)
test_rng_pool :: proc(t: ^testing.T) {
	p: Rng_Pool // zero value must refill and work
	for _ in 0 ..< 500 {
		u, err := pool_new(&p)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, timestamp_ms(u) > 1_577_836_800_000)
		testing.expect(t, !is_nil(u))
	}
	p2: Rng_Pool
	g: Generator
	prev: Ulid
	for i in 0 ..< 500 {
		cur, err := pool_gen_new(&p2, &g)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, timestamp_ms(cur) > 1_577_836_800_000)
		if i > 0 {
			testing.expect(t, compare(prev, cur) < 0)
		}
		prev = cur
	}
}

@(test)
test_rng_pool_zero_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	p: Rng_Pool
	g: Generator
	sum: u64
	errs := 0
	for _ in 0 ..< 500 { // 10,000 entropy bytes: crosses two 4096-byte refills.
		u, e0 := pool_new(&p)
		if e0 != .None { errs += 1 }
		sum += u64(u[0]) + u64(u[15])
		gu, e1 := pool_gen_new(&p, &g)
		if e1 != .None { errs += 1 }
		sum += u64(gu[15])
	}
	context.allocator = old

	testing.expect_value(t, errs, 0)
	testing.expect(t, sum != 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.total_allocation_count, i64(0))
}
