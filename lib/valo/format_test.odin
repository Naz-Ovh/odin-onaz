package valo

import "core:mem"
import "core:testing"

@(private)
expect_cases :: proc(
	t: ^testing.T,
	name: string,
	check: proc "contextless" (string) -> bool,
	valid: []string,
	invalid: []string,
) {
	for s in valid {
		testing.expectf(t, check(s), "%s should accept %q", name, s)
	}
	for s in invalid {
		testing.expectf(t, !check(s), "%s should reject %q", name, s)
	}
}

@(test)
test_character_classes :: proc(t: ^testing.T) {
	expect_cases(t, "is_hex", is_hex,
		[]string{"0", "9", "a", "f", "A", "F", "deadBEEF0123"},
		[]string{"", "g", "0x10", "12 3", "é", "\x00"})
	expect_cases(t, "is_digits", is_digits,
		[]string{"0", "1234567890"},
		[]string{"", "12a", "-1", "+1", "1 2", "١"})
	expect_cases(t, "is_alpha", is_alpha,
		[]string{"a", "Z", "Hello"},
		[]string{"", "a1", "a_b", "é", " "})
	expect_cases(t, "is_alnum", is_alnum,
		[]string{"a", "Z", "0", "abc123XYZ"},
		[]string{"", "a-b", "a_b", "a b", "é"})
}

@(test)
test_uuid :: proc(t: ^testing.T) {
	expect_cases(t, "is_uuid", is_uuid,
		[]string{
			"00000000-0000-0000-0000-000000000000",
			"550e8400-e29b-41d4-a716-446655440000",
			"550E8400-E29B-41D4-A716-446655440000",
			"deadBEEF-dead-BEEF-dead-BEEFdeadBEEF",
		},
		[]string{
			"",
			"550e8400e29b41d4a716446655440000",
			"550e8400-e29b-41d4-a716-44665544000",
			"550e8400-e29b-41d4-a716-4466554400000",
			"550e8400-e29b-41d4-a716-44665544000g",
			"550e8400-e29b-41d4_a716-446655440000",
			"550e8400-e29b-41d4-a716_446655440000",
		})
}

@(test)
test_ipv4 :: proc(t: ^testing.T) {
	expect_cases(t, "is_ipv4", is_ipv4,
		[]string{
			"0.0.0.0", "127.0.0.1", "192.168.1.1",
			"255.255.255.255", "1.2.3.4", "10.0.0.255",
		},
		[]string{
			"", "1", "1.2.3", "1.2.3.4.5", "1.2.3.4.",
			".1.2.3.4", "1..2.3", "01.2.3.4", "1.02.3.4",
			"1.2.003.4", "1.2.3.04", "256.1.1.1", "1.1.1.256",
			"1.2.3.4 ", " 1.2.3.4", "1.2.3.a", "1.2.3.-1",
			"1.2.3.4:80", "1,2,3,4", "é.1.1.1",
		})
}

@(test)
test_ipv6 :: proc(t: ^testing.T) {
	expect_cases(t, "is_ipv6", is_ipv6,
		[]string{
			"::",
			"::1",
			"1::",
			"2001:db8::8a2e:370:7334",
			"2001:0db8:0000:0000:0000:ff00:0042:8329",
			"2001:db8:0:0:1:0:0:1",
			"fe80::1",
			"::ffff:192.0.2.128",
			"2001:db8::192.0.2.1",
			"0:0:0:0:0:0:1.2.3.4",
			"ABCD:ef01:2345:6789:ABCD:ef01:2345:6789",
			"1:2:3:4:5:6:7::",
		},
		[]string{
			"", ":", ":::", "1", "1:2:3:4:5:6:7",
			"1:2:3:4:5:6:7:8:9",
			"1:2:3:4:5:6:7:8::",
			"1::2::3",
			"1:2:3:4:5:6:7:8::9",
			"1:2:3:4:5:6:7::1.2.3.4",
			"::1.2.3.4.5",
			"::01.2.3.4",
			"::1.2.3.256",
			"12345::1",
			"g::1",
			"1:2:3:4:5:6:7:1.2.3.4",
			"1:2:3:4:5:6:7:1.2.3",
			"::1:",
			"1::2:",
			"  ::1",
			"::1 ",
			"é::1",
		})
}

@(test)
test_dates_and_rfc3339 :: proc(t: ^testing.T) {
	expect_cases(t, "is_date_iso", is_date_iso,
		[]string{
			"2000-02-29", "2024-02-29", "2023-12-31",
			"1970-01-01", "0001-01-01", "9999-12-31",
			"2024-01-31", "2024-04-30",
		},
		[]string{
			"", "1900-02-29", "2023-02-29", "2100-02-29",
			"2024-00-10", "2024-13-10", "2024-01-00",
			"2024-01-32", "2024-04-31", "2024-1-01",
			"2024-01-1", "2024/01/01", "2024-01-01T",
			"2024-01-01 ", "abcd-01-01", "2024-01-0é",
		})
	expect_cases(t, "is_rfc3339", is_rfc3339,
		[]string{
			"2024-02-29T12:34:56Z",
			"2024-02-29t12:34:56z",
			"2024-02-29 12:34:56Z",
			"2024-01-01T00:00:00+00:00",
			"2024-01-01T00:00:00-23:59",
			"2024-12-31T23:59:60Z",
			"2024-01-01T12:00:00.1Z",
			"2024-01-01T12:00:00.123456789+05:30",
			"2000-02-29T00:00:00Z",
		},
		[]string{
			"", "2024-01-01", "1900-02-29T00:00:00Z",
			"2024-01-01T24:00:00Z",
			"2024-01-01T12:60:00Z",
			"2024-01-01T12:00:61Z",
			"2024-01-01T12:00:00",
			"2024-01-01T12:00:00+24:00",
			"2024-01-01T12:00:00-00:60",
			"2024-01-01T12:00:00. Z",
			"2024-01-01T12:00:00.Z",
			"2024-01-01T12:00:00+05",
			"2024-01-01T12:00:00+0500",
			"2024-01-01T12:00:00Z ",
			"2024-01-01_12:00:00Z",
			"2024-01-01T12:00:00z+01:00",
		})
}

@(test)
test_slug_and_semver :: proc(t: ^testing.T) {
	expect_cases(t, "is_slug", is_slug,
		[]string{"a", "z", "0", "a-b", "hello-world-123", "a1-b2-c3"},
		[]string{
			"", "-", "-a", "a-", "a--b", "Hello", "a_b", "a.b",
			"a b", "é", "a-é", "123-",
		})
	expect_cases(t, "is_semver", is_semver,
		[]string{
			"0.0.0", "1.2.3", "10.20.30", "1.0.0-alpha",
			"1.0.0-alpha.1", "1.0.0-0.3.7", "1.0.0-x.7.z.92",
			"1.0.0-x-y-z.--", "1.0.0+20130313144700",
			"1.0.0-beta+exp.sha.5114f85", "1.0.0+001",
			"1.0.0-01a", "1.0.0+01a.b-2", "999999999999.0.0",
		},
		[]string{
			"", "1", "1.2", "1.2.3.4", "01.2.3", "1.02.3",
			"1.2.03", "1.2.3-", "1.2.3+", "1.2.3-+",
			"1.2.3-alpha..1", "1.2.3-alpha.", "1.2.3-.alpha",
			"1.2.3-01", "1.2.3-00", "1.2.3+a+b", "1.2.3-a_b",
			"1.2.3-a b", "1.2.3x", "v1.2.3", "1.2.3-é",
		})
}

@(test)
test_email :: proc(t: ^testing.T) {
	expect_cases(t, "is_email", is_email,
		[]string{
			"a@b.co", "user@example.com", "user.name@example.com",
			"user+tag@example.co.uk", "first_last@sub.example.org",
			"a-b@example.io", "A.Z9!#$%&'*+-/=?^_`{|}~@Example.COM",
		},
		[]string{
			"", "a", "@", "a@", "@b.co", "a@b", "a@b.c",
			"a@b.12", "a@@b.co", "a@b@c.co",
			".a@b.co", "a.@b.co", "a..b@b.co",
			"a@.b.co", "a@b.co.", "a@b..co",
			"a@-b.co", "a@b-.co", "a@b-.co",
			"a b@b.co", "a@b co", "a@b.co\x00",
			"é@b.co", "a@b.cé", "a@[127.0.0.1]",
		})
	testing.expect(t, is_email("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@example.com"))
	testing.expect(t, !is_email("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@example.com"))
	domain_buf: [253]u8
	n := 0
	for _ in 0 ..< 3 {
		for _ in 0 ..< 63 {
			domain_buf[n] = 'a'
			n += 1
		}
		domain_buf[n] = '.'
		n += 1
	}
	for _ in 0 ..< 61 {
		domain_buf[n] = 'a'
		n += 1
	}
	testing.expect_value(t, n, 253)
	email_buf: [320]u8
	email_buf[0] = 'a'
	email_buf[1] = '@'
	copy(email_buf[2:], domain_buf[:])
	testing.expect(t, is_email(string(email_buf[:2 + 253])))
	domain_over: [254]u8
	copy(domain_over[:253], domain_buf[:])
	domain_over[252] = 'a'
	domain_over[253] = 'a'
	copy(email_buf[2:], domain_over[:])
	testing.expect(t, !is_email(string(email_buf[:2 + 254])))
	copy(email_buf[2:], domain_buf[:63])
	email_buf[2 + 63] = 'a'
	copy(email_buf[2 + 64:], domain_buf[63:])
	testing.expect(t, !is_email(string(email_buf[:2 + 254])))
}

@(test)
test_url :: proc(t: ^testing.T) {
	expect_cases(t, "is_url", is_url,
		[]string{
			"http://example.com",
			"https://example.com/",
			"http://example.com/path/to/file?a=1&b=2#frag",
			"https://sub.example.co.uk:8443/a%20b?q=x+y#top",
			"http://localhost:80",
			"http://127.0.0.1",
			"http://127.0.0.1:65535/path",
			"http://[::1]",
			"http://[::1]:443/",
			"https://[2001:db8::1]/a?b#c",
			"http://example.com/~user/file-1_2.html",
			"http://example.com?x=1",
			"http://example.com#frag",
			"http://example.com:1",
			"http://example.com:80/path:80",
		},
		[]string{
			"", "example.com", "ftp://example.com",
			"http://", "https://", "http:///path",
			"http://:80", "http://example.com:",
			"http://example.com:0", "http://example.com:65536",
			"http://example.com:123456", "http://example.com:80a",
			"http://exa mple.com", "http://example.com/a b",
			"http://example.com/a\nb", "http://example.com/a\x00b",
			"http://ex..ample.com", "http://.example.com",
			"http://example.com.", "http://-example.com",
			"http://example-.com", "http://exa_mple.com",
			"http://example.com/a\"b", "http://example.com/a<b",
			"http://999.1.1.1", "http://1.2.3.04",
			"http://[::1", "http://::1]", "http://[]",
			"http://[::1]x", "http://[::1]:0",
			"http://[::1]:abc", "http://[:::1]",
			"HTTP://example.com", "http://example.com/é",
			"http://user@example.com", "http://a:b:c",
		})
	url_buf: [80]u8
	copy(url_buf[:7], "http://")
	for i in 7 ..< 7 + 64 {
		url_buf[i] = 'a'
	}
	copy(url_buf[7 + 64:], ".com")
	testing.expect(t, !is_url(string(url_buf[:7 + 64 + 4])))
}

@(test)
test_trim_and_case_into :: proc(t: ^testing.T) {
	testing.expect_value(t, trim(""), "")
	testing.expect_value(t, trim(" \t\r\n"), "")
	testing.expect_value(t, trim("  hello \t\n"), "hello")
	testing.expect_value(t, trim("hello world"), "hello world")
	testing.expect_value(t, trim("\r\n a \t"), "a")
	testing.expect_value(t, trim("\v a \f"), "\v a \f")

	src := "  AbC\t "
	trimmed := trim(src)
	testing.expect(t, trimmed == "AbC")
	if len(trimmed) > 0 {
		testing.expect(t, uintptr(raw_data(trimmed)) == uintptr(raw_data(src)) + 2)
	}

	buf: [16]u8
	for i in 0 ..< len(buf) {
		buf[i] = 'x'
	}
	lower_src := "abc-123"
	out, ok := to_lower_into(lower_src, buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, out, lower_src)
	testing.expect(t, raw_data(out) == raw_data(lower_src))
	testing.expect(t, buf[0] == 'x')

	upper_src := "ABC-123"
	out, ok = to_lower_into(upper_src, buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, out, "abc-123")
	testing.expect(t, raw_data(out) == raw_data(buf[:]))
	out, ok = to_lower_into("AbC", buf[:2])
	testing.expect(t, !ok)
	testing.expect_value(t, out, "")
	out, ok = to_lower_into("", buf[:0])
	testing.expect(t, ok)
	testing.expect_value(t, out, "")

	buf[0] = 'x'
	buf[1] = 'x'
	cozy := "XYZ-9"
	out, ok = to_upper_into(cozy, buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, out, "XYZ-9")
	testing.expect(t, raw_data(out) == raw_data(cozy))
	testing.expect(t, buf[0] == 'x' && buf[1] == 'x')
	out, ok = to_upper_into("aBc", buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, out, "ABC")
	out, ok = to_upper_into("aBc", buf[:2])
	testing.expect(t, !ok)
	testing.expect_value(t, out, "")
}

@(test)
test_rune_len :: proc(t: ^testing.T) {
	testing.expect_value(t, rune_len(""), 0)
	testing.expect_value(t, rune_len("hello"), 5)
	testing.expect_value(t, rune_len("héllo"), 5)
	testing.expect_value(t, rune_len("日本語"), 3)
	testing.expect_value(t, rune_len("😀a"), 2)
	testing.expect_value(t, rune_len("aé日😀"), 4)
	testing.expect_value(t, rune_len("é"), 1)
	testing.expect_value(t, rune_len("😀"), 1)
}

@(test)
test_narrow_signed :: proc(t: ^testing.T) {
	ok: bool
	v8, ok8 := narrow_i8(i64(min(i8)))
	testing.expect(t, ok8 && v8 == min(i8))
	v8, ok8 = narrow_i8(i64(max(i8)))
	testing.expect(t, ok8 && v8 == max(i8))
	_, ok = narrow_i8(i64(min(i8)) - 1)
	testing.expect(t, !ok)
	_, ok = narrow_i8(i64(max(i8)) + 1)
	testing.expect(t, !ok)
	v16, ok16 := narrow_i16(i64(min(i16)))
	testing.expect(t, ok16 && v16 == min(i16))
	v16, ok16 = narrow_i16(i64(max(i16)))
	testing.expect(t, ok16 && v16 == max(i16))
	_, ok = narrow_i16(i64(min(i16)) - 1)
	testing.expect(t, !ok)
	_, ok = narrow_i16(i64(max(i16)) + 1)
	testing.expect(t, !ok)
	v32, ok32 := narrow_i32(i64(min(i32)))
	testing.expect(t, ok32 && v32 == min(i32))
	v32, ok32 = narrow_i32(i64(max(i32)))
	testing.expect(t, ok32 && v32 == max(i32))
	_, ok = narrow_i32(i64(min(i32)) - 1)
	testing.expect(t, !ok)
	_, ok = narrow_i32(i64(max(i32)) + 1)
	testing.expect(t, !ok)
	vi, oki := narrow_int(i64(min(int)))
	testing.expect(t, oki && vi == min(int))
	vi, oki = narrow_int(i64(max(int)))
	testing.expect(t, oki && vi == max(int))
	vi, oki = narrow_int(0)
	testing.expect(t, oki && vi == 0)
	when size_of(int) < 8 {
		_, ok = narrow_int(i64(min(int)) - 1)
		testing.expect(t, !ok)
		_, ok = narrow_int(i64(max(int)) + 1)
		testing.expect(t, !ok)
	}
}

@(test)
test_narrow_unsigned :: proc(t: ^testing.T) {
	ok: bool
	vu8, ok8 := narrow_u8(0)
	testing.expect(t, ok8 && vu8 == 0)
	vu8, ok8 = narrow_u8(u64(max(u8)))
	testing.expect(t, ok8 && vu8 == max(u8))
	_, ok = narrow_u8(u64(max(u8)) + 1)
	testing.expect(t, !ok)
	vu16, ok16 := narrow_u16(0)
	testing.expect(t, ok16 && vu16 == 0)
	vu16, ok16 = narrow_u16(u64(max(u16)))
	testing.expect(t, ok16 && vu16 == max(u16))
	_, ok = narrow_u16(u64(max(u16)) + 1)
	testing.expect(t, !ok)
	vu32, ok32 := narrow_u32(0)
	testing.expect(t, ok32 && vu32 == 0)
	vu32, ok32 = narrow_u32(u64(max(u32)))
	testing.expect(t, ok32 && vu32 == max(u32))
	_, ok = narrow_u32(u64(max(u32)) + 1)
	testing.expect(t, !ok)
	vu, oku := narrow_uint(0)
	testing.expect(t, oku && vu == 0)
	vu, oku = narrow_uint(u64(max(uint)))
	testing.expect(t, oku && vu == max(uint))
	when size_of(uint) < 8 {
		_, ok = narrow_uint(u64(max(uint)) + 1)
		testing.expect(t, !ok)
	}
}

@(test)
test_narrow_f32 :: proc(t: ^testing.T) {
	v, ok := narrow_f32(0.0)
	testing.expect(t, ok && v == 0.0)
	v, ok = narrow_f32(-0.0)
	testing.expect(t, ok && v == 0.0)
	v, ok = narrow_f32(1.5)
	testing.expect(t, ok && v == 1.5)
	v, ok = narrow_f32(f64(max(f32)))
	testing.expect(t, ok && v == max(f32))
	v, ok = narrow_f32(f64(min(f32)))
	testing.expect(t, ok && v == min(f32))
	_, ok = narrow_f32(f64(max(f32)) * 2.0)
	testing.expect(t, !ok)
	_, ok = narrow_f32(f64(min(f32)) * 2.0)
	testing.expect(t, !ok)
	_, ok = narrow_f32(transmute(f64)u64(0x7FF0_0000_0000_0000))
	testing.expect(t, !ok)
	_, ok = narrow_f32(transmute(f64)u64(0xFFF0_0000_0000_0000))
	testing.expect(t, !ok)
	_, ok = narrow_f32(transmute(f64)u64(0x7FF8_0000_0000_0000))
	testing.expect(t, !ok)
	v, ok = narrow_f32(1.0e-50)
	testing.expect(t, ok && v == 0.0)
}

@(test)
test_arbitrary_bytes_never_panic :: proc(t: ^testing.T) {
	raw := [4]u8{0x00, 0xFF, 0xC3, 0x28}
	s := string(raw[:])
	testing.expect(t, !is_email(s))
	testing.expect(t, !is_url(s))
	testing.expect(t, !is_ipv6(s))
	testing.expect(t, !is_uuid(s))
	testing.expect(t, !is_date_iso(s))
	testing.expect(t, !is_rfc3339(s))
	testing.expect(t, !is_slug(s))
	testing.expect(t, !is_semver(s))
	for i in 0 ..= len(s) {
		part := s[:i]
		testing.expect(t, !is_email(part))
		testing.expect(t, !is_url(part))
		testing.expect(t, !is_ipv6(part))
	}
}

@(test)
test_zero_allocations :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	all_ok := true
	all_ok = all_ok && is_email("a@b.co")
	all_ok = all_ok && is_url("https://example.com:443/a?b#c")
	all_ok = all_ok && is_uuid("550e8400-e29b-41d4-a716-446655440000")
	all_ok = all_ok && is_ipv4("127.0.0.1")
	all_ok = all_ok && is_ipv6("2001:db8::1")
	all_ok = all_ok && is_date_iso("2024-02-29")
	all_ok = all_ok && is_rfc3339("2024-02-29T12:00:00Z")
	all_ok = all_ok && is_slug("a-b")
	all_ok = all_ok && is_semver("1.2.3-alpha+01")
	all_ok = all_ok && is_hex("dead")
	all_ok = all_ok && is_digits("123")
	all_ok = all_ok && is_alpha("abc")
	all_ok = all_ok && is_alnum("a1")
	all_ok = all_ok && rune_len("aé日😀") == 4
	all_ok = all_ok && trim("  x  ") == "x"

	buf: [16]u8
	out, ok := to_lower_into("AbC", buf[:])
	all_ok = all_ok && ok && out == "abc"
	out, ok = to_upper_into("aBc", buf[:])
	all_ok = all_ok && ok && out == "ABC"
	n8, ok8 := narrow_i8(5)
	all_ok = all_ok && ok8 && n8 == 5
	nu, oku := narrow_uint(7)
	all_ok = all_ok && oku && nu == 7
	nf, okf := narrow_f32(1.5)
	all_ok = all_ok && okf && nf == 1.5

	context.allocator = old
	testing.expect(t, all_ok)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}
