package onaz_json

import "core:testing"

@(private, require_results)
bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private)
check_decode :: proc(t: ^testing.T, src: []u8, want: []u8) {
	dst: [dynamic]u8
	defer delete(dst)
	out_start, out_end, next_pos, ec, ep := decode_escaped_string(src, 0, &dst)
	testing.expectf(t, ec == .None, "unexpected decode error %v at %d", ec, ep)
	testing.expect(t, out_start == 0)
	testing.expect(t, out_end == len(want))
	testing.expect(t, next_pos == len(src))
	testing.expect(t, len(dst) == len(want))
	if len(dst) == len(want) {
		for i in 0 ..< len(want) {
			if dst[i] != want[i] {
				testing.expectf(t, false, "byte %d: got %02x want %02x", i, dst[i], want[i])
				break
			}
		}
	}
}

@(private)
check_decode_error :: proc(t: ^testing.T, src: []u8, want: Error_Code) {
	dst: [dynamic]u8
	defer delete(dst)
	_, _, _, ec, ep := decode_escaped_string(src, 0, &dst)
	testing.expectf(t, ec == want, "got %v at %d, want %v", ec, ep, want)
	testing.expect(t, len(dst) == 0)
}

@(test)
test_skip_ws_lengths :: proc(t: ^testing.T) {
	buf: [160]u8
	ws := [4]u8{' ', '\t', '\n', '\r'}
	lengths := [6]int{0, 1, 15, 16, 17, 64}
	for l in lengths {
		for k in 0 ..< l {
			buf[k] = ws[k % 4]
		}
		buf[l] = 'x'
		src := buf[:l + 1]
		got := skip_ws(src, 0)
		testing.expectf(t, got == l, "len %d: got %d", l, got)
		got_eof := skip_ws(buf[:l], 0)
		testing.expectf(t, got_eof == l, "eof len %d: got %d", l, got_eof)
	}
	buf[0] = 'x'
	testing.expect(t, skip_ws(buf[:1], 0) == 0)
	buf[0] = 0x00
	testing.expect(t, skip_ws(buf[:1], 0) == 0)
	buf[0] = 'x'
	testing.expect(t, skip_ws(buf[:1], 5) == 1)
	testing.expect(t, skip_ws(buf[:1], -3) == 0)
}

@(test)
test_scan_clean_lengths :: proc(t: ^testing.T) {
	buf: [140]u8
	for l in 0 ..= 100 {
		buf[0] = '"'
		for k in 0 ..< l {
			buf[1 + k] = u8('a' + (k % 26))
		}
		buf[1 + l] = '"'
		r := scan_string_fast(buf[:l + 2], 0)
		testing.expectf(t, r.err_code == .None, "len %d err %v", l, r.err_code)
		testing.expect(t, !r.has_escape)
		testing.expect(t, r.start == 1)
		testing.expect(t, r.end == 1 + l)
		testing.expect(t, r.next_pos == l + 2)
	}
	for pos in 0 ..< 40 {
		buf[0] = '"'
		for k in 0 ..< 40 {
			buf[1 + k] = 'a'
		}
		buf[41] = '"'
		buf[1 + pos] = '"'
		rq := scan_string_fast(buf[:42], 0)
		testing.expect(t, rq.err_code == .None && !rq.has_escape)
		testing.expect(t, rq.end == 1 + pos && rq.next_pos == 2 + pos)

		buf[1 + pos] = '\\'
		rb := scan_string_fast(buf[:42], 0)
		testing.expect(t, rb.err_code == .None && rb.has_escape)
		testing.expect(t, rb.start == 1 && rb.end == 1 + pos)

		buf[1 + pos] = 0x01
		rc := scan_string_fast(buf[:42], 0)
		testing.expect(t, rc.err_code == .Syntax && rc.err_pos == 1 + pos)
	}
}

@(test)
test_scan_escape_and_errors :: proc(t: ^testing.T) {
	r := scan_string_fast(bytes_of("\"ab\\ncd\""), 0)
	testing.expect(t, r.err_code == .None)
	testing.expect(t, r.has_escape)
	testing.expect(t, r.start == 1)
	testing.expect(t, r.end == 3)
	testing.expect(t, r.next_pos == 3)

	raw_ctrl := scan_string_fast(bytes_of("\"a\nb\""), 0)
	testing.expect(t, raw_ctrl.err_code == .Syntax && raw_ctrl.err_pos == 2)

	eof := scan_string_fast(bytes_of("\"abc"), 0)
	testing.expect(t, eof.err_code == .Eof)

	bad_utf8 := []u8{'"', 0xFF, '"'}
	bu := scan_string_fast(bad_utf8, 0)
	testing.expect(t, bu.err_code == .Utf8 && bu.err_pos == 1)

	good_utf8 := []u8{'"', 0xF0, 0x9F, 0x98, 0x80, '"'}
	gu := scan_string_fast(good_utf8, 0)
	testing.expect(t, gu.err_code == .None && !gu.has_escape)
	testing.expect(t, gu.start == 1 && gu.end == 5 && gu.next_pos == 6)
}

@(test)
test_validate_and_scan_utf8 :: proc(t: ^testing.T) {
	Case :: struct {
		bs:        [4]u8,
		n:         int,
		want_len:  int,
		want_valid: bool,
	}
	cases := []Case{
		{{0xC2, 0x80, 0, 0}, 2, 2, true},
		{{0xDF, 0xBF, 0, 0}, 2, 2, true},
		{{0xE0, 0xA0, 0x80, 0}, 3, 3, true},
		{{0xE2, 0x82, 0xAC, 0}, 3, 3, true},
		{{0xED, 0x9F, 0xBF, 0}, 3, 3, true},
		{{0xF0, 0x90, 0x80, 0x80}, 4, 4, true},
		{{0xF4, 0x8F, 0xBF, 0xBF}, 4, 4, true},
		{{0x80, 0, 0, 0}, 1, 0, false},
		{{0xBF, 0, 0, 0}, 1, 0, false},
		{{0xC0, 0x80, 0, 0}, 2, 0, false},
		{{0xC1, 0xBF, 0, 0}, 2, 0, false},
		{{0xE0, 0x9F, 0xBF, 0}, 3, 0, false},
		{{0xED, 0xA0, 0x80, 0}, 3, 0, false},
		{{0xED, 0xBF, 0xBF, 0}, 3, 0, false},
		{{0xF0, 0x8F, 0xBF, 0xBF}, 4, 0, false},
		{{0xF4, 0x90, 0x80, 0x80}, 4, 0, false},
		{{0xF5, 0x80, 0x80, 0x80}, 4, 0, false},
		{{0xC2, 0, 0, 0}, 1, 0, false},
		{{0xE2, 0x82, 0, 0}, 2, 0, false},
		{{0xF0, 0x90, 0x80, 0}, 3, 0, false},
	}
	for c in cases {
		arr := c.bs
		data := arr[:c.n]
		seq, ok := validate_utf8_char(data, 0)
		testing.expectf(t, ok == c.want_valid && seq == c.want_len, "seq %d ok %v", seq, ok)
		q: [8]u8
		q[0] = '"'
		for k in 0 ..< c.n {
			q[1 + k] = data[k]
		}
		q[c.n + 1] = '"'
		src := q[:c.n + 2]
		r := scan_string_fast(src, 0)
		if c.want_valid {
			testing.expectf(t, r.err_code == .None && !r.has_escape, "valid utf8 err %v", r.err_code)
			testing.expect(t, r.end == c.n + 1 && r.next_pos == c.n + 2)
		} else {
			testing.expectf(t, r.err_code == .Utf8 && r.err_pos == 1, "invalid utf8 err %v", r.err_code)
		}
	}
}

@(test)
test_decode_escapes :: proc(t: ^testing.T) {
	check_decode(t, bytes_of("\"A\""), bytes_of("A"))
	check_decode(t, bytes_of("\"hello\\nworld\""), bytes_of("hello\nworld"))
	all_src := []u8{'"', '\\', '"', '\\', '\\', '\\', '/', '\\', 'b', '\\', 'f', '\\', 'n', '\\', 'r', '\\', 't', '"'}
	all_want := []u8{'"', '\\', '/', 0x08, 0x0C, 0x0A, 0x0D, 0x09}
	check_decode(t, all_src, all_want)
	check_decode(t, bytes_of("\"\\u0041\""), bytes_of("A"))
	check_decode(t, bytes_of("\"\\u00e9\""), []u8{0xC3, 0xA9})
	check_decode(t, bytes_of("\"\\u20ac\""), []u8{0xE2, 0x82, 0xAC})
	check_decode(t, bytes_of("\"\\uD83D\\uDE00\""), []u8{0xF0, 0x9F, 0x98, 0x80})
	check_decode(t, bytes_of("\"\\u0000\""), []u8{0})
	check_decode(t, bytes_of("\"\\uFFFF\""), []u8{0xEF, 0xBF, 0xBF})
	check_decode(t, bytes_of("\"a\\n\\u00e9b\""), []u8{'a', 0x0A, 0xC3, 0xA9, 'b'})
	mixed := []u8{'"', 0xC3, 0xA9, '\\', 'n', 0xF0, 0x9F, 0x98, 0x80, '"'}
	check_decode(t, mixed, []u8{0xC3, 0xA9, 0x0A, 0xF0, 0x9F, 0x98, 0x80})

	// Append mode keeps existing dst prefix and reports the right range.
	dst: [dynamic]u8
	defer delete(dst)
	append(&dst, u8('X'))
	out_start, out_end, next_pos, ec, _ := decode_escaped_string(bytes_of("\"hi\\n\""), 0, &dst)
	testing.expect(t, ec == .None && out_start == 1 && out_end == 4 && next_pos == 6)
	testing.expect(t, len(dst) == 4 && dst[0] == 'X' && dst[1] == 'h' && dst[2] == 'i' && dst[3] == '\n')
}

@(test)
test_decode_errors :: proc(t: ^testing.T) {
	check_decode_error(t, bytes_of("\"\\uD800\""), .Escape)
	check_decode_error(t, bytes_of("\"\\uD83Dx\""), .Escape)
	check_decode_error(t, bytes_of("\"\\uD83D\\u0041\""), .Escape)
	check_decode_error(t, bytes_of("\"\\uDC00\""), .Escape)
	check_decode_error(t, bytes_of("\"\\u12G4\""), .Escape)
	check_decode_error(t, bytes_of("\"\\u12"), .Eof)
	check_decode_error(t, bytes_of("\"\\uD83D\\u12"), .Eof)
	check_decode_error(t, bytes_of("\"\\x\""), .Escape)
	check_decode_error(t, []u8{'"', 'a', 0x01, '"'}, .Syntax)
	check_decode_error(t, bytes_of("\"abc"), .Eof)
	check_decode_error(t, []u8{'"', '\\', 'n', 0xFF, '"'}, .Utf8)
}

@(test)
test_skip_ws_comments :: proc(t: ^testing.T) {
	src := bytes_of("  // hi\n  /* x */ 42")
	pos, ok := skip_ws_comments(src, 0, true)
	testing.expect(t, ok && pos == 18 && src[pos] == '4')
	pos, ok = skip_ws_comments(src, 0, false)
	testing.expect(t, ok && pos == 2 && src[pos] == '/')
	pos, ok = skip_ws_comments(bytes_of(" /* abc"), 0, true)
	testing.expect(t, !ok && pos == len(bytes_of(" /* abc")))
	pos, ok = skip_ws_comments(bytes_of(" / 42"), 0, true)
	testing.expect(t, ok && pos == 1)
	pos, ok = skip_ws_comments(bytes_of("// eof"), 0, true)
	testing.expect(t, ok && pos == 6)
	pos, ok = skip_ws_comments(bytes_of("/*a*/42"), 0, true)
	testing.expect(t, ok && pos == 5)
}

@(test)
test_skip_value_valid :: proc(t: ^testing.T) {
	valid := []string{
		"null", "true", "false", "0", "-0", "123", "-45", "1.5", "0.125",
		"1e10", "1E+2", "1.25e-3", "-0.0e0", "\"hello\"",
		"\"a\\uD83D\\uDE00b\"", "[]", "[1,2,3]", "[[[]]]", "{}",
		"{\"a\":1}", "{\"a\": [1, 2], \"b\": {\"c\": null}}",
		"{\"a\": {}, \"b\": [1, 2], \"c\": [[], {}]}",
		"[true, false, null, \"x\", -1.5e+2]",
	}
	for s in valid {
		src := bytes_of(s)
		next_pos, ec, ep := skip_value(src, 0, 512)
		testing.expectf(t, ec == .None, "src %s err %v at %d", s, ec, ep)
		testing.expectf(t, next_pos == len(src), "src %s next %d len %d", s, next_pos, len(src))
	}
	src := bytes_of("[1,2] tail")
	next_pos, ec, _ := skip_value(src, 0, 512)
	testing.expect(t, ec == .None && next_pos == 5)
	src2 := bytes_of("123,")
	next_pos, ec, _ = skip_value(src2, 0, 512)
	testing.expect(t, ec == .None && next_pos == 3)
}

@(test)
test_skip_value_invalid :: proc(t: ^testing.T) {
	Case :: struct {
		src:  string,
		code: Error_Code,
	}
	cases := []Case{
		{"", .Eof},
		{"   ", .Eof},
		{"tru", .Eof},
		{"truex", .Syntax},
		{"nul", .Eof},
		{"falsey", .Syntax},
		{"01", .Number},
		{"-01", .Number},
		{"1.", .Number},
		{"1e", .Number},
		{"1e+", .Number},
		{"-", .Number},
		{"+1", .Syntax},
		{".5", .Syntax},
		{"[1,]", .Syntax},
		{"[1 2]", .Syntax},
		{"[,1]", .Syntax},
		{"[true false]", .Syntax},
		{"{\"a\":1,}", .Syntax},
		{"{\"a\" 1}", .Syntax},
		{"{\"a\":}", .Syntax},
		{"{1:2}", .Syntax},
		{"[1}", .Syntax},
		{"{\"a\":1]", .Syntax},
		{"{\"a\":[1,2}", .Syntax},
		{"\"\\q\"", .Escape},
		{"\"\\uD800\"", .Escape},
		{"\"a\nx\"", .Syntax},
		{"[\"a\"x]", .Syntax},
	}
	for c in cases {
		src := bytes_of(c.src)
		_, ec, _ := skip_value(src, 0, 512)
		testing.expectf(t, ec == c.code, "src %s got %v want %v", c.src, ec, c.code)
	}
}

@(test)
test_skip_value_depth :: proc(t: ^testing.T) {
	scalar := bytes_of("42")
	_, ec, _ := skip_value(scalar, 0, 0)
	testing.expect(t, ec == .None)
	for s in ([]string{"[]", "{}"}) {
		_, ec, _ = skip_value(bytes_of(s), 0, 0)
		testing.expectf(t, ec == .Depth, "src %s got %v", s, ec)
	}

	nested := bytes_of("[[[[[1]]]]]")
	_, ec, _ = skip_value(nested, 0, 5)
	testing.expect(t, ec == .None)
	_, ec, _ = skip_value(nested, 0, 4)
	testing.expect(t, ec == .Depth)

	obj := bytes_of("{\"a\":{\"b\":{\"c\":1}}}")
	_, ec, _ = skip_value(obj, 0, 3)
	testing.expect(t, ec == .None)
	_, ec, _ = skip_value(obj, 0, 2)
	testing.expect(t, ec == .Depth)

	buf: [1030]u8
	for k in 0 ..< 513 {
		buf[k] = '['
	}
	buf[513] = '0'
	for k in 0 ..< 513 {
		buf[514 + k] = ']'
	}
	src := buf[:1027]
	_, ec, _ = skip_value(src, 0, 512)
	testing.expect(t, ec == .Depth)
	next_pos, ec2, _ := skip_value(src, 0, 1024)
	testing.expect(t, ec2 == .None && next_pos == len(src))
}
