#+build !freestanding
#+build !js
package nuuid
import "core:mem"
import "core:testing"

@(private)
expect_uuid :: proc(t: ^testing.T, got, want: Uuid) {
	testing.expect(t, got == want)
}

@(private)
expect_parse_err :: proc(t: ^testing.T, s: string, want: Error) {
	_, err := parse(s)
	testing.expect_value(t, err, want)
}

@(private)
next_rng :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private)
fill_rng :: proc(state: ^u64, dst: []u8) {
	for i in 0 ..< len(dst) {
		dst[i] = u8(next_rng(state))
	}
}

@(test)
test_v5_rfc_vectors :: proc(t: ^testing.T) {
	dns_want, e0 := parse("2ed6657d-e927-568b-95e1-2665a8aea6a2")
	widgets_want, e1 := parse("21f7f8de-8051-5b89-8680-0195ef798b6a")
	empty_want, e2 := parse("4ebd0208-8328-5d69-8c44-ec50939c0967")
	testing.expect(t, e0 == .None && e1 == .None && e2 == .None)
	got := v5(NS_DNS, transmute([]u8)string("www.example.com"))
	expect_uuid(t, got, dns_want)
	testing.expect(t, version(got) == 5 && variant(got) == .RFC4122)
	expect_uuid(t, v5(NS_DNS, transmute([]u8)string("www.widgets.com")), widgets_want)
	expect_uuid(t, v5(NS_DNS, nil), empty_want)
	ns_cases := []struct {
		ns:   Uuid,
		text: string,
	}{
		{NS_DNS, "6ba7b810-9dad-11d1-80b4-00c04fd430c8"},
		{NS_URL, "6ba7b811-9dad-11d1-80b4-00c04fd430c8"},
		{NS_OID, "6ba7b812-9dad-11d1-80b4-00c04fd430c8"},
		{NS_X500, "6ba7b814-9dad-11d1-80b4-00c04fd430c8"},
	}
	for c in ns_cases {
		want, err := parse(c.text)
		testing.expect_value(t, err, Error.None)
		expect_uuid(t, c.ns, want)
	}
}

@(test)
test_v4_v8_and_v7_layout :: proc(t: ^testing.T) {
	zeros: [16]u8
	ones: [16]u8
	for i in 0 ..< 16 {
		ones[i] = 0xff
	}
	u4z := v4_from_bytes(zeros)
	u4o := v4_from_bytes(ones)
	testing.expect(t, version(u4z) == 4 && variant(u4z) == .RFC4122 && u4z[6] == 0x40 && u4z[8] == 0x80)
	testing.expect(t, u4o[6] == 0x4f && u4o[8] == 0xbf)
	u8z := v8(zeros)
	u8o := v8(ones)
	testing.expect(t, version(u8z) == 8 && variant(u8z) == .RFC4122 && u8z[6] == 0x80 && u8z[8] == 0x80)
	testing.expect(t, u8o[6] == 0x8f && u8o[8] == 0xbf)
	ms := u64(0x123456789abc)
	entropy := [10]u8{0xab, 0xcd, 0xef, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde}
	u, err := v7_from_bytes(ms, entropy)
	testing.expect(t, err == .None && version(u) == 7 && variant(u) == .RFC4122)
	testing.expect(t, u[0] == 0x12 && u[5] == 0xbc)
	testing.expect(t, u[6] == 0x7b && u[7] == 0xcd && u[8] == 0xaf)
	testing.expect(t, u[9] == 0x12 && u[15] == 0xde)
	got_ms, ok := timestamp_ms(u)
	testing.expect(t, ok && got_ms == ms)
	max_ms := (u64(1) << 48) - 1
	u_max, e_max := v7_from_bytes(max_ms, entropy)
	got_max, ok_max := timestamp_ms(u_max)
	testing.expect(t, e_max == .None && ok_max && got_max == max_ms)
	more := [10]u8{}
	over, e_over := v7_from_bytes(u64(1) << 48, more)
	_, e_huge := v7_from_bytes(max(u64), more)
	testing.expect(t, e_over == .Clock_Overflow && e_huge == .Clock_Overflow)
	expect_uuid(t, over, NIL)
	_, nil_ok := timestamp_ms(NIL)
	v4 := v4_from_bytes([16]u8{})
	_, v4_ok := timestamp_ms(v4)
	testing.expect(t, !nil_ok && !v4_ok)
}

@(test)
test_v7_generator_monotonicity :: proc(t: ^testing.T) {
	g: V7_Generator
	r := [10]u8{0xab, 0xcd, 0xef, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde}
	u0, e0 := v7_gen_next(&g, 1000, r)
	testing.expect_value(t, e0, Error.None)
	ms0, ok0 := timestamp_ms(u0)
	testing.expect_value(t, ms0, u64(1000))
	testing.expect(t, ok0)
	testing.expect_value(t, u16(u0[6] & 0x0f) << 8 | u16(u0[7]), u16(0xbcd))
	u1, e1 := v7_gen_next(&g, 1000, r)
	testing.expect_value(t, e1, Error.None)
	ms1, _ := timestamp_ms(u1)
	testing.expect_value(t, ms1, u64(1000))
	testing.expect_value(t, u16(u1[6] & 0x0f) << 8 | u16(u1[7]), u16(0xbce))
	testing.expect(t, compare(u0, u1) < 0)
	u2, e2 := v7_gen_next(&g, 500, r)
	testing.expect_value(t, e2, Error.None)
	ms2, _ := timestamp_ms(u2)
	testing.expect_value(t, ms2, u64(1000))
	testing.expect(t, compare(u1, u2) < 0)
	u3, e3 := v7_gen_next(&g, 2000, r)
	testing.expect_value(t, e3, Error.None)
	ms3, _ := timestamp_ms(u3)
	testing.expect_value(t, ms3, u64(2000))
	testing.expect(t, compare(u2, u3) < 0)
	g2: V7_Generator
	z := [10]u8{}
	za, za_err := v7_gen_next(&g2, 100, z)
	testing.expect_value(t, za_err, Error.None)
	testing.expect_value(t, u16(za[6] & 0x0f) << 8 | u16(za[7]), u16(0))
	zb, zb_err := v7_gen_next(&g2, 100, z)
	testing.expect_value(t, zb_err, Error.None)
	testing.expect_value(t, u16(zb[6] & 0x0f) << 8 | u16(zb[7]), u16(1))
	testing.expect(t, compare(za, zb) < 0)
	roll: V7_Generator
	top := [10]u8{0xff, 0xfe, 0, 0, 0, 0, 0, 0, 0, 0}
	r0, re0 := v7_gen_next(&roll, 100, top)
	r1, re1 := v7_gen_next(&roll, 100, top)
	r2, re2 := v7_gen_next(&roll, 100, top)
	testing.expect(t, re0 == .None && re1 == .None && re2 == .None)
	testing.expect_value(t, u16(r0[6] & 0x0f) << 8 | u16(r0[7]), u16(0xffe))
	testing.expect_value(t, u16(r1[6] & 0x0f) << 8 | u16(r1[7]), u16(0xfff))
	testing.expect_value(t, u16(r2[6] & 0x0f) << 8 | u16(r2[7]), u16(0))
	r2ms, _ := timestamp_ms(r2)
	testing.expect_value(t, r2ms, u64(101))
	testing.expect(t, compare(r1, r2) < 0)
	limit: V7_Generator
	max_ms := (u64(1) << 48) - 1
	_, le_a := v7_gen_next(&limit, max_ms, top)
	_, le_b := v7_gen_next(&limit, max_ms, top)
	l2, le2 := v7_gen_next(&limit, max_ms, top)
	testing.expect(t, le_a == .None && le_b == .None)
	testing.expect_value(t, le2, Error.Clock_Overflow)
	expect_uuid(t, l2, NIL)
	_, le3 := v7_gen_next(&limit, max_ms, top)
	testing.expect_value(t, le3, Error.Clock_Overflow)
	fresh: V7_Generator
	_, fe := v7_gen_next(&fresh, max_ms + 1, z)
	testing.expect_value(t, fe, Error.Clock_Overflow)
	testing.expect(t, !fresh.has_last)
	long: V7_Generator
	prev: Uuid
	for i in 0 ..< 5000 {
		cur, err := v7_gen_next(&long, 42, z)
		testing.expect_value(t, err, Error.None)
		if i > 0 {
			testing.expect(t, compare(prev, cur) < 0)
		}
		prev = cur
	}
	final_ms, _ := timestamp_ms(prev)
	testing.expect(t, final_ms == 42 || final_ms == 43)
}

@(test)
test_inspectors_and_compare :: proc(t: ^testing.T) {
	testing.expect(t, is_nil(NIL))
	testing.expect(t, is_nil(Uuid{}))
	testing.expect(t, !is_nil(MAX))
	testing.expect(t, is_max(MAX))
	testing.expect(t, !is_max(NIL))
	variants := []struct {
		byte: u8,
		want: Variant,
	}{
		{0x00, .NCS}, {0x7f, .NCS}, {0x80, .RFC4122}, {0xbf, .RFC4122},
		{0xc0, .Microsoft}, {0xdf, .Microsoft}, {0xe0, .Future}, {0xff, .Future},
	}
	for c in variants {
		u: Uuid
		u[8] = c.byte
		testing.expect_value(t, variant(u), c.want)
	}
	for v in 0 ..< 16 {
		u: Uuid
		u[6] = u8(v << 4) | 0x0a
		testing.expect_value(t, version(u), u8(v))
	}
	testing.expect_value(t, compare(NIL, NIL), 0)
	testing.expect_value(t, compare(MAX, MAX), 0)
	testing.expect(t, compare(NIL, MAX) < 0)
	testing.expect(t, compare(MAX, NIL) > 0)
	a: Uuid
	b: Uuid
	a[15] = 1
	b[15] = 2
	testing.expect(t, compare(a, b) < 0)
	testing.expect(t, compare(b, a) > 0)
	testing.expect_value(t, compare(a, a), 0)
}

@(test)
test_format_forms_and_bounds :: proc(t: ^testing.T) {
	u, err := parse("2ed6657d-e927-568b-95e1-2665a8aea6a2")
	testing.expect_value(t, err, Error.None)
	buf: [64]u8
	can, ec := format_into(u, buf[:])
	testing.expect(t, ec == .None && can == "2ed6657d-e927-568b-95e1-2665a8aea6a2")
	up, eu := format_upper_into(u, buf[:])
	testing.expect(t, eu == .None && up == "2ED6657D-E927-568B-95E1-2665A8AEA6A2")
	compact, ek := format_compact_into(u, buf[:])
	testing.expect(t, ek == .None && compact == "2ed6657de927568b95e12665a8aea6a2")
	urn, er := format_urn_into(u, buf[:])
	testing.expect(t, er == .None && urn == "urn:uuid:2ed6657d-e927-568b-95e1-2665a8aea6a2")
	braced, eb := format_braced_into(u, buf[:])
	testing.expect(t, eb == .None && braced == "{2ed6657d-e927-568b-95e1-2665a8aea6a2}")
	small: [8]u8
	_, e1 := format_into(u, small[:])
	_, e2 := format_upper_into(u, small[:])
	_, e3 := format_compact_into(u, small[:])
	_, e4 := format_urn_into(u, small[:])
	_, e5 := format_braced_into(u, small[:])
	testing.expect(t, e1 == .Buffer_Too_Small && e2 == .Buffer_Too_Small &&
		e3 == .Buffer_Too_Small && e4 == .Buffer_Too_Small && e5 == .Buffer_Too_Small)
	exact_c: [CANONICAL_LEN]u8
	exact_k: [COMPACT_LEN]u8
	exact_u: [URN_LEN]u8
	exact_b: [BRACED_LEN]u8
	fc, f1 := format_into(u, exact_c[:])
	fk, f2 := format_compact_into(u, exact_k[:])
	fu, f3 := format_urn_into(u, exact_u[:])
	fb, f4 := format_braced_into(u, exact_b[:])
	testing.expect(t, f1 == .None && f2 == .None && f3 == .None && f4 == .None)
	testing.expect(t, len(fc) == CANONICAL_LEN && len(fk) == COMPACT_LEN &&
		len(fu) == URN_LEN && len(fb) == BRACED_LEN)
	nil_str, en := format_into(NIL, buf[:])
	testing.expect_value(t, en, Error.None)
	testing.expect_value(t, nil_str, "00000000-0000-0000-0000-000000000000")
	max_str, em := format_into(MAX, buf[:])
	testing.expect_value(t, em, Error.None)
	testing.expect_value(t, max_str, "ffffffff-ffff-ffff-ffff-ffffffffffff")
	owned, oe := to_string(u)
	testing.expect_value(t, oe, Error.None)
	testing.expect_value(t, owned, "2ed6657d-e927-568b-95e1-2665a8aea6a2")
	delete(owned, context.allocator)
}

@(test)
test_parse_forms_and_errors :: proc(t: ^testing.T) {
	want, werr := parse_canonical("2ed6657d-e927-568b-95e1-2665a8aea6a2")
	testing.expect_value(t, werr, Error.None)
	cases := []string{
		"2ed6657d-e927-568b-95e1-2665a8aea6a2",
		"2ED6657D-E927-568B-95E1-2665A8AEA6A2",
		"2ed6657de927568b95e12665a8aea6a2",
		"2ED6657DE927568B95E12665A8AEA6A2",
		"{2ed6657d-e927-568b-95e1-2665a8aea6a2}",
		"{2ED6657D-E927-568B-95E1-2665A8AEA6A2}",
		"urn:uuid:2ed6657d-e927-568b-95e1-2665a8aea6a2",
		"URN:UUID:2ED6657D-E927-568B-95E1-2665A8AEA6A2",
		"Urn:Uuid:2eD6657d-E927-568b-95e1-2665A8aEa6a2",
	}
	for s in cases {
		got, err := parse(s)
		testing.expect_value(t, err, Error.None)
		expect_uuid(t, got, want)
	}
	_, e_can_len := parse_canonical("2ed6657de927568b95e12665a8aea6a2")
	_, e_can_syn := parse_canonical("2ed6657d0e927-568b-95e1-2665a8aea6a2")
	testing.expect(t, e_can_len == .Invalid_Length && e_can_syn == .Invalid_Syntax)
	err_cases := []struct {
		s:    string,
		want: Error,
	}{
		{"", .Invalid_Length},
		{"2ed6657d-e927-568b-95e1-2665a8aea6a", .Invalid_Length},
		{"2ed6657de927568b95e12665a8aea6a2x", .Invalid_Length},
		{"{2ed6657d-e927-568b-95e1-2665a8aea6a2", .Invalid_Length},
		{"urn:uuid:2ed6657d-e927-568b-95e1-2665a8aea6a", .Invalid_Length},
		{"2ed6657d-e927-568b-95e1-2665a8aea6ag", .Invalid_Hex},
		{"(2ed6657d-e927-568b-95e1-2665a8aea6a2)", .Invalid_Syntax},
		{"urn:uuidX2ed6657d-e927-568b-95e1-2665a8aea6a2", .Invalid_Syntax},
		{"2ed6657d-927568b95e12665a8aea6a2", .Invalid_Syntax},
		{"2ed6657d-e927-568b-95e1-2665a8ae", .Invalid_Syntax},
		{"2ed6657d-e927-568b-95e1-2665a8aea6a!", .Invalid_Hex},
		{"{2ed6657d-e927-568b-95e1-2665a8aea6ag}", .Invalid_Hex},
		{"urn:uuid:2ed6657d-e927-568b-95e1-2665a8aea6ag", .Invalid_Hex},
	}
	for c in err_cases {
		expect_parse_err(t, c.s, c.want)
	}
}

@(test)
test_roundtrip_fuzz :: proc(t: ^testing.T) {
	state := u64(0x9e3779b97f4a7c15)
	raw: [16]u8
	for _ in 0 ..< 1000 {
		fill_rng(&state, raw[:])
		u := raw
		canon: [CANONICAL_LEN]u8
		upper: [CANONICAL_LEN]u8
		compact: [COMPACT_LEN]u8
		braced: [BRACED_LEN]u8
		urn: [URN_LEN]u8
		cs, ce := format_into(u, canon[:])
		us, ue := format_upper_into(u, upper[:])
		ks, ke := format_compact_into(u, compact[:])
		bs, be := format_braced_into(u, braced[:])
		ns, ne := format_urn_into(u, urn[:])
		testing.expect(t, ce == .None && ue == .None && ke == .None && be == .None && ne == .None)
		forms := []string{cs, us, ks, bs, ns}
		for s in forms {
			got, err := parse(s)
			testing.expect_value(t, err, Error.None)
			expect_uuid(t, got, u)
		}
		path := u8(next_rng(&state) % 3)
		switch path {
		case 0:
			testing.expect_value(t, version(v4_from_bytes(raw)), u8(4))
		case 1:
			testing.expect_value(t, version(v8(raw)), u8(8))
		case 2:
			entropy: [10]u8
			fill_rng(&state, entropy[:])
			ms := next_rng(&state) & ((u64(1) << 48) - 1)
			v7, ve := v7_from_bytes(ms, entropy)
			testing.expect_value(t, ve, Error.None)
			testing.expect_value(t, version(v7), u8(7))
		}
	}
}

@(test)
test_parse_mutations_and_garbage :: proc(t: ^testing.T) {
	valid := "2ed6657d-e927-568b-95e1-2665a8aea6a2"
	canon := transmute([]u8)valid
	scratch: [CANONICAL_LEN]u8
	for i in 0 ..< len(scratch) {
		copy(scratch[:], canon)
		if scratch[i] == '-' {
			scratch[i] = '0'
		} else {
			scratch[i] = '!'
		}
		_, err := parse(string(scratch[:]))
		testing.expect(t, err != Error.None)
	}
	state := u64(0x243f6a8885a308d3)
	buf: [80]u8
	alphabet := "0123456789abcdefABCDEF-{}:urnUUIDg \x00"
	for n in 0 ..< 64 {
		for _ in 0 ..< 20 {
			for i in 0 ..< n {
				buf[i] = alphabet[int(next_rng(&state) % u64(len(alphabet)))]
			}
			u, err := parse(string(buf[:n]))
			if err == Error.None {
				out: [BRACED_LEN]u8
				s, ferr := format_braced_into(u, out[:])
				testing.expect_value(t, ferr, Error.None)
				back, perr := parse(s)
				testing.expect_value(t, perr, Error.None)
				expect_uuid(t, back, u)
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
	entropy := [16]u8{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	r10 := [10]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}
	u4 := v4_from_bytes(entropy)
	u5 := v5(NS_DNS, transmute([]u8)string("www.example.com"))
	u7, e7 := v7_from_bytes(123456789, r10)
	u_v8 := v8(entropy)
	g: V7_Generator
	gen_sum: u64 = 0
	gen_err: Error = .None
	for i in 0 ..< 256 {
		gen, ge := v7_gen_next(&g, 1000 + u64(i / 16), r10)
		if ge != .None {
			gen_err = ge
		}
		gen_sum += u64(gen[0]) + u64(gen[15])
	}
	canon_buf: [CANONICAL_LEN]u8
	upper_buf: [CANONICAL_LEN]u8
	compact_buf: [COMPACT_LEN]u8
	urn_buf: [URN_LEN]u8
	braced_buf: [BRACED_LEN]u8
	c, ec := format_into(u5, canon_buf[:])
	up, eu := format_upper_into(u5, upper_buf[:])
	k, ek := format_compact_into(u5, compact_buf[:])
	urn, er := format_urn_into(u5, urn_buf[:])
	bra, eb := format_braced_into(u5, braced_buf[:])
	p1, e1 := parse(c)
	p2, e2 := parse(up)
	p3, e3 := parse(k)
	p4, e4 := parse(urn)
	p5, e5 := parse(bra)
	ver := version(u7) + version(u4) + version(u_v8)
	vr := variant(u7)
	ms7, ms_ok := timestamp_ms(u7)
	cmp := compare(u4, u_v8)
	nil_ok := is_nil(NIL) && is_max(MAX)
	context.allocator = old
	errs_ok := e7 == .None && gen_err == .None && ec == .None && eu == .None &&
		ek == .None && er == .None && eb == .None && e1 == .None && e2 == .None &&
		e3 == .None && e4 == .None && e5 == .None
	same := p1 == u5 && p2 == u5 && p3 == u5 && p4 == u5 && p5 == u5
	testing.expect(t, errs_ok)
	testing.expect(t, same)
	testing.expect_value(t, ver, u8(19))
	testing.expect_value(t, vr, Variant.RFC4122)
	testing.expect_value(t, ms7, u64(123456789))
	testing.expect(t, ms_ok)
	testing.expect_value(t, cmp, -1)
	testing.expect(t, nil_ok)
	testing.expect(t, gen_sum != 0)
	pool: Rng_Pool
	pool_sum: u64
	pool_ok := true
	for _ in 0 ..< 512 {
		q4 := pool_new_v4(&pool)
		q7, qe7 := pool_new_v7(&pool)
		qg, qge := pool_v7_gen_new(&pool, &g)
		pool_sum += u64(q4[0]) + u64(q7[0]) + u64(qg[0])
		pool_ok = pool_ok && qe7 == .None && qge == .None
	}
	testing.expect(t, pool_ok && pool_sum != 0)
	testing.expect(t, len(track.allocation_map) == 0 && len(track.bad_free_array) == 0 &&
		track.total_allocation_count == 0)
	context.allocator = mem.tracking_allocator(&track)
	owned, oe := to_string(u5)
	context.allocator = old
	testing.expect_value(t, oe, Error.None)
	testing.expect_value(t, owned, "2ed6657d-e927-568b-95e1-2665a8aea6a2")
	testing.expect_value(t, track.total_allocation_count, i64(1))
	delete(owned, mem.tracking_allocator(&track))
	testing.expect(t, len(track.allocation_map) == 0 && len(track.bad_free_array) == 0)
}

@(test)
test_os_helpers :: proc(t: ^testing.T) {
	for _ in 0 ..< 32 {
		u := new_v4()
		testing.expect_value(t, version(u), u8(4))
		testing.expect_value(t, variant(u), Variant.RFC4122)
	}
	v7, err := new_v7()
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, version(v7), u8(7))
	testing.expect_value(t, variant(v7), Variant.RFC4122)
	ms, ok := timestamp_ms(v7)
	testing.expect(t, ok)
	testing.expect(t, ms > 1_577_836_800_000)
	g: V7_Generator
	prev: Uuid
	for i in 0 ..< 64 {
		cur, gerr := v7_gen_new(&g)
		testing.expect_value(t, gerr, Error.None)
		testing.expect_value(t, version(cur), u8(7))
		if i > 0 {
			testing.expect(t, compare(prev, cur) < 0)
		}
		prev = cur
	}
	pool: Rng_Pool
	for _ in 0 ..< 600 {
		u := pool_new_v4(&pool)
		testing.expect(t, version(u) == 4 && variant(u) == .RFC4122)
	}
	for _ in 0 ..< 128 {
		u, perr := pool_new_v7(&pool)
		testing.expect(t, perr == .None && version(u) == 7 && variant(u) == .RFC4122)
	}
	gp: V7_Generator
	prevp: Uuid
	for i in 0 ..< 256 {
		cur, gerr := pool_v7_gen_new(&pool, &gp)
		testing.expect(t, gerr == .None && version(cur) == 7 && variant(cur) == .RFC4122)
		if i > 0 {
			testing.expect(t, compare(prevp, cur) < 0)
		}
		prevp = cur
	}
}

@(private)
check_parse_mutations :: proc(t: ^testing.T, valid: string, scalar: proc(s: string) -> (Uuid, Error)) {
	buf: [CANONICAL_LEN]u8
	for i in 0 ..< len(valid) {
		for v in 0 ..< 256 {
			copy(buf[:len(valid)], transmute([]u8)valid)
			buf[i] = u8(v)
			s := string(buf[:len(valid)])
			a, ae := parse(s)
			b, be := scalar(s)
			testing.expect(t, ae == be && a == b)
		}
	}
}

@(test)
test_simd_scalar_equivalence :: proc(t: ^testing.T) {
	check_parse_mutations(t, "2ed6657d-e927-568b-95e1-2665a8aea6a2", parse_canonical_scalar)
	check_parse_mutations(t, "2ed6657de927568b95e12665a8aea6a2", parse_compact_scalar)
	for value in 0 ..< 256 {
		for pos in 0 ..< 16 {
			u: Uuid
			for k in 0 ..< 16 {
				u[k] = u8((value * 17 + k * 37 + pos * 11) & 0xff)
			}
			u[pos] = u8(value)
			cl, cs, cu, ct: [CANONICAL_LEN]u8
			kl, ks: [COMPACT_LEN]u8
			a, ae := format_into(u, cl[:])
			b, be := format_canonical_table(u, cs[:], &HEX_PAIRS_LOWER)
			c, ce := format_upper_into(u, cu[:])
			d, de := format_canonical_table(u, ct[:], &HEX_PAIRS_UPPER)
			e, ee := format_compact_into(u, kl[:])
			f, fe := format_compact_scalar(u, ks[:])
			testing.expect(t, ae == be && a == b && ce == de && c == d && ee == fe && e == f)
			p1, pe1 := parse_canonical(a)
			p2, pe2 := parse_canonical_scalar(a)
			p3, pe3 := parse(e)
			p4, pe4 := parse_compact_scalar(e)
			testing.expect(t, pe1 == pe2 && p1 == p2 && p1 == u && pe3 == pe4 && p3 == p4 && p3 == u)
		}
	}
}

@(test)
test_v5_long_name_and_urn_prefix_edges :: proc(t: ^testing.T) {
	long: [100]u8
	for i in 0 ..< len(long) {
		long[i] = 'a'
	}
	want, werr := parse("56596f37-716c-57a9-a735-2561f8608390")
	testing.expect_value(t, werr, Error.None)
	expect_uuid(t, v5(NS_DNS, long[:]), want)

	mixed, merr := parse("uRn:uUiD:56596f37-716c-57a9-a735-2561f8608390")
	testing.expect_value(t, merr, Error.None)
	expect_uuid(t, mixed, want)

	bad: [URN_LEN]u8
	copy(bad[:], "urn:uuid:56596f37-716c-57a9-a735-2561f8608390")
	bad[3] = 0x1a
	_, berr := parse(string(bad[:]))
	testing.expect_value(t, berr, Error.Invalid_Syntax)
}
