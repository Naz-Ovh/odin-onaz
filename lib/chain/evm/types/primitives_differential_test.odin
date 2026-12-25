package types

import "core:testing"

@(test)
test_hex_decode_rejects_every_byte_at_every_position :: proc(t: ^testing.T) {
	for byte_len in ([]int{20, 32}) {
		hex_len := byte_len * 2
		src: [64]u8
		for i in 0 ..< hex_len {
			src[i] = '0'
		}
		for pos in 0 ..< hex_len {
			for value in 0 ..< 256 {
				src[pos] = u8(value)
				dst: [32]u8
				old_dst: [32]u8
				for i in 0 ..< 32 {
					dst[i] = 0xA5
					old_dst[i] = 0xA5
				}
				s := string(src[:hex_len])
				n, err := hex_decode_buf(s, dst[:byte_len])
				on, oerr := old_hex_decode_buf(s, old_dst[:byte_len])
				testing.expect_value(t, err, oerr)
				testing.expect_value(t, n, on)
				testing.expect(t, dst == old_dst)
				_, ok := hex_nibble(u8(value))
				if ok {
					testing.expect_value(t, err, Error.None)
					testing.expect_value(t, n, byte_len)
				} else {
					testing.expect_value(t, err, Error.Invalid_Hex)
					testing.expect_value(t, n, 0)
				}
			}
			src[pos] = '0'
		}
	}
}

@(test)
test_hex_differential_random :: proc(t: ^testing.T) {
	state := u64(0x1234_5678_9ABC_DEF0)
	src: [220]u8
	for iter in 0 ..< 1500 {
		n := int(next_rand(&state) % 201)
		for i in 0 ..< n {
			src[i] = u8(next_rand(&state))
		}
		out_n, out_o, out_new: [420]u8
		dst_len := 2 * n + int(next_rand(&state) % 5) - 2
		if dst_len < 0 {
			dst_len = 0
		}
		for i in 0 ..< len(out_new) {
			out_n[i] = 0xC3
			out_o[i] = 0xC3
		}
		n1, e1 := hex_encode_buf(src[:n], out_n[:dst_len])
		n2, e2 := old_hex_encode_buf(src[:n], out_o[:dst_len])
		testing.expect_value(t, e1, e2)
		testing.expect_value(t, n1, n2)
		testing.expect(t, out_n == out_o)

		// Decode random bytes as a string, including invalid bytes.
		slen := int(next_rand(&state) % 180)
		src_bytes: [180]u8
		for i in 0 ..< slen {
			src_bytes[i] = u8(next_rand(&state))
		}
		s := string(src_bytes[:slen])
		dec_len := slen / 2
		d1, d2: [96]u8
		for i in 0 ..< len(d1) {
			d1[i] = 0x5A
			d2[i] = 0x5A
		}
		dn1, de1 := hex_decode_buf(s, d1[:dec_len])
		dn2, de2 := old_hex_decode_buf(s, d2[:dec_len])
		testing.expect_value(t, de1, de2)
		testing.expect_value(t, dn1, dn2)
		testing.expect(t, d1 == d2)
		_ = iter
	}
}

@(test)
test_address_differential :: proc(t: ^testing.T) {
	state := u64(0xFEED_FACE_CAFE_BEEF)
	cases: [dynamic]string
	defer delete(cases)
	for v in EIP55_VECTORS {
		append(&cases, v)
		lb: [42]u8
		copy(lb[:], v)
		for i in 2 ..< 42 {
			if lb[i] >= 'A' && lb[i] <= 'F' {
				lb[i] += 32
			}
		}
		append(&cases, string(lb[:]))
		// Random single-letter case flips.
		for _k in 0 ..< 12 {
			_ = _k
			mb := lb
			for _ in 0 ..< 4 {
				idx := 2 + int(next_rand(&state) % 40)
				if mb[idx] >= 'a' && mb[idx] <= 'f' {
					mb[idx] -= 32
				} else if mb[idx] >= 'A' && mb[idx] <= 'F' {
					mb[idx] += 32
				}
			}
			append(&cases, string(mb[:]))
		}
	}
	buf: [64]u8
	for _ in 0 ..< 500 {
		n := 40
		for i in 0 ..< n {
			v := next_rand(&state) % 22
			if v < 16 {
				digits := "0123456789abcdef"
				buf[i] = digits[v]
			} else if v < 19 {
				digits := "abcdef"
				buf[i] = digits[v - 16]
			} else if v < 22 {
				digits := "ABCDEF"
				buf[i] = digits[v - 19]
			} else {
				buf[i] = 'g'
			}
		}
		if next_rand(&state) % 2 == 0 {
			buf[0] = '0'
			buf[1] = 'x'
			append(&cases, string(buf[:42]))
		} else {
			append(&cases, string(buf[:40]))
		}
	}
	gbuf, zbuf: [40]u8
	for &b in gbuf { b = 'g' }
	for &b in zbuf { b = 'z' }
	append(&cases, "0x1234", "0X", string(gbuf[:]), string(zbuf[:]))
	for s in cases {
		a1, e1 := address_from_hex(s)
		a2, e2 := old_address_from_hex(s)
		testing.expect_value(t, e1, e2)
		testing.expect(t, a1 == a2)
		s1, se1 := address_from_hex_eip55(s)
		s2, se2 := old_address_from_hex_eip55(s)
		testing.expect_value(t, se1, se2)
		testing.expect(t, s1 == s2)
		testing.expect_value(t, address_is_valid_checksum(s), se2 == .None)
	}
}

@(test)
test_u256_hex_differential :: proc(t: ^testing.T) {
	state := u64(0x0BAD_C0DE_1234_5678)
	alphabet := "0123456789abcdefABCDEFxyzgOX+-"
	hex_buf: [100]u8
	for _ in 0 ..< 1200 {
		n := int(next_rand(&state) % 82)
		for i in 0 ..< n {
			hex_buf[i] = alphabet[next_rand(&state) % u64(len(alphabet))]
		}
		s := string(hex_buf[:n])
		h1, e1 := u256_from_hex(s)
		h2, e2 := old_u256_from_hex(s)
		testing.expect_value(t, e1, e2)
		testing.expect(t, h1 == h2)
		q1, qe1 := u256_from_quantity_hex(s)
		q2, qe2 := old_u256_from_quantity_hex(s)
		testing.expect_value(t, qe1, qe2)
		testing.expect(t, q1 == q2)
	}
	f64_buf: [64]u8
	for &b in f64_buf { b = 'f' }
	f65_buf: [65]u8
	for &b in f65_buf { b = 'f' }
	f0_64_buf: [67]u8
	f0_64_buf[0] = '0'; f0_64_buf[1] = 'x'; f0_64_buf[2] = '0'
	for i in 3 ..< 67 { f0_64_buf[i] = 'f' }
	q64_buf: [66]u8
	q64_buf[0] = '0'; q64_buf[1] = 'x'
	for i in 2 ..< 66 { q64_buf[i] = 'f' }
	q65_buf: [67]u8
	q65_buf[0] = '0'; q65_buf[1] = 'x'
	for i in 2 ..< 67 { q65_buf[i] = 'f' }
	z100_1_buf: [103]u8
	z100_1_buf[0] = '0'; z100_1_buf[1] = 'x'
	for i in 2 ..< 102 { z100_1_buf[i] = '0' }
	z100_1_buf[102] = '1'
	one_z64_buf: [66]u8
	one_z64_buf[0] = '0'; one_z64_buf[1] = 'x'; one_z64_buf[2] = '1'
	for i in 3 ..< 66 { one_z64_buf[i] = '0' }
	qg65_buf: [67]u8
	qg65_buf[0] = '0'; qg65_buf[1] = 'x'
	for i in 2 ..< 67 { qg65_buf[i] = 'g' }
	for s in ([]string{
		"", "0x", "0X", "0", "00", "0x0", "0x00", "0x01", "0x1",
		string(f64_buf[:]), string(f65_buf[:]), string(f0_64_buf[:]),
		string(q64_buf[:]), string(q65_buf[:]), string(z100_1_buf[:]),
		string(one_z64_buf[:]), string(qg65_buf[:]), "0x1g",
	}) {
		h1, e1 := u256_from_hex(s)
		h2, e2 := old_u256_from_hex(s)
		testing.expect_value(t, e1, e2)
		testing.expect(t, h1 == h2)
		q1, qe1 := u256_from_quantity_hex(s)
		q2, qe2 := old_u256_from_quantity_hex(s)
		testing.expect_value(t, qe1, qe2)
		testing.expect(t, q1 == q2)
	}
	values := [8]U256{
		{},
		u256_from_u64(1),
		u256_from_u64(15),
		u256_from_u64(16),
		u256_from_u64(255),
		u256_from_u64(0x1234_5678_9ABC_DEF0),
		U256{limbs = {0, 0x8000_0000_0000_0000, 0, 0}},
		U256_MAX,
	}
	for v in values {
		for blen in 0 ..= 66 {
			b1, b2: [66]u8
			for i in 0 ..< 66 {
				b1[i] = 0x77
				b2[i] = 0x77
			}
			s1, e1 := u256_to_quantity_hex_buf(v, b1[:blen])
			s2, e2 := old_u256_to_quantity_hex_buf(v, b2[:blen])
			testing.expect_value(t, e1, e2)
			testing.expect_value(t, s1, s2)
			testing.expect(t, b1 == b2)
		}
		b1, b2: [66]u8
		for i in 0 ..< 66 {
			b1[i] = 0x77
			b2[i] = 0x77
		}
		s1, e1 := u256_to_quantity_hex_buf(v, b1[:])
		s2, e2 := old_u256_to_quantity_hex_buf(v, b2[:])
		testing.expect_value(t, e1, e2)
		testing.expect_value(t, s1, s2)
		testing.expect(t, b1 == b2)
	}
}

@(test)
test_u256_decimal_differential :: proc(t: ^testing.T) {
	state := u64(0xA11C_E5EE_D00D_1234)
	dec: [100]u8
	for _ in 0 ..< 1200 {
		n := int(next_rand(&state) % 92)
		for i in 0 ..< n {
			r := next_rand(&state) % 12
			if r < 10 {
				dec[i] = u8('0' + r)
			} else if r == 10 {
				dec[i] = '+'
			} else {
				dec[i] = 'x'
			}
		}
		s := string(dec[:n])
		v1, e1 := u256_from_dec(s)
		v2, e2 := old_u256_from_dec(s)
		testing.expect_value(t, e1, e2)
		testing.expect(t, v1 == v2)
	}
	for s in ([]string{
		"", "+", "0", "00", "+0", "+000", "10", "18446744073709551615",
		"18446744073709551616", "115792089237316195423570985008687907853269984665640564039457584007913129639935",
		"115792089237316195423570985008687907853269984665640564039457584007913129639936",
		"-1", "+-1", "+1x",
		"999999999999999999999999999999999999999999999999999999999999999999999999999999x",
		"9999999999999999999999999999999999999999999999999999999999999999999999999999999x",
		"999999999999999999999999999999999999999999999999999999999999999999999999999999999x",
	}) {
		v1, e1 := u256_from_dec(s)
		v2, e2 := old_u256_from_dec(s)
		testing.expect_value(t, e1, e2)
		testing.expect(t, v1 == v2)
	}
	values := [10]U256{
		{},
		u256_from_u64(1),
		u256_from_u64(9),
		u256_from_u64(10),
		u256_from_u64(9999999999999999999),
		u256_from_u64(10000000000000000000),
		u256_from_u128(0xFFFF_FFFF_FFFF_FFFF_FFFF_FFFF),
		u256_from_hex_unchecked_test("ffffffffffffffffffffffffffffffff"),
		u256_from_hex_unchecked_test("0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20"),
		U256_MAX,
	}
	for v in values {
		for blen in 0 ..= 79 {
			b1, b2: [79]u8
			for i in 0 ..< 79 {
				b1[i] = 0x55
				b2[i] = 0x55
			}
			s1, e1 := u256_to_dec_buf(v, b1[:blen])
			s2, e2 := old_u256_to_dec_buf(v, b2[:blen])
			testing.expect_value(t, e1, e2)
			testing.expect_value(t, s1, s2)
			testing.expect(t, b1 == b2)
		}
	}
}

@(private)
u256_from_hex_unchecked_test :: proc(s: string) -> U256 {
	v, _ := u256_from_hex(s)
	return v
}

@(test)
test_u256_decimal_random_differential :: proc(t: ^testing.T) {
	state := u64(0xC0FF_EE12_3456_789A)
	edge := [12]u64{0, 1, 9, 10, 99, 100, 999, 1000, 999999999999999999, 1000000000000000000, max(u64)-1, max(u64)}
	for v in edge {
		b1, b2: [20]u8
		for i in 0 ..< 20 { b1[i] = 0xEE; b2[i] = 0xEE }
		want := old_write_u64_dec(b2[:], v)
		got := write_u64_dec(b1[:], v)
		testing.expect_value(t, got, want)
		testing.expect(t, b1 == b2)
		p1, p2: [19]u8
		old_write_u64_padded19(p2[:], v)
		write_u64_padded19(p1[:], v)
		testing.expect(t, p1 == p2)
	}
	for _ in 0 ..< 1500 {
		v := U256{limbs = {next_rand(&state), next_rand(&state), next_rand(&state), next_rand(&state)}}
		b1, b2: [80]u8
		blen := int(next_rand(&state) % 80)
		for i in 0 ..< 80 { b1[i] = 0x5C; b2[i] = 0x5C }
		s1, e1 := u256_to_dec_buf(v, b1[:blen])
		s2, e2 := old_u256_to_dec_buf(v, b2[:blen])
		testing.expect_value(t, e1, e2)
		testing.expect_value(t, s1, s2)
		testing.expect(t, b1 == b2)
	}
}

@(test)
test_units_random_differential :: proc(t: ^testing.T) {
	state := u64(0x1234_ABCD_9876_5432)
	decimals := [8]u8{0, 1, 6, 9, 18, 19, 77, 78}
	strs := [8]string{
		"0", "1", "1.", ".5", "1.5", "12.340000", "115792089237316195423570985008687907853269984665640564039457584007913129639935",
		"0.000000000000000001",
	}
	for s in strs {
		for d in decimals {
			v1, e1 := parse_units(s, d)
			v2, e2 := old_parse_units(s, d)
			testing.expect_value(t, e1, e2)
			testing.expect(t, v1 == v2)
		}
	}
	nbuf: [32]u8
	for _ in 0 ..< 600 {
		n := int(next_rand(&state) % 24)
		for i in 0 ..< n {
			r := next_rand(&state) % 13
			if r < 10 {
				nbuf[i] = u8('0' + r)
			} else if r == 10 {
				nbuf[i] = '.'
			} else if r == 11 {
				nbuf[i] = '+'
			} else {
				nbuf[i] = ' '
			}
		}
		s := string(nbuf[:n])
		d := decimals[next_rand(&state) % u64(len(decimals))]
		v1, e1 := parse_units(s, d)
		v2, e2 := old_parse_units(s, d)
		testing.expect_value(t, e1, e2)
		testing.expect(t, v1 == v2)
	}
	below := [9]U256{
		U256_ZERO, u256_from_u64(5), u256_from_u64(12), u256_from_u64(1500),
		u256_from_u64(50000), u256_from_u64(123456), u256_from_u64(1234567),
		u256_from_u64(12), u256_from_u64(123456789012345678),
	}
	for v in below {
		for d in decimals {
			b1, b2: [100]u8
			for i in 0 ..< 100 { b1[i] = 0x77; b2[i] = 0x77 }
			s1, e1 := format_units_buf(v, d, b1[:])
			s2, e2 := old_format_units_buf(v, d, b2[:])
			testing.expect_value(t, e1, e2)
			testing.expect_value(t, s1, s2)
			testing.expect(t, b1 == b2)
		}
	}
	for _ in 0 ..< 800 {
		v := U256{limbs = {next_rand(&state), next_rand(&state), next_rand(&state), next_rand(&state)}}
		d := decimals[next_rand(&state) % u64(len(decimals))]
		b1, b2: [200]u8
		blen := int(next_rand(&state) % 200)
		for i in 0 ..< 200 { b1[i] = 0x77; b2[i] = 0x77 }
		s1, e1 := format_units_buf(v, d, b1[:blen])
		s2, e2 := old_format_units_buf(v, d, b2[:blen])
		testing.expect_value(t, e1, e2)
		testing.expect_value(t, s1, s2)
		testing.expect(t, b1 == b2)
	}
}

@(test)
test_parse_units_error_order :: proc(t: ^testing.T) {
	Case :: struct {
		s:        string,
		decimals: u8,
		want:     Error,
	}
	cases := [?]Case{
		{"", 18, .Invalid_Decimal},
		{"x", 18, .Invalid_Decimal},
		{"1.x", 18, .Invalid_Decimal},
		{"1.2.3", 18, .Invalid_Decimal},
		{".", 18, .Invalid_Decimal},
		{"-1", 18, .Invalid_Decimal},
		{"1", 78, .Overflow},
		{"x", 78, .Overflow},
		{"1.0000001", 6, .Invalid_Decimal},
		{"1.234567x", 2, .Invalid_Decimal},
		{"1.23x", 2, .Invalid_Decimal},
		{"115792089237316195423570985008687907853269984665640564039457584007913129639935", 18, .Overflow},
		{"0.000000000000000001", 18, .None},
		{"1.000000000000000000", 18, .None},
		{"1.0000000000000000000", 18, .Invalid_Decimal},
	}
	for c in cases {
		v1, e1 := parse_units(c.s, c.decimals)
		v2, e2 := old_parse_units(c.s, c.decimals)
		testing.expect_value(t, e1, e2)
		testing.expect_value(t, e1, c.want)
		testing.expect(t, v1 == v2)
	}
	long: [120]u8
	for i in 0 ..< 120 { long[i] = '9' }
	// 120 valid digits overflow with decimals 0; a trailing bad character in
	// the same string must still win as Invalid_Decimal because validation
	// happens before arithmetic in both implementations.
	s := string(long[:])
	v1, e1 := parse_units(s, 0)
	v2, e2 := old_parse_units(s, 0)
	testing.expect_value(t, e1, e2)
	testing.expect_value(t, e1, .Overflow)
	testing.expect(t, v1 == v2)
	long[119] = 'x'
	s = string(long[:])
	v1, e1 = parse_units(s, 0)
	v2, e2 = old_parse_units(s, 0)
	testing.expect_value(t, e1, e2)
	testing.expect_value(t, e1, .Invalid_Decimal)
	testing.expect(t, v1 == v2)
	// Too many fraction digits also loses to a later bad character.
	long[119] = '0'
	for i in 0 ..< 119 { long[i] = '0' }
	long[1] = '.'
	s = string(long[:])
	v1, e1 = parse_units(s, 5)
	v2, e2 = old_parse_units(s, 5)
	testing.expect_value(t, e1, e2)
	testing.expect_value(t, e1, .Invalid_Decimal)
	testing.expect(t, v1 == v2)
	// Long fraction that fits decimals=77 parses exactly; 78 fraction
	// digits are rejected before arithmetic.
	fit: [80]u8
	fit[0] = '0'
	fit[1] = '.'
	for i in 2 ..< 79 { fit[i] = '0' }
	fit[78] = '1'
	s = string(fit[:79])
	v1, e1 = parse_units(s, 77)
	v2, e2 = old_parse_units(s, 77)
	testing.expect_value(t, e1, e2)
	testing.expect_value(t, e1, .None)
	testing.expect(t, v1 == v2)
	s = string(fit[:80])
	fit[79] = '0'
	s = string(fit[:80])
	v1, e1 = parse_units(s, 77)
	v2, e2 = old_parse_units(s, 77)
	testing.expect_value(t, e1, e2)
	testing.expect_value(t, e1, .Invalid_Decimal)
	testing.expect(t, v1 == v2)
}
