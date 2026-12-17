package onaz_json

import "core:testing"

@(private)
ct_read_bool :: proc(src: string) -> (bool, Error) {
	c := cursor_init_string(src)
	return cursor_read_bool(&c)
}

@(private)
ct_read_i64 :: proc(src: string) -> (i64, Error) {
	c := cursor_init_string(src)
	return cursor_read_i64(&c)
}

@(private)
ct_read_u64 :: proc(src: string) -> (u64, Error) {
	c := cursor_init_string(src)
	return cursor_read_u64(&c)
}

@(private)
ct_read_f64 :: proc(src: string) -> (f64, Error) {
	c := cursor_init_string(src)
	return cursor_read_f64(&c)
}

@(private)
ct_expect_array_error :: proc(t: ^testing.T, src: string, want: Error_Code) {
	c := cursor_init_string(src)
	err := cursor_enter_array(&c)
	if err.code == .None {
		first := true
		for {
			more, nerr := cursor_next_elem(&c, &first)
			if nerr.code != .None {
				err = nerr
				break
			}
			if !more {
				break
			}
			serr := cursor_skip(&c)
			if serr.code != .None {
				err = serr
				break
			}
		}
	}
	testing.expectf(t, err.code == want, "array %s: got %v want %v", src, err.code, want)
}

@(private)
ct_expect_object_error :: proc(t: ^testing.T, src: string, want: Error_Code) {
	c := cursor_init_string(src)
	err := cursor_enter_object(&c)
	if err.code == .None {
		first := true
		scratch: [dynamic]u8
		defer delete(scratch)
		for {
			_, more, nerr := cursor_next_field(&c, &first, &scratch)
			if nerr.code != .None {
				err = nerr
				break
			}
			if !more {
				break
			}
			serr := cursor_skip(&c)
			if serr.code != .None {
				err = serr
				break
			}
		}
	}
	testing.expectf(t, err.code == want, "object %s: got %v want %v", src, err.code, want)
}

@(test)
test_cursor_init_peek_eof :: proc(t: ^testing.T) {
	c := cursor_init_string("  null \t\r\n ")
	kind, perr := cursor_peek_kind(&c)
	testing.expect(t, perr.code == .None && kind == .Null)
	testing.expect(t, cursor_read_null(&c).code == .None)
	testing.expect(t, cursor_eof(&c))
	testing.expect(t, cursor_finish_trailing(&c).code == .None)

	c = cursor_init_string("true")
	kind, perr = cursor_peek_kind(&c)
	testing.expect(t, perr.code == .None && kind == .Bool)

	c = cursor_init_string("[")
	kind, perr = cursor_peek_kind(&c)
	testing.expect(t, perr.code == .None && kind == .Array)

	c = cursor_init_string("{")
	kind, perr = cursor_peek_kind(&c)
	testing.expect(t, perr.code == .None && kind == .Object)

	c = cursor_init_string("\"x\"")
	kind, perr = cursor_peek_kind(&c)
	testing.expect(t, perr.code == .None && kind == .String)

	c = cursor_init_string("-1.5")
	kind, perr = cursor_peek_kind(&c)
	testing.expect(t, perr.code == .None && kind == .Float)

	c = cursor_init_string(" \n\t ")
	testing.expect(t, cursor_eof(&c))
	kind, perr = cursor_peek_kind(&c)
	testing.expect(t, perr.code == .Eof)
	testing.expect(t, cursor_finish_trailing(&c).code == .None)

	c = cursor_init_string("x")
	_, perr = cursor_peek_kind(&c)
	testing.expect(t, perr.code == .Syntax)
}

@(test)
test_cursor_scalars_literals :: proc(t: ^testing.T) {
	null_errors := []struct {
		src:  string,
		want: Error_Code,
	}{
		{"n", .Eof},
		{"nul", .Eof},
		{"nu ", .Syntax},
		{"nulx", .Syntax},
		{"nullx", .Syntax},
		{"null1", .Syntax},
		{"x", .Syntax},
	}
	for tc in null_errors {
		c := cursor_init_string(tc.src)
		err := cursor_read_null(&c)
		testing.expectf(t, err.code == tc.want, "null %s: got %v want %v", tc.src, err.code, tc.want)
	}
	c := cursor_init_string(" null,")
	testing.expect(t, cursor_read_null(&c).code == .None)
	testing.expect(t, cursor_finish_trailing(&c).code == .Trailing)

	v, berr := ct_read_bool("true")
	testing.expect(t, berr.code == .None && v)
	v, berr = ct_read_bool("  false ")
	testing.expect(t, berr.code == .None && !v)

	bool_errors := []struct {
		src:  string,
		want: Error_Code,
	}{
		{"t", .Eof},
		{"tru", .Eof},
		{"tx", .Syntax},
		{"truex", .Syntax},
		{"f", .Eof},
		{"fals", .Eof},
		{"fx", .Syntax},
		{"falsex", .Syntax},
		{"1", .Syntax},
	}
	for tc in bool_errors {
		c = cursor_init_string(tc.src)
		_, err := cursor_read_bool(&c)
		testing.expectf(t, err.code == tc.want, "bool %s: got %v want %v", tc.src, err.code, tc.want)
	}
	c = cursor_init_string("")
	_, berr = cursor_read_bool(&c)
	testing.expect(t, berr.code == .Eof)
}

@(test)
test_cursor_numbers :: proc(t: ^testing.T) {
	c := cursor_init_string("0")
	p, err := cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Int && p.i_val == 0)

	c = cursor_init_string("-0")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Int && p.i_val == 0)

	c = cursor_init_string(" -9223372036854775808 ")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Int && p.i_val == min(i64))

	c = cursor_init_string("9223372036854775807")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Int && p.i_val == max(i64))

	c = cursor_init_string("9223372036854775808")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Uint && p.u_val == (u64(1) << 63))

	c = cursor_init_string("18446744073709551615")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Uint && p.u_val == max(u64))

	c = cursor_init_string("1.5")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Float && p.f_val == 1.5)

	c = cursor_init_string("1e3")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Float && p.f_val == 1000.0)

	c = cursor_init_string("  -0.25 \n")
	p, err = cursor_read_number(&c)
	testing.expect(t, err.code == .None && p.kind == .Float && p.f_val == -0.25)

	bad_numbers := []string{"01", "-", "1.", ".5", "+1", "1e", "1e+", "1x", "0x10", "--1", "1e400"}
	for src in bad_numbers {
		bc := cursor_init_string(src)
		_, nerr := cursor_read_number(&bc)
		testing.expectf(t, nerr.code == .Number, "number %s: got %v", src, nerr.code)
	}

	ec := cursor_init_string("")
	_, eerr := cursor_read_number(&ec)
	testing.expect(t, eerr.code == .Eof)
}

@(test)
test_cursor_number_conversions :: proc(t: ^testing.T) {
	i, err := ct_read_i64("42")
	testing.expect(t, err.code == .None && i == 42)
	i, err = ct_read_i64("-9223372036854775808")
	testing.expect(t, err.code == .None && i == min(i64))

	i64_bad := []string{"1.5", "1e3", "9223372036854775808", "18446744073709551615", "-9223372036854775809", "x"}
	for src in i64_bad {
		c := cursor_init_string(src)
		_, verr := cursor_read_i64(&c)
		testing.expectf(t, verr.code == .Number, "i64 %s: got %v", src, verr.code)
	}

	u, uerr := ct_read_u64("42")
	testing.expect(t, uerr.code == .None && u == 42)
	u, uerr = ct_read_u64("18446744073709551615")
	testing.expect(t, uerr.code == .None && u == max(u64))
	u, uerr = ct_read_u64("9223372036854775808")
	testing.expect(t, uerr.code == .None && u == (u64(1) << 63))

	u64_bad := []string{"-1", "1.5", "1e3", "18446744073709551616", "-9223372036854775808", "x"}
	for src in u64_bad {
		c := cursor_init_string(src)
		_, verr := cursor_read_u64(&c)
		testing.expectf(t, verr.code == .Number, "u64 %s: got %v", src, verr.code)
	}

	f, ferr := ct_read_f64("42")
	testing.expect(t, ferr.code == .None && f == 42.0)
	f, ferr = ct_read_f64("9223372036854775808")
	testing.expect(t, ferr.code == .None && f == f64(u64(1) << 63))
	f, ferr = ct_read_f64("1.5")
	testing.expect(t, ferr.code == .None && f == 1.5)
	f, ferr = ct_read_f64("-0.25")
	testing.expect(t, ferr.code == .None && f == -0.25)

	c := cursor_init_string("1e400")
	_, ferr = cursor_read_f64(&c)
	testing.expect(t, ferr.code == .Number)
}

@(test)
test_cursor_strings_basic :: proc(t: ^testing.T) {
	src := transmute([]u8)string("\"hello\"")
	c := cursor_init(src)
	scratch: [dynamic]u8
	defer delete(scratch)
	append(&scratch, 's', 'e', 'e', 'd')
	s, escaped, err := cursor_read_string(&c, &scratch)
	testing.expect(t, err.code == .None && !escaped)
	testing.expect(t, s == "hello")
	testing.expect(t, uintptr(raw_data(s)) == uintptr(raw_data(src)) + 1)
	testing.expect(t, len(scratch) == 4)

	c = cursor_init_string("\"\"")
	s, escaped, err = cursor_read_string(&c, nil)
	testing.expect(t, err.code == .None && !escaped && s == "")

	c = cursor_init_string("1")
	_, _, err = cursor_read_string(&c, nil)
	testing.expect(t, err.code == .Syntax)

	c = cursor_init_string("")
	_, _, err = cursor_read_string(&c, nil)
	testing.expect(t, err.code == .Eof)
}

@(test)
test_cursor_strings_escaped :: proc(t: ^testing.T) {
	scratch: [dynamic]u8
	defer delete(scratch)

	c := cursor_init_string("\"a\\nb\\u0041\\uD83D\\uDE00\\t\\r\\b\\f\"")
	s, escaped, err := cursor_read_string(&c, &scratch)
	want := "a\nbA\U0001F600\t\r\b\f"
	testing.expectf(t, err.code == .None && escaped, "got err %v escaped %v", err.code, escaped)
	testing.expectf(t, s == want, "got %q want %q", s, want)
	testing.expect(t, uintptr(raw_data(s)) == uintptr(raw_data(scratch)))
	testing.expect(t, cursor_eof(&c))

	c = cursor_init_string("\"a\\\"b\\\\c\\/d\"")
	s, escaped, err = cursor_read_string(&c, &scratch)
	testing.expect(t, err.code == .None && escaped)
	testing.expectf(t, s == "a\"b\\c/d", "got %q", s)

	c = cursor_init_string("\"ab\\ncd\"")
	first, _, err1 := cursor_read_string(&c, &scratch)
	testing.expect(t, err1.code == .None && first == "ab\ncd")
	c2 := cursor_init_string("\"x\\ty\"")
	second, _, err2 := cursor_read_string(&c2, &scratch)
	testing.expect(t, err2.code == .None && second == "x\ty")
	testing.expect(t, len(scratch) == 3)

	c = cursor_init_string("\"a\\nb\"")
	s, escaped, err = cursor_read_string(&c, nil)
	testing.expect(t, err.code == .No_Mem && !escaped && s == "")

	bad := []struct {
		src:  string,
		want: Error_Code,
	}{
		{"\"\\x\"", .Escape},
		{"\"\\uD800\"", .Escape},
		{"\"\\uZZZZ\"", .Escape},
		{"\"abc", .Eof},
		{"\"a\nb\"", .Syntax},
	}
	for tc in bad {
		bc := cursor_init_string(tc.src)
		_, _, berr := cursor_read_string(&bc, &scratch)
		testing.expectf(t, berr.code == tc.want, "string %s: got %v want %v", tc.src, berr.code, tc.want)
	}

	bad_utf8 := []u8{'"', 0xFF, '"'}
	uc := cursor_init(bad_utf8)
	_, _, uerr := cursor_read_string(&uc, &scratch)
	testing.expect(t, uerr.code == .Utf8)
}

@(test)
test_cursor_read_string_alloc :: proc(t: ^testing.T) {
	src := transmute([]u8)string("\"hello\"")
	c := cursor_init(src)
	borrowed, err := cursor_read_string_alloc(&c, context.allocator)
	testing.expect(t, err.code == .None && borrowed == "hello")
	testing.expect(t, uintptr(raw_data(borrowed)) == uintptr(raw_data(src)) + 1)

	c = cursor_init(src)
	owned, oerr := cursor_read_string_alloc(&c, context.allocator, true)
	testing.expect(t, oerr.code == .None && owned == "hello")
	testing.expect(t, uintptr(raw_data(owned)) != uintptr(raw_data(src)) + 1)
	delete(owned, context.allocator)

	c = cursor_init_string("\"a\\nb\\\"c\"")
	decoded, derr := cursor_read_string_alloc(&c, context.allocator)
	testing.expect(t, derr.code == .None && decoded == "a\nb\"c")
	delete(decoded, context.allocator)

	c = cursor_init_string("\"x\"")
	_, nerr := cursor_read_string_alloc(&c, context.allocator)
	testing.expect(t, nerr.code == .None)
	c = cursor_init_string("\"\\x\"")
	_, nerr2 := cursor_read_string_alloc(&c, context.allocator)
	testing.expect(t, nerr2.code == .Escape)
	c = cursor_init_string("1")
	_, perr := cursor_read_string_alloc(&c, context.allocator)
	testing.expect(t, perr.code == .Syntax)
	c = cursor_init_string("")
	_, eerr := cursor_read_string_alloc(&c, context.allocator)
	testing.expect(t, eerr.code == .Eof)
}

@(test)
test_cursor_arrays_and_objects :: proc(t: ^testing.T) {
	c := cursor_init_string("[ 1, 2, 3 ]")
	testing.expect(t, cursor_enter_array(&c).code == .None)
	first := true
	sum := i64(0)
	count := 0
	for {
		more, err := cursor_next_elem(&c, &first)
		testing.expect(t, err.code == .None)
		if err.code != .None || !more {
			break
		}
		v, verr := cursor_read_i64(&c)
		testing.expect(t, verr.code == .None)
		sum += v
		count += 1
	}
	testing.expect(t, count == 3 && sum == 6)
	testing.expect(t, c.depth == 0 && cursor_eof(&c))

	c = cursor_init_string("[]")
	testing.expect(t, cursor_enter_array(&c).code == .None)
	first = true
	more, err := cursor_next_elem(&c, &first)
	testing.expect(t, err.code == .None && !more && c.depth == 0)

	c = cursor_init_string("[true,false,null]")
	testing.expect(t, cursor_enter_array(&c).code == .None)
	first = true
	_, err = cursor_next_elem(&c, &first)
	testing.expect(t, err.code == .None)
	b, berr := cursor_read_bool(&c)
	testing.expect(t, berr.code == .None && b)
	_, err = cursor_next_elem(&c, &first)
	testing.expect(t, err.code == .None)
	b, berr = cursor_read_bool(&c)
	testing.expect(t, berr.code == .None && !b)
	_, err = cursor_next_elem(&c, &first)
	testing.expect(t, err.code == .None)
	nul_err := cursor_read_null(&c)
	testing.expect(t, nul_err.code == .None)
	more, err = cursor_next_elem(&c, &first)
	testing.expect(t, err.code == .None && !more && c.depth == 0)

}

@(test)
test_cursor_object_iteration :: proc(t: ^testing.T) {
	c := cursor_init_string("{\"a\": 1, \"b\": \"x\", \"c\": [true, false], \"d\": {}}")
	testing.expect(t, cursor_enter_object(&c).code == .None)
	first := true
	key, has, ferr := cursor_next_field(&c, &first, nil)
	testing.expect(t, ferr.code == .None && has && key == "a")
	v, verr := cursor_read_i64(&c)
	testing.expect(t, verr.code == .None && v == 1)

	key, has, ferr = cursor_next_field(&c, &first, nil)
	testing.expect(t, ferr.code == .None && has && key == "b")
	s, _, serr := cursor_read_string(&c, nil)
	testing.expect(t, serr.code == .None && s == "x")

	key, has, ferr = cursor_next_field(&c, &first, nil)
	testing.expect(t, ferr.code == .None && has && key == "c")
	testing.expect(t, cursor_enter_array(&c).code == .None)
	arr_first := true
	for {
		amore, aerr := cursor_next_elem(&c, &arr_first)
		testing.expect(t, aerr.code == .None)
		if aerr.code != .None || !amore {
			break
		}
		testing.expect(t, cursor_skip(&c).code == .None)
	}
	testing.expect(t, c.depth == 1)

	key, has, ferr = cursor_next_field(&c, &first, nil)
	testing.expect(t, ferr.code == .None && has && key == "d")
	testing.expect(t, cursor_enter_object(&c).code == .None)
	d_first := true
	_, dhas, derr := cursor_next_field(&c, &d_first, nil)
	testing.expect(t, derr.code == .None && !dhas && c.depth == 1)
	_, _, ferr2 := cursor_next_field(&c, &first, nil)
	testing.expect(t, ferr2.code == .None)
	testing.expect(t, c.depth == 0 && cursor_eof(&c))

	c = cursor_init_string("{\"a\\nb\": 1}")
	testing.expect(t, cursor_enter_object(&c).code == .None)
	key_scratch: [dynamic]u8
	defer delete(key_scratch)
	first = true
	key, has, ferr = cursor_next_field(&c, &first, &key_scratch)
	testing.expect(t, ferr.code == .None && has && key == "a\nb")

	c = cursor_init_string("{\"a\\nb\": 1}")
	testing.expect(t, cursor_enter_object(&c).code == .None)
	first = true
	_, _, ferr = cursor_next_field(&c, &first, nil)
	testing.expect(t, ferr.code == .No_Mem)

	c = cursor_init_string("[{\"inner\": [1]}]")
	testing.expect(t, cursor_enter_array(&c).code == .None)
	outer_first := true
	has_elem, nerr := cursor_next_elem(&c, &outer_first)
	testing.expect(t, nerr.code == .None && has_elem)
	testing.expect(t, cursor_enter_object(&c).code == .None)
	obj_first := true
	_, has_field, nferr := cursor_next_field(&c, &obj_first, nil)
	testing.expect(t, nferr.code == .None && has_field)
	testing.expect(t, cursor_skip(&c).code == .None)
	_, has_field2, nferr2 := cursor_next_field(&c, &obj_first, nil)
	testing.expect(t, nferr2.code == .None && !has_field2)
	has_more, merr := cursor_next_elem(&c, &outer_first)
	testing.expect(t, merr.code == .None && !has_more)
	testing.expect(t, c.depth == 0)
}

@(test)
test_cursor_malformed_containers :: proc(t: ^testing.T) {
	arrays := []struct {
		src:  string,
		want: Error_Code,
	}{
		{"]", .Syntax},
		{"[", .Eof},
		{"[1", .Eof},
		{"[1,", .Eof},
		{"[1,]", .Syntax},
		{"[,1]", .Syntax},
		{"[1,,2]", .Syntax},
		{"[1 2]", .Syntax},
		{"[1x]", .Number},
		{"[01]", .Number},
		{"[truex]", .Syntax},
		{"[}", .Syntax},
	}
	for tc in arrays {
		ct_expect_array_error(t, tc.src, tc.want)
	}

	objects := []struct {
		src:  string,
		want: Error_Code,
	}{
		{"}", .Syntax},
		{"{", .Eof},
		{"{\"a\":1", .Eof},
		{"{\"a\":1,", .Eof},
		{"{\"a\":1,}", .Syntax},
		{"{,}", .Syntax},
		{"{\"a\":1,,\"b\":2}", .Syntax},
		{"{\"a\":1 \"b\":2}", .Syntax},
		{"{\"a\" 1}", .Syntax},
		{"{1:2}", .Syntax},
		{"{\"a\":}", .Syntax},
		{"{\"a\":1x}", .Number},
		{"{\"a\":tru}", .Syntax},
	}
	for tc in objects {
		ct_expect_object_error(t, tc.src, tc.want)
	}
}

@(test)
test_cursor_depth_limits :: proc(t: ^testing.T) {
	c := cursor_init_string("[[[]]]", 2)
	testing.expect(t, cursor_skip(&c).code == .Depth)

	c = cursor_init_string("[[1],2]", 2)
	testing.expect(t, cursor_skip(&c).code == .None)
	testing.expect(t, cursor_eof(&c))

	c = cursor_init_string("[[[]]]", 2)
	testing.expect(t, cursor_enter_array(&c).code == .None)
	first := true
	_, err := cursor_next_elem(&c, &first)
	testing.expect(t, err.code == .None)
	testing.expect(t, cursor_enter_array(&c).code == .None)
	first = true
	_, err = cursor_next_elem(&c, &first)
	testing.expect(t, err.code == .None)
	testing.expect(t, cursor_enter_array(&c).code == .Depth)

	c = cursor_init_string("{\"a\":{\"b\":1}}", 1)
	_, ferr := cursor_find_field(&c, "target")
	testing.expect(t, ferr.code == .Depth)

	buf: [1100]u8
	for k in 0 ..< 512 {
		buf[k] = '['
		buf[1024 - 1 - k] = ']'
	}
	c = cursor_init(buf[:1024], 0)
	testing.expect(t, cursor_skip(&c).code == .None)
	for k in 0 ..< 513 {
		buf[k] = '['
		buf[1026 - 1 - k] = ']'
	}
	c = cursor_init(buf[:1026], 0)
	testing.expect(t, cursor_skip(&c).code == .Depth)
}

@(test)
test_cursor_skip_and_raw :: proc(t: ^testing.T) {
	src := transmute([]u8)string("  {\"a\": [1, 2]} tail")
	c := cursor_init(src)
	raw, err := cursor_read_raw(&c)
	testing.expect(t, err.code == .None)
	testing.expect(t, string(raw) == "{\"a\": [1, 2]}")
	testing.expect(t, c.pos == 2 + len(string(raw)))
	testing.expect(t, cursor_finish_trailing(&c).code == .Trailing)

	c = cursor_init_string(" true ")
	raw, err = cursor_read_raw(&c)
	testing.expect(t, err.code == .None && string(raw) == "true")
	testing.expect(t, cursor_finish_trailing(&c).code == .None)

	c = cursor_init_string("{\"a\":[1,true,null,\"x\\ny\"],\"b\":-1.5e2} \t")
	testing.expect(t, cursor_skip(&c).code == .None)
	testing.expect(t, c.depth == 0 && cursor_eof(&c))
	testing.expect(t, cursor_finish_trailing(&c).code == .None)

	bad := []struct {
		src:  string,
		want: Error_Code,
	}{
		{"", .Eof},
		{"[", .Eof},
		{"{\"a\":[1,2", .Eof},
		{"[1,]", .Syntax},
		{"[1 2]", .Syntax},
		{"{\"a\":[1,]}", .Syntax},
		{"{\"a\" 1}", .Syntax},
		{"\"abc", .Eof},
		{"01", .Number},
		{"truex", .Syntax},
	}
	for tc in bad {
		sc := cursor_init_string(tc.src)
		rraw, serr := cursor_read_raw(&sc)
		testing.expectf(t, serr.code == tc.want && rraw == nil, "raw %s: got %v want %v", tc.src, serr.code, tc.want)
		sc2 := cursor_init_string(tc.src)
		serr2 := cursor_skip(&sc2)
		testing.expectf(t, serr2.code == tc.want, "skip %s: got %v want %v", tc.src, serr2.code, tc.want)
	}
}

@(test)
test_cursor_find_field :: proc(t: ^testing.T) {
	src := "{\"a\":1,\"b\":{\"c\":2},\"d\":\"v\"}"
	c := cursor_init_string(src)
	found, err := cursor_find_field(&c, "b")
	testing.expect(t, err.code == .None && found)
	testing.expect(t, cursor_skip(&c).code == .None)
	testing.expect(t, c.depth == 1)
	testing.expect(t, cursor_finish_object(&c).code == .None)
	testing.expect(t, c.depth == 0 && cursor_eof(&c))

	c = cursor_init_string(src)
	found, err = cursor_find_field(&c, "d")
	testing.expect(t, err.code == .None && found)
	s, _, serr := cursor_read_string(&c, nil)
	testing.expect(t, serr.code == .None && s == "v")
	testing.expect(t, cursor_finish_object(&c).code == .None)
	testing.expect(t, c.depth == 0 && cursor_eof(&c))

	c = cursor_init_string("{\"a\":1,\"b\":2} tail")
	found, err = cursor_find_field(&c, "zz")
	testing.expect(t, err.code == .None && !found)
	testing.expect(t, c.depth == 0)
	testing.expect(t, cursor_finish_trailing(&c).code == .Trailing)

	c = cursor_init_string("{\"target\":\"yes\",\"other\":3}")
	found, err = cursor_find_field(&c, "target")
	testing.expect(t, err.code == .None && found)
	s, _, serr = cursor_read_string(&c, nil)
	testing.expect(t, serr.code == .None && s == "yes")
	testing.expect(t, cursor_finish_object(&c).code == .None)
	testing.expect(t, c.depth == 0 && cursor_eof(&c))

	scratch: [dynamic]u8
	defer delete(scratch)
	c = cursor_init_string("{\"x\\ny\":1,\"target\":2}")
	found, err = cursor_find_field(&c, "target", &scratch)
	testing.expect(t, err.code == .None && found)
	v, verr := cursor_read_i64(&c)
	testing.expect(t, verr.code == .None && v == 2)
	testing.expect(t, cursor_finish_object(&c).code == .None)

	c = cursor_init_string("{\"x\\ny\":1,\"target\":2}")
	found, err = cursor_find_field(&c, "x\ny", &scratch)
	testing.expect(t, err.code == .None && found)
	v, verr = cursor_read_i64(&c)
	testing.expect(t, verr.code == .None && v == 1)
	testing.expect(t, cursor_finish_object(&c).code == .None)

	c = cursor_init_string("[1,2]")
	_, err = cursor_find_field(&c, "a")
	testing.expect(t, err.code == .Syntax)

	c = cursor_init_string("{\"a\":{\"b\":1}}", 1)
	_, err = cursor_find_field(&c, "z")
	testing.expect(t, err.code == .Depth)

	c = cursor_init_string("{\"a\":1,\"b\":2,}")
	found, err = cursor_find_field(&c, "z")
	testing.expect(t, err.code == .Syntax && !found)
}
