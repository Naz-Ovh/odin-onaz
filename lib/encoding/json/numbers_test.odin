package onaz_json

import "core:strconv"
import "core:testing"

@(private, require_results)
parse_str :: proc(s: string) -> Parsed_Number {
	bytes := transmute([]u8)s
	return parse_number(bytes, 0)
}

@(private, require_results)
format_into :: proc(buf: ^[dynamic]u8, v: f64) -> (string, bool) {
	clear(buf)
	ok := append_f64(buf, v)
	if !ok {
		return "", false
	}
	return string(buf[:]), true
}

@(private, require_results)
is_inf_bits :: proc(bits: u64) -> bool {
	return (bits & 0x7fff_ffff_ffff_ffff) == 0x7ff0_0000_0000_0000
}

@(test)
test_parse_boundary_ints :: proc(t: ^testing.T) {
	cases := []struct {
		s:     string,
		kind:  Kind,
		i_val: i64,
		u_val: u64,
	}{
		{"0", .Int, 0, 0},
		{"-0", .Int, 0, 0},
		{"1", .Int, 1, 0},
		{"-1", .Int, -1, 0},
		{"9223372036854775807", .Int, max(i64), 0},
		{"-9223372036854775808", .Int, min(i64), 0},
		{"9223372036854775808", .Uint, 0, 9223372036854775808},
		{"18446744073709551615", .Uint, 0, max(u64)},
		{"10000000000000000999", .Uint, 0, 10000000000000000999},
		{"123456789012345", .Int, 123456789012345, 0},
	}
	for c in cases {
		p := parse_str(c.s)
		testing.expect_value(t, p.err_code, Error_Code.None)
		testing.expect_value(t, p.kind, c.kind)
		testing.expect_value(t, p.next_pos, len(c.s))
		if c.kind == .Int {
			testing.expect_value(t, p.i_val, c.i_val)
		} else {
			testing.expect_value(t, p.u_val, c.u_val)
		}
	}
}

@(test)
test_parse_boundary_promotions :: proc(t: ^testing.T) {
	for s in ([]string{
		"18446744073709551616",
		"1000000000000000000000000000000000000000",
		"-9223372036854775809",
		"-18446744073709551616",
	}) {
		p := parse_str(s)
		testing.expect_value(t, p.err_code, Error_Code.None)
		testing.expect_value(t, p.kind, Kind.Float)
		expected, ok := strconv.parse_f64(s)
		testing.expect(t, ok)
		testing.expect_value(t, transmute(u64)p.f_val, transmute(u64)expected)
	}
}

@(test)
test_parse_invalid_numbers :: proc(t: ^testing.T) {
	for s in ([]string{
		"01", "-01", "+1", ".5", "1.", "1e", "1e+", "1e-", "-", "--1", "-+1",
		"1e400", "-1e400", "NaN", "Infinity", "-Infinity", "0x10", "1e1.0",
		"1..2", "", "-.", "e1", "00", "-00", "1e++1", "1e+-1", "1e999999999999999999999",
	}) {
		p := parse_str(s)
		if s == "0x10" || s == "1e1.0" {
			testing.expect(t, p.err_code == .None && p.next_pos < len(s))
			continue
		}
		testing.expect_value(t, p.err_code, Error_Code.Number)
	}
}

@(test)
test_parse_tricky_floats :: proc(t: ^testing.T) {
	for s in ([]string{
		"0.0", "-0.0", "0.1", "0.3", "0.2", "-73.98542800000001",
		"5e-324", "4.9406564584124654e-324", "1.7976931348623157e308",
		"2.2250738585072014e-308", "2.225073858507201e-308",
		"1.000000000000000005", "208242248572366000.0",
		"9223372036854775808.0", "-9223372036854775809.0",
		"1e-400", "1.23e-320", "1e22", "1e23", "1.2345678901234567e-300",
		"123456789012345678901234567890.0", "0.000000000000000000000000000001",
	}) {
		p := parse_str(s)
		testing.expect_value(t, p.err_code, Error_Code.None)
		testing.expect_value(t, p.kind, Kind.Float)
		expected, ok := strconv.parse_f64(s)
		testing.expect(t, ok)
		testing.expectf(
			t,
			transmute(u64)p.f_val == transmute(u64)expected,
			"%s: got %x expected %x",
			s,
			transmute(u64)p.f_val,
			transmute(u64)expected,
		)
	}
}

@(test)
test_parse_canada_style_and_random_decimals :: proc(t: ^testing.T) {
	coords := []string{
		"-65.613616999999977", "-66.033889900000004", "-66.665838900000009",
		"-71.658985800000002", "-73.98542800000001", "-79.298666899999994",
		"-81.250717700000004", "-89.999999999999986", "-123.45678901234567",
		"45.000000000000007", "72.123456789012345", "0.000012345678901234567",
	}
	for s in coords {
		p := parse_str(s)
		testing.expect_value(t, p.err_code, Error_Code.None)
		expected, ok := strconv.parse_f64(s)
		testing.expect(t, ok)
		testing.expectf(
			t,
			transmute(u64)p.f_val == transmute(u64)expected,
			"%s mismatch",
			s,
		)
	}
	state := u64(0x9e3779b97f4a7c15)
	digit_string: [40]u8
	for _ in 0 ..< 5000 {
		state = state ~ (state << 13)
		state = state ~ (state >> 7)
		state = state ~ (state << 17)
		len_int := int(state % 8) + 1
		len_frac := int((state >> 8) % 20) + 1
		idx := 0
		if (state >> 16) & 1 != 0 {
			digit_string[idx] = '-'
			idx += 1
		}
		digit_string[idx] = u8('0' + (state >> 20) % 9 + 1)
		idx += 1
		for _ in 1 ..< len_int {
			digit_string[idx] = u8('0' + (state >> 24) % 10)
			idx += 1
		}
		digit_string[idx] = '.'
		idx += 1
		for _ in 0 ..< len_frac {
			digit_string[idx] = u8('0' + (state >> 28) % 10)
			idx += 1
		}
		s := string(digit_string[:idx])
		p := parse_str(s)
		expected, ok := strconv.parse_f64(s)
		testing.expect(t, ok && p.err_code == .None)
		if transmute(u64)p.f_val != transmute(u64)expected {
			testing.expectf(t, false, "random parse mismatch %s", s)
			return
		}
	}
}

@(test)
test_parse_exponent_and_integer_edge :: proc(t: ^testing.T) {
	for s in ([]string{
		"1e0", "1e+2", "1E-2", "-1e-2", "1e-400", "2e-324", "10e-324",
		"123456789012345678901234567890", "-123456789012345678901234567890",
		"9007199254740992", "9007199254740993", "9007199254740993.0",
		"0.0000000000000000000000001", "1000000000000000000000000",
	}) {
		p := parse_str(s)
		expected, ok := strconv.parse_f64(s)
		testing.expect(t, ok)
		testing.expect_value(t, p.err_code, Error_Code.None)
		f: f64
		switch p.kind {
		case .Float: f = p.f_val
		case .Int: f = f64(p.i_val)
		case .Uint: f = f64(p.u_val)
		case .Null, .Bool, .String, .Array, .Object:
		}
		testing.expectf(
			t,
			transmute(u64)f == transmute(u64)expected,
			"%s mismatch",
			s,
		)
	}
}

@(test)
test_append_integers :: proc(t: ^testing.T) {
	u_cases := []struct{ v: u64, want: string }{
		{0, "0"}, {1, "1"}, {9, "9"}, {10, "10"}, {99, "99"}, {100, "100"},
		{123456789, "123456789"}, {1234567890123456789, "1234567890123456789"},
		{max(u64), "18446744073709551615"},
	}
	for c in u_cases {
		buf: [dynamic]u8
		ok := append_u64(&buf, c.v)
		testing.expect(t, ok)
		testing.expect_value(t, string(buf[:]), c.want)
		delete(buf)
	}
	i_cases := []struct{ v: i64, want: string }{
		{0, "0"}, {1, "1"}, {-1, "-1"}, {-99, "-99"}, {-100, "-100"},
		{min(i64), "-9223372036854775808"}, {max(i64), "9223372036854775807"},
		{-123456789012345, "-123456789012345"},
	}
	for c in i_cases {
		buf: [dynamic]u8
		ok := append_i64(&buf, c.v)
		testing.expect(t, ok)
		testing.expect_value(t, string(buf[:]), c.want)
		delete(buf)
	}
}

@(test)
test_append_f64_special_and_basic :: proc(t: ^testing.T) {
	buf: [dynamic]u8
	defer delete(buf)
	testing.expect(t, !append_f64(&buf, transmute(f64)u64(0x7ff0_0000_0000_0000)))
	testing.expect(t, !append_f64(&buf, transmute(f64)u64(0x7ff8_0000_0000_0000)))
	testing.expect(t, !append_f64(&buf, transmute(f64)u64(0xfff0_0000_0000_0000)))
	s, ok := format_into(&buf, 0.0)
	testing.expect(t, ok)
	testing.expect_value(t, s, "0.0")
	s, ok = format_into(&buf, -0.0)
	testing.expect(t, ok)
	testing.expect_value(t, s, "-0.0")
	s, ok = format_into(&buf, 1.0)
	testing.expect(t, ok)
	testing.expect_value(t, s, "1.0")
	s, ok = format_into(&buf, -123.5)
	testing.expect(t, ok)
	testing.expect_value(t, s, "-123.5")
	s, ok = format_into(&buf, 1e21)
	testing.expect(t, ok)
	testing.expect_value(t, s, "1e21")
	s, ok = format_into(&buf, 1e-7)
	testing.expect(t, ok)
	testing.expect_value(t, s, "1e-7")
}

@(test)
test_f64_round_trip_bits :: proc(t: ^testing.T) {
	edge_bits := []u64{
		0x0000_0000_0000_0000, 0x8000_0000_0000_0000,
		0x0000_0000_0000_0001, 0x8000_0000_0000_0001,
		0x000f_ffff_ffff_ffff, 0x0010_0000_0000_0000,
		0x3ff0_0000_0000_0000, 0x3ff0_0000_0000_0001,
		0x7fef_ffff_ffff_ffff, 0x7ff0_0000_0000_0000,
		0x000f_ffff_ffff_ffff,
		0x4009_21fb_5444_2d18, 0x3fd3_3333_3333_3333,
		0x4341_c379_6000_0000, 0x44b5_2d05_e83f_9000,
	}
	buf: [dynamic]u8
	defer delete(buf)
	for raw in edge_bits {
		if ((raw >> 52) & 0x7ff) == 0x7ff {
			continue
		}
		v := transmute(f64)raw
		s, ok := format_into(&buf, v)
		testing.expect(t, ok)
		p := parse_number(transmute([]u8)s, 0)
		testing.expect_value(t, p.err_code, Error_Code.None)
		testing.expect_value(t, p.kind, Kind.Float)
		testing.expect_value(t, p.next_pos, len(s))
		testing.expectf(
			t,
			transmute(u64)p.f_val == raw,
			"edge %x formatted %s reparsed %x",
			raw,
			s,
			transmute(u64)p.f_val,
		)
	}
	state := u64(0x1234_5678_9abc_def0)
	for _ in 0 ..< 20000 {
		state = state ~ (state << 13)
		state = state ~ (state >> 7)
		state = state ~ (state << 17)
		raw := state
		if ((raw >> 52) & 0x7ff) == 0x7ff {
			continue
		}
		v := transmute(f64)raw
		clear(&buf)
		ok := append_f64(&buf, v)
		testing.expect(t, ok)
		if !ok {
			return
		}
		p := parse_number(buf[:], 0)
		if p.err_code != .None || p.kind != .Float || transmute(u64)p.f_val != raw {
			testing.expectf(
				t,
				false,
				"roundtrip %x formatted %s reparsed %x (%v)",
				raw,
				string(buf[:]),
				transmute(u64)p.f_val,
				p.err_code,
			)
			return
		}
		testing.expect_value(t, p.next_pos, len(buf))
	}
}

@(test)
test_parse_matches_strconv_random_strings :: proc(t: ^testing.T) {
	state := u64(0x1234_5678_9abc_def0)
	buf: [64]u8
	for _ in 0 ..< 5000 {
		state = state*6364136223846793005 + 1442695040888963407
		idx := 0
		if state & 1 != 0 {
			buf[idx] = '-'
			idx += 1
		}
		nd := int((state >> 4) % 22) + 1
		digits := state >> 8
		buf[idx] = u8('0' + (digits % 9) + 1)
		idx += 1
		for i in 1 ..< nd {
			buf[idx] = u8('0' + (digits >> uint(i % 56)) % 10)
			idx += 1
		}
		if (state >> 3) & 1 != 0 {
			buf[idx] = '.'
			idx += 1
			nf := int((state >> 16) % 20) + 1
			for i in 0 ..< nf {
				buf[idx] = u8('0' + (state >> uint((i % 50) + 2)) % 10)
				idx += 1
			}
		}
		if (state >> 5) & 1 != 0 {
			buf[idx] = 'e'
			idx += 1
			e := int((state >> 24) % 700) - 350
			if e < 0 {
				buf[idx] = '-'
				idx += 1
				e = -e
			}
			buf[idx] = u8('0' + e / 100)
			buf[idx + 1] = u8('0' + (e / 10) % 10)
			buf[idx + 2] = u8('0' + e % 10)
			idx += 3
		}
		s := string(buf[:idx])
		p := parse_str(s)
		expected, ok := strconv.parse_f64(s)
		if !ok || is_inf_bits(transmute(u64)expected) {
			continue
		}
		testing.expect_value(t, p.err_code, Error_Code.None)
		f: f64
		switch p.kind {
		case .Float: f = p.f_val
		case .Int: f = f64(p.i_val)
		case .Uint: f = f64(p.u_val)
		case .Null, .Bool, .String, .Array, .Object:
		}
		testing.expectf(
			t,
			transmute(u64)f == transmute(u64)expected,
			"%s mismatch got %x expected %x",
			s,
			transmute(u64)f,
			transmute(u64)expected,
		)
	}
}
