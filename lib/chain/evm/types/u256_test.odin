package types

import "core:testing"

U256_MAX_DEC :: "115792089237316195423570985008687907853269984665640564039457584007913129639935"

@(test)
test_u256_conversions :: proc(t: ^testing.T) {
	v, err := u256_to_u64(u256_from_u64(42))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, v, u64(42))
	_, oerr := u256_to_u64(U256_MAX)
	testing.expect_value(t, oerr, Error.Overflow)
	w, werr := u256_to_u128(U256_MAX)
	testing.expect_value(t, werr, Error.Overflow)
	testing.expect_value(t, w, u128(0))
	big := u256_from_u128((u128(0xFFFF_FFFF_FFFF_FFFF) << 64) | 7)
	testing.expect_value(t, big.limbs[0], u64(7))
	testing.expect_value(t, big.limbs[1], u64(0xFFFF_FFFF_FFFF_FFFF))
	back, berr := u256_to_u128(big)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, back, (u128(0xFFFF_FFFF_FFFF_FFFF) << 64) | 7)
}

@(test)
test_u256_be_le_bytes :: proc(t: ^testing.T) {
	b := u256_to_be_bytes(u256_from_u64(0x0102))
	testing.expect_value(t, b[30], u8(0x01))
	testing.expect_value(t, b[31], u8(0x02))
	testing.expect_value(t, b[0], u8(0))
	testing.expect(t, u256_from_be_bytes(b) == u256_from_u64(0x0102))
	lb := u256_to_le_bytes(u256_from_u64(0x0102))
	testing.expect_value(t, lb[0], u8(0x02))
	testing.expect_value(t, lb[1], u8(0x01))
	testing.expect(t, u256_from_le_bytes(lb) == u256_from_u64(0x0102))
	testing.expect(t, u256_from_be_bytes(u256_to_be_bytes(U256_MAX)) == U256_MAX)
	s, serr := u256_from_be_slice({0x01, 0x00})
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, s == u256_from_u64(256))
	z, _ := u256_from_be_slice({})
	testing.expect(t, u256_is_zero(z))
	long: [33]u8
	_, lerr := u256_from_be_slice(long[:])
	testing.expect_value(t, lerr, Error.Invalid_Length)
}

@(test)
test_u256_lengths_cmp :: proc(t: ^testing.T) {
	testing.expect_value(t, u256_be_trimmed_len({}), 0)
	testing.expect_value(t, u256_be_trimmed_len(u256_from_u64(255)), 1)
	testing.expect_value(t, u256_be_trimmed_len(u256_from_u64(256)), 2)
	testing.expect_value(t, u256_be_trimmed_len(U256_MAX), 32)
	testing.expect_value(t, u256_bit_len({}), 0)
	testing.expect_value(t, u256_bit_len(u256_from_u64(1)), 1)
	testing.expect_value(t, u256_bit_len(u256_shl(u256_from_u64(1), 255)), 256)
	testing.expect_value(t, u256_byte_len(u256_from_u64(0x0100)), 2)
	testing.expect_value(t, u256_cmp(u256_from_u64(1), u256_from_u64(2)), -1)
	testing.expect_value(t, u256_cmp(u256_from_u64(2), u256_from_u64(2)), 0)
	testing.expect(t, u256_lt(u256_from_u64(1), u256_from_u64(2)))
	testing.expect(t, u256_le(u256_from_u64(2), u256_from_u64(2)))
	testing.expect(t, u256_gt(U256_MAX, u256_from_u64(0)))
	testing.expect(t, u256_ge(u256_from_u64(2), u256_from_u64(2)))
	testing.expect(t, u256_eq(U256_MAX, U256_MAX))
}

@(test)
test_u256_add_sub :: proc(t: ^testing.T) {
	r, err := u256_checked_add(U256_MAX, u256_from_u64(1))
	testing.expect_value(t, err, Error.Overflow)
	testing.expect(t, u256_is_zero(r))
	r2, err2 := u256_checked_add(u256_from_u64(40), u256_from_u64(2))
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, r2 == u256_from_u64(42))
	testing.expect(t, u256_add(U256_MAX, u256_from_u64(1)) == U256_ZERO)
	ov, of := u256_overflowing_add(U256_MAX, u256_from_u64(1))
	testing.expect(t, of)
	testing.expect(t, u256_is_zero(ov))
	s, serr := u256_checked_sub(u256_from_u64(0), u256_from_u64(1))
	testing.expect_value(t, serr, Error.Underflow)
	testing.expect(t, s == U256_MAX)
	testing.expect(t, u256_sub(u256_from_u64(43), u256_from_u64(1)) == u256_from_u64(42))
	_, sof := u256_overflowing_sub(u256_from_u64(0), u256_from_u64(1))
	testing.expect(t, sof)
}

@(test)
test_u256_mul :: proc(t: ^testing.T) {
	m := u256_from_u64(0xFFFF_FFFF_FFFF_FFFF)
	r, err := u256_checked_mul(m, m)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, r.limbs[0], u64(1))
	testing.expect_value(t, r.limbs[1], u64(0xFFFF_FFFF_FFFF_FFFE))
	testing.expect_value(t, r.limbs[2], u64(0))
	_, oerr := u256_checked_mul(u256_shl(u256_from_u64(1), 255), u256_from_u64(2))
	testing.expect_value(t, oerr, Error.Overflow)
	testing.expect(t, u256_mul(u256_from_u64(6), u256_from_u64(7)) == u256_from_u64(42))
	_, of := u256_overflowing_mul(U256_MAX, u256_from_u64(2))
	testing.expect(t, of)
	testing.expect(t, u256_mul(U256_MAX, u256_from_u64(0)) == U256_ZERO)
}

@(test)
test_u256_div_rem_fast_paths :: proc(t: ^testing.T) {
	q, r, err := u256_div_rem(U256_MAX, u256_from_u64(10))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, r, u256_from_u64(5))
	rec := u256_add(u256_mul(q, u256_from_u64(10)), r)
	testing.expect(t, rec == U256_MAX)
	q2, r2, _ := u256_div_rem(u256_from_u64(3), u256_from_u64(10))
	testing.expect(t, u256_is_zero(q2))
	testing.expect(t, r2 == u256_from_u64(3))
	_, _, zerr := u256_div_rem(u256_from_u64(1), U256_ZERO)
	testing.expect_value(t, zerr, Error.Divide_By_Zero)
	// u128 fast path: (2^128-1) / 2^64 = 2^64-1 remainder 2^64-1.
	a128 := u256_from_u128((u128(max(u64)) << 64) | u128(max(u64)))
	b128 := u256_from_u128(u128(1) << 64)
	q3, r3, _ := u256_div_rem(a128, b128)
	testing.expect(t, q3 == u256_from_u64(0xFFFF_FFFF_FFFF_FFFF))
	testing.expect(t, r3 == u256_from_u64(0xFFFF_FFFF_FFFF_FFFF))
}

@(test)
test_u256_div_rem_knuth :: proc(t: ^testing.T) {
	// (2^256-1) / 2^255 = 1 remainder 2^255-1.
	half := u256_shl(u256_from_u64(1), 255)
	q, r, err := u256_div_rem(U256_MAX, half)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, q == u256_from_u64(1))
	minus1, _ := u256_checked_sub(half, u256_from_u64(1))
	testing.expect(t, r == minus1)
	// 2^192 / (2^64+1): q = 2^128-2^64, r = 2^64.
	a := u256_shl(u256_from_u64(1), 192)
	b := u256_add(u256_shl(u256_from_u64(1), 64), u256_from_u64(1))
	q2, r2, _ := u256_div_rem(a, b)
	want_q := u256_sub(u256_shl(u256_from_u64(1), 128), u256_shl(u256_from_u64(1), 64))
	testing.expect(t, q2 == want_q)
	testing.expect(t, r2 == u256_shl(u256_from_u64(1), 64))
	// Normalisation shift s=62: 2^192 / (2^65+1).
	b3 := u256_add(u256_shl(u256_from_u64(1), 65), u256_from_u64(1))
	q3, r3, _ := u256_div_rem(a, b3)
	testing.expect_value(t, q3.limbs[0], u64(0xC000_0000_0000_0000))
	testing.expect_value(t, q3.limbs[1], u64(0x7FFF_FFFF_FFFF_FFFF))
	testing.expect(t, r3 == u256_from_u64(0x4000_0000_0000_0000))
	// Identity checks on fixed multi-limb pairs (incl. s>0 divisors).
	pairs := [][2]string{
		{"80000000000000007ffffffffffffffe00000000000000010000000000000000",
		 "00000000000000008000000000000000ffffffffffffffffffffffffffffffff"},
		{"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
		 "0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20"},
		{"1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef",
		 "00000000000000ff1234567890abcdef1234"},
	}
	for p in pairs {
		av, aerr := u256_from_hex(p[0])
		bv, berr := u256_from_hex(p[1])
		testing.expect_value(t, aerr, Error.None)
		testing.expect_value(t, berr, Error.None)
		pq, pr, derr := u256_div_rem(av, bv)
		testing.expect_value(t, derr, Error.None)
		testing.expect(t, u256_lt(pr, bv))
		back, berr2 := u256_checked_add(u256_mul(pq, bv), pr)
		testing.expect_value(t, berr2, Error.None)
		testing.expect(t, back == av)
	}
}

@(test)
test_u256_div_rem_addback :: proc(t: ^testing.T) {
	// Constructed Knuth D add-back trigger: the qhat estimate passes
	// the two-limb correction test yet is one too large, forcing the
	// D6 add-back. Expected values from exact integer arithmetic.
	a, aerr := u256_from_hex("80000000000000007ffffffffffffffe00000000000000010000000000000000")
	b, berr := u256_from_hex("00000000000000008000000000000000ffffffffffffffffffffffffffffffff")
	wq, _ := u256_from_hex("000000000000000000000000000000000000000000000000fffffffffffffffe")
	wr, _ := u256_from_hex("000000000000000080000000000000000000000000000001fffffffffffffffe")
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, berr, Error.None)
	q, r, err := u256_div_rem(a, b)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, q == wq)
	testing.expect(t, r == wr)
}

@(test)
test_u256_shifts_bits_pow :: proc(t: ^testing.T) {
	testing.expect(t, u256_shl(u256_from_u64(1), 255) == U256{limbs = {0, 0, 0, 0x8000_0000_0000_0000}})
	testing.expect(t, u256_is_zero(u256_shl(u256_from_u64(1), 256)))
	_, serr := u256_checked_shl(u256_from_u64(1), 256)
	testing.expect_value(t, serr, Error.Overflow)
	testing.expect(t, u256_shr(U256_MAX, 255) == u256_from_u64(1))
	testing.expect(t, u256_shr(u256_from_u64(0x0100), 8) == u256_from_u64(1))
	testing.expect(t, u256_shl(u256_from_u64(1), 65).limbs[1] == u64(2))
	testing.expect(t, u256_bit_and(U256_MAX, u256_from_u64(0x0F)) == u256_from_u64(0x0F))
	testing.expect(t, u256_bit_or(u256_from_u64(0xF0), u256_from_u64(0x0F)) == u256_from_u64(0xFF))
	testing.expect(t, u256_bit_xor(U256_MAX, U256_MAX) == U256_ZERO)
	testing.expect(t, u256_bit_not(U256_ZERO) == U256_MAX)
	p, perr := u256_pow_checked(u256_from_u64(2), u256_from_u64(10))
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, p == u256_from_u64(1024))
	p0, _ := u256_pow_checked(u256_from_u64(0), u256_from_u64(0))
	testing.expect(t, p0 == u256_from_u64(1))
	p5, _ := u256_pow_checked(u256_from_u64(5), u256_from_u64(0))
	testing.expect(t, p5 == u256_from_u64(1))
	_, oerr := u256_pow_checked(u256_from_u64(2), u256_from_u64(256))
	testing.expect_value(t, oerr, Error.Overflow)
	p10, _ := u256_pow_checked(u256_from_u64(10), u256_from_u64(77))
	ps := u256_to_dec_string(p10)
	defer delete(ps)
	testing.expect_value(t, len(ps), 78)
	testing.expect_value(t, ps[0], u8('1'))
	all_zero := true
	for i in 1 ..< len(ps) {
		if ps[i] != '0' {
			all_zero = false
		}
	}
	testing.expect(t, all_zero)
}

@(test)
test_u256_hex :: proc(t: ^testing.T) {
	v, err := u256_from_hex("0xFF")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, v == u256_from_u64(255))
	v2, _ := u256_from_hex("ff")
	testing.expect(t, v2 == v)
	v3, _ := u256_from_hex("0X0001")
	testing.expect(t, v3 == u256_from_u64(1))
	_, e1 := u256_from_hex("")
	testing.expect_value(t, e1, Error.Invalid_Hex)
	_, e2 := u256_from_hex("0x")
	testing.expect_value(t, e2, Error.Invalid_Hex)
	_, e3 := u256_from_hex("0x12g4")
	testing.expect_value(t, e3, Error.Invalid_Hex)
	_, e4 := u256_from_hex("fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff")
	testing.expect_value(t, e4, Error.Overflow)
	mx, _ := u256_from_hex("0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff")
	testing.expect(t, mx == U256_MAX)
	buf: [66]u8
	s, serr := u256_to_hex_buf(u256_from_u64(0xFF), buf[:])
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, s, "0x00000000000000000000000000000000000000000000000000000000000000ff")
	small: [10]u8
	_, berr := u256_to_hex_buf(u256_from_u64(1), small[:])
	testing.expect_value(t, berr, Error.Buffer_Too_Small)
	hs := u256_to_hex_string(U256_MAX)
	defer delete(hs)
	testing.expect_value(t, hs, "0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff")
}

@(test)
test_u256_quantity_hex :: proc(t: ^testing.T) {
	v, err := u256_from_quantity_hex("0x0")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, u256_is_zero(v))
	v2, _ := u256_from_quantity_hex("0x1a2B")
	testing.expect(t, v2 == u256_from_u64(0x1A2B))
	_, e1 := u256_from_quantity_hex("0x01")
	testing.expect_value(t, e1, Error.Invalid_Hex)
	_, e2 := u256_from_quantity_hex("0x")
	testing.expect_value(t, e2, Error.Invalid_Hex)
	_, e3 := u256_from_quantity_hex("1a2b")
	testing.expect_value(t, e3, Error.Invalid_Hex)
	_, e4 := u256_from_quantity_hex("0x00")
	testing.expect_value(t, e4, Error.Invalid_Hex)
	_, e5 := u256_from_quantity_hex("0x0x1")
	testing.expect_value(t, e5, Error.Invalid_Hex)
	buf: [66]u8
	s, _ := u256_to_quantity_hex_buf(U256_ZERO, buf[:])
	testing.expect_value(t, s, "0x0")
	s2, _ := u256_to_quantity_hex_buf(u256_from_u64(255), buf[:])
	testing.expect_value(t, s2, "0xff")
	tiny: [3]u8
	_, berr := u256_to_quantity_hex_buf(u256_from_u64(255), tiny[:])
	testing.expect_value(t, berr, Error.Buffer_Too_Small)
	// Round-trip quantity encoding.
	for val in ([]U256{u256_from_u64(0), u256_from_u64(1), U256_MAX}) {
		qs, _ := u256_to_quantity_hex_buf(val, buf[:])
		back, qerr := u256_from_quantity_hex(qs)
		testing.expect_value(t, qerr, Error.None)
		testing.expect(t, back == val)
	}
}

@(test)
test_u256_dec :: proc(t: ^testing.T) {
	mx, err := u256_from_dec(U256_MAX_DEC)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, mx == U256_MAX)
	buf: [78]u8
	s, serr := u256_to_dec_buf(mx, buf[:])
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, s, U256_MAX_DEC)
	z, _ := u256_to_dec_buf(U256_ZERO, buf[:])
	testing.expect_value(t, z, "0")
	chunk, _ := u256_from_dec("10000000000000000000") // 10^19 chunk boundary
	cs, _ := u256_to_dec_buf(chunk, buf[:])
	testing.expect_value(t, cs, "10000000000000000000")
	_, e1 := u256_from_dec("")
	testing.expect_value(t, e1, Error.Invalid_Decimal)
	_, e2 := u256_from_dec("-1")
	testing.expect_value(t, e2, Error.Invalid_Decimal)
	_, e3 := u256_from_dec("12a3")
	testing.expect_value(t, e3, Error.Invalid_Decimal)
	_, e4 := u256_from_dec("115792089237316195423570985008687907853269984665640564039457584007913129639936")
	testing.expect_value(t, e4, Error.Overflow)
	plus, _ := u256_from_dec("+42")
	testing.expect(t, plus == u256_from_u64(42))
	tiny: [2]u8
	_, berr := u256_to_dec_buf(U256_MAX, tiny[:])
	testing.expect_value(t, berr, Error.Buffer_Too_Small)
	ds := u256_to_dec_string(u256_from_u64(12345))
	defer delete(ds)
	testing.expect_value(t, ds, "12345")
}

@(test)
test_u256_units :: proc(t: ^testing.T) {
	one_ether, err := parse_units("1", u8(Unit.Ether))
	testing.expect_value(t, err, Error.None)
	es := u256_to_dec_string(one_ether)
	defer delete(es)
	testing.expect_value(t, es, "1000000000000000000")
	v, _ := parse_units("1.5", 18)
	testing.expect(t, v == u256_from_u64(1500000000000000000))
	g, gerr := parse_units("0.000000001", u8(Unit.Gwei))
	testing.expect_value(t, gerr, Error.None)
	testing.expect(t, g == u256_from_u64(1))
	usdc, uerr := parse_units("12.34", 6)
	testing.expect_value(t, uerr, Error.None)
	testing.expect(t, usdc == u256_from_u64(12340000))
	w, _ := parse_units("42", u8(Unit.Wei))
	testing.expect(t, w == u256_from_u64(42))
	// Formats.
	buf: [160]u8
	f1, _ := format_units_buf(one_ether, 18, buf[:])
	testing.expect_value(t, f1, "1.0")
	f0, _ := format_units_buf(U256_ZERO, 18, buf[:])
	testing.expect_value(t, f0, "0.0")
	f2, _ := format_units_buf(usdc, 6, buf[:])
	testing.expect_value(t, f2, "12.34")
	f3, _ := format_units_buf(u256_from_u64(1), 9, buf[:])
	testing.expect_value(t, f3, "0.000000001")
	f4, _ := format_units_buf(u256_from_u64(5), 0, buf[:])
	testing.expect_value(t, f4, "5")
	f5, _ := format_units_buf(u256_from_u64(1500000000000000000), 18, buf[:])
	testing.expect_value(t, f5, "1.5")
	// Errors.
	_, e1 := parse_units("", 18)
	testing.expect_value(t, e1, Error.Invalid_Decimal)
	_, e2 := parse_units("1.2.3", 18)
	testing.expect_value(t, e2, Error.Invalid_Decimal)
	_, e3 := parse_units(".", 18)
	testing.expect_value(t, e3, Error.Invalid_Decimal)
	_, e4 := parse_units("1.0000001", 6)
	testing.expect_value(t, e4, Error.Invalid_Decimal)
	_, e5 := parse_units("-1", 18)
	testing.expect_value(t, e5, Error.Invalid_Decimal)
	_, e6 := parse_units("1", 78)
	testing.expect_value(t, e6, Error.Overflow)
	small: [2]u8
	_, e7 := format_units_buf(one_ether, 18, small[:])
	testing.expect_value(t, e7, Error.Buffer_Too_Small)
	// Allocating wrapper + round-trip.
	fs := format_units(one_ether, 18)
	defer delete(fs)
	testing.expect_value(t, fs, "1.0")
	rt, rerr := parse_units(fs, 18)
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, rt == one_ether)
}

// Amounts below one whole unit keep every fraction digit in place.
@(test)
test_format_units_below_one :: proc(t: ^testing.T) {
	Case :: struct {
		value:    u64,
		decimals: u8,
		want:     string,
	}
	cases := [?]Case{
		{0, 18, "0.0"},
		{5, 6, "0.000005"},
		{12, 6, "0.000012"},
		{1500, 6, "0.0015"},
		{50000, 6, "0.05"},
		{123456, 6, "0.123456"},
		{1234567, 6, "1.234567"},
		{12, 18, "0.000000000000000012"},
		{123456789012345678, 18, "0.123456789012345678"},
	}
	for c in cases {
		buf: [100]u8
		got, err := format_units_buf(u256_from_u64(c.value), c.decimals, buf[:])
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, got, c.want)
		back, perr := parse_units(got, c.decimals)
		testing.expect(t, perr == .None && back == u256_from_u64(c.value))
	}
}
