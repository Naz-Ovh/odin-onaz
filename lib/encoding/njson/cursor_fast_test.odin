// Regression tests for cursor string/number fast paths, field walk and skip.
package njson

import "core:strings"
import "core:testing"

@(test)
test_cursor_fast_string_paths :: proc(t: ^testing.T) {
	long :: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	src := `{"s":"hello","long":"` + long + `","utf":"café","esc":"a\nb\"c","empty":""}`
	c := cursor_init_string(src)
	testing.expect_value(t, cursor_enter_object(&c).code, Error_Code.None)
	scratch: [dynamic]u8
	defer delete(scratch)
	want_keys := [?]string{"s", "long", "utf", "esc", "empty"}
	want_vals := [?]string{"hello", long, "café", "a\nb\"c", ""}
	first := true
	for i in 0 ..< len(want_keys) {
		key, more, ferr := cursor_next_field(&c, &first, &scratch)
		testing.expect_value(t, ferr.code, Error_Code.None)
		testing.expect_value(t, more, true)
		testing.expect_value(t, key, want_keys[i])
		val, esc, serr := cursor_read_string(&c, &scratch)
		testing.expect_value(t, serr.code, Error_Code.None)
		testing.expect_value(t, esc, i == 3)
		testing.expect_value(t, val, want_vals[i])
	}
	_, more, end_err := cursor_next_field(&c, &first, &scratch)
	testing.expect_value(t, end_err.code, Error_Code.None)
	testing.expect_value(t, more, false)
	testing.expect_value(t, c.depth, u32(0))
	testing.expect_value(t, cursor_eof(&c), true)

	// Plain strings in the alloc reader take the same fast path, with optional copy.
	c2 := cursor_init_string(`"` + long + `"`)
	alloced, aerr := cursor_read_string_alloc(&c2, context.allocator, true)
	testing.expect_value(t, aerr.code, Error_Code.None)
	testing.expect_value(t, alloced, long)
	delete(alloced)

	// Error positions for the cold fallbacks remain exact.
	bad_eof := strings.concatenate([]string{`"`, long})
	defer delete(bad_eof)
	eof_err := ct_read_string_error(t, bad_eof)
	testing.expect_value(t, eof_err.code, Error_Code.Eof)
	testing.expect_value(t, eof_err.offset, u32(len(bad_eof)))
	ctrl := "\"a\x01b\""
	ctrl_err := ct_read_string_error(t, ctrl)
	testing.expect_value(t, ctrl_err.code, Error_Code.Syntax)
	testing.expect_value(t, ctrl_err.offset, u32(2))
	esc_err := ct_read_string_error(t, `"a\qb"`)
	testing.expect(t, esc_err.code != Error_Code.None)
}

@(private)
ct_read_string_error :: proc(t: ^testing.T, src: string) -> Error {
	c := cursor_init_string(src)
	scratch: [dynamic]u8
	defer delete(scratch)
	_, _, err := cursor_read_string(&c, &scratch)
	return err
}

@(test)
test_cursor_fast_number_reads :: proc(t: ^testing.T) {
	src := `{"i":-9223372036854775808,"u":18446744073709551615,"f":-1.25e2,"big":123456789012345678901234567890}`
	c := cursor_init_string(src)
	testing.expect_value(t, cursor_enter_object(&c).code, Error_Code.None)
	scratch: [dynamic]u8
	defer delete(scratch)
	first := true
	key, more, ferr := cursor_next_field(&c, &first, &scratch)
	testing.expect_value(t, ferr.code, Error_Code.None)
	testing.expect_value(t, key, "i")
	iv, ie := cursor_read_i64(&c)
	testing.expect_value(t, ie.code, Error_Code.None)
	testing.expect_value(t, iv, min(i64))

	key, more, ferr = cursor_next_field(&c, &first, &scratch)
	testing.expect_value(t, ferr.code, Error_Code.None)
	testing.expect_value(t, key, "u")
	uv, ue := cursor_read_u64(&c)
	testing.expect_value(t, ue.code, Error_Code.None)
	testing.expect_value(t, uv, max(u64))

	key, more, ferr = cursor_next_field(&c, &first, &scratch)
	testing.expect_value(t, ferr.code, Error_Code.None)
	testing.expect_value(t, key, "f")
	fv, fe := cursor_read_f64(&c)
	testing.expect_value(t, fe.code, Error_Code.None)
	testing.expect_value(t, fv, -125.0)

	key, more, ferr = cursor_next_field(&c, &first, &scratch)
	testing.expect_value(t, ferr.code, Error_Code.None)
	testing.expect_value(t, key, "big")
	bf, bfe := cursor_read_f64(&c)
	testing.expect_value(t, bfe.code, Error_Code.None)
	testing.expect(t, bf > 1.23e29 && bf < 1.24e29)

	// Bad literals/numbers still report the old positions.
	bad := cursor_init_string("01")
	_, berr := cursor_read_number(&bad)
	testing.expect_value(t, berr.code, Error_Code.Number)
	bad2 := cursor_init_string("1x")
	_, berr2 := cursor_read_number(&bad2)
	testing.expect_value(t, berr2.code, Error_Code.Number)
	testing.expect_value(t, berr2.offset, u32(1))
}

@(test)
test_cursor_fast_field_and_skip_paths :: proc(t: ^testing.T) {
	// Minified and spaced walks agree on values and final positions.
	docs := [?]string{
		`{"a":[1,2,3],"b":{"c":"x","d":true},"e":null}`,
		"{\n \"a\" : [ 1 , 2 , 3 ] ,\n \"b\" : { \"c\" : \"x\" , \"d\" : true } ,\n \"e\" : null }",
	}
	for src in docs {
		c := cursor_init_string(src)
		testing.expect_value(t, cursor_enter_object(&c).code, Error_Code.None)
		scratch: [dynamic]u8
		defer delete(scratch)
		first := true
		for {
			key, more, ferr := cursor_next_field(&c, &first, &scratch)
			testing.expect_value(t, ferr.code, Error_Code.None)
			if !more { break }
			if key == "a" {
				testing.expect_value(t, cursor_enter_array(&c).code, Error_Code.None)
				afirst := true
				count := 0
				for {
					amore, aerr := cursor_next_elem(&c, &afirst)
					testing.expect_value(t, aerr.code, Error_Code.None)
					if !amore { break }
					v, verr := cursor_read_i64(&c)
					testing.expect_value(t, verr.code, Error_Code.None)
					count += 1
					testing.expect_value(t, v, i64(count))
				}
			} else {
				testing.expect_value(t, cursor_skip(&c).code, Error_Code.None)
			}
		}
		testing.expect_value(t, c.depth, u32(0))
		testing.expect_value(t, cursor_eof(&c), true)
	}

	// Error positions of trailing/missing punctuation in fast next paths.
	checks := [?]struct{ src: string, code: Error_Code, off: u32 }{
		{`[1,]`, .Syntax, 3},
		{`[1, ]`, .Syntax, 4},
		{`{"a":1,}`, .Syntax, 7},
		{`{"a" 1}`, .Syntax, 5},
		{`{"a":1 x}`, .Syntax, 7},
	}
	for ck in checks {
		c := cursor_init_string(ck.src)
		if ck.src[0] == '[' {
			testing.expect_value(t, cursor_enter_array(&c).code, Error_Code.None)
			first := true
			for {
				more, err := cursor_next_elem(&c, &first)
				if err.code != .None {
					testing.expect_value(t, err.code, ck.code)
					testing.expect_value(t, err.offset, ck.off)
					break
				}
				if !more { break }
				if serr := cursor_skip(&c); serr.code != .None {
					testing.expect_value(t, serr.code, ck.code)
					testing.expect_value(t, serr.offset, ck.off)
					break
				}
			}
		} else {
			testing.expect_value(t, cursor_enter_object(&c).code, Error_Code.None)
			first := true
			scratch: [dynamic]u8
			defer delete(scratch)
			for {
				_, more, err := cursor_next_field(&c, &first, &scratch)
				if err.code != .None {
					testing.expect_value(t, err.code, ck.code)
					testing.expect_value(t, err.offset, ck.off)
					break
				}
				if !more { break }
				if serr := cursor_skip(&c); serr.code != .None {
					testing.expect_value(t, serr.code, ck.code)
					testing.expect_value(t, serr.offset, ck.off)
					break
				}
			}
		}
	}

	// Skip and read_raw agree on every truncation of a small document.
	full := `{"a":[1,2,{"b":"x\ny","c":true}],"d":-1.5e3,"e":"café","f":null}`
	for k in 0 ..< len(full) {
		src := full[:k]
		cs := cursor_init_string(src)
		cr := cursor_init_string(src)
		se := cursor_skip(&cs)
		_, re := cursor_read_raw(&cr)
		testing.expect_value(t, se.code, re.code)
		testing.expect_value(t, se.offset, re.offset)
		testing.expect_value(t, cs.pos, cr.pos)
	}
}
