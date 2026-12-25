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
