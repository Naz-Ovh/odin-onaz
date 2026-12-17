package bencode

import "core:testing"

decode_ok :: proc(t: ^testing.T, input: string) -> Value {
	v, err := decode(transmute([]u8)input)
	if !testing.expect(t, err.kind == .None, "decode failed") {
		return nil
	}
	return v
}

expect_decode_error :: proc(t: ^testing.T, input: string, kind: Error_Kind, offset: int) {
	v, err := decode(transmute([]u8)input)
	if !testing.expect(t, err.kind == kind, "wrong error kind") {
		if err.kind == .None {
			value_destroy(v)
		}
		return
	}
	testing.expect_value(t, err.offset, offset)
}

expect_encode :: proc(t: ^testing.T, v: Value, want: string) {
	out, err := encode(v)
	if !testing.expect(t, err.kind == .None, "encode failed") {
		return
	}
	defer if len(out) > 0 {
		delete(out)
	}
	testing.expect_value(t, transmute(string)out, want)
}

@(test)
test_integers :: proc(t: ^testing.T) {
	cases := [][2]any {
		{i64(42), "i42e"},
		{i64(-7), "i-7e"},
		{i64(0), "i0e"},
		{max(i64), "i9223372036854775807e"},
		{min(i64), "i-9223372036854775808e"},
	}
	for c in cases {
		v := decode_ok(t, c[1].(string))
		got, ok := value_as_int(v)
		testing.expect(t, ok && got == c[0].(i64), "wrong int")
		value_destroy(v)
	}
}

@(test)
test_integer_errors :: proc(t: ^testing.T) {
	expect_decode_error(t, "i03e", .Leading_Zero, 1)
	expect_decode_error(t, "i-0e", .Negative_Zero, 1)
	expect_decode_error(t, "i-03e", .Leading_Zero, 2)
	expect_decode_error(t, "ie", .Bad_Integer, 1)
	expect_decode_error(t, "i-e", .Bad_Integer, 2)
	expect_decode_error(t, "i1x2e", .Bad_Integer, 2)
	expect_decode_error(t, "i12", .Unexpected_End, 3)
	expect_decode_error(t, "i9223372036854775808e", .Integer_Overflow, 1)
	expect_decode_error(t, "i-9223372036854775809e", .Integer_Overflow, 2)
	expect_decode_error(t, "i99999999999999999999999999999999999999999999999999e", .Integer_Overflow, 1)
}

@(test)
test_byte_strings :: proc(t: ^testing.T) {
	v := decode_ok(t, "4:spam")
	bs, ok := value_as_bytes(v)
	testing.expect(t, ok && transmute(string)bs == "spam", "wrong bytes")
	value_destroy(v)
	v2 := decode_ok(t, "0:")
	bs2, ok2 := value_as_bytes(v2)
	testing.expect(t, ok2 && len(bs2) == 0, "wrong empty bytes")
	value_destroy(v2)
	expect_decode_error(t, "03:abc", .Leading_Zero, 0)
	expect_decode_error(t, "4:abc", .Unexpected_End, 5)
	expect_decode_error(t, "4", .Unexpected_End, 1)
	expect_decode_error(t, "4x:abcd", .Invalid_Byte, 1)
	expect_decode_error(t, "99999999999999999999999999:a", .Length_Overflow, 0)
	_, err := decode(transmute([]u8)string("18446744073709551615:a"))
	testing.expect_value(t, err.kind, Error_Kind.Unexpected_End)
}

@(test)
test_structure_errors :: proc(t: ^testing.T) {
	expect_decode_error(t, "", .Unexpected_End, 0)
	expect_decode_error(t, "x", .Invalid_Byte, 0)
	expect_decode_error(t, "i1ei2e", .Trailing_Data, 3)
	expect_decode_error(t, "l", .Unexpected_End, 1)
	expect_decode_error(t, "li1e", .Unexpected_End, 4)
	expect_decode_error(t, "di1ei2ee", .Non_String_Key, 1)
	expect_decode_error(t, "d1:a1:b1:a1:ce", .Duplicate_Key, 0)
	expect_decode_error(t, "d1:b1:b1:a1:c1:b1:de", .Duplicate_Key, 0)
}

@(test)
test_lists_and_raw_spans :: proc(t: ^testing.T) {
	input := "d1:ad1:xi1ee1:bl1:ai2eee"
	v := decode_ok(t, input)
	defer value_destroy(v)
	root, ok := value_as_dict(v)
	testing.expect(t, ok, "not a dict")
	testing.expect_value(t, transmute(string)root.raw, input)
	inner, iok := dict_get_dict(&root, "a")
	testing.expect(t, iok, "missing a")
	testing.expect_value(t, transmute(string)inner.raw, "d1:xi1ee")
	xi, xok := dict_get_int(&inner, "x")
	testing.expect(t, xok && xi == 1, "wrong x")
	list, lok := dict_get_list(&root, "b")
	testing.expect(t, lok, "missing b")
	testing.expect_value(t, transmute(string)list.raw, "l1:ai2ee")
	testing.expect_value(t, len(list.items), 2)
	s0, sok := value_as_bytes(list.items[0])
	testing.expect(t, sok && transmute(string)s0 == "a", "wrong item 0")
	i1, iok2 := value_as_int(list.items[1])
	testing.expect(t, iok2 && i1 == 2, "wrong item 1")
}

@(test)
test_getters :: proc(t: ^testing.T) {
	v := decode_ok(t, "d1:bi5e1:s3:abc1:u2:\xff\xfee")
	defer value_destroy(v)
	d, ok := value_as_dict(v)
	testing.expect(t, ok, "not a dict")
	bi, bok := dict_get_int(&d, "b")
	testing.expect(t, bok && bi == 5, "wrong b")
	sb, sbok := dict_get_bytes(&d, "s")
	testing.expect(t, sbok && transmute(string)sb == "abc", "wrong s")
	ub, uok := dict_get_bytes(&d, "u")
	testing.expect(t, uok && len(ub) == 2 && ub[0] == 0xff && ub[1] == 0xfe, "wrong u")
	testing.expect(t, dict_get(&d, "zz") == nil, "zz present")
	_, lok := dict_get_list(&d, "s")
	testing.expect(t, !lok, "s is a list")
	_, dok := dict_get_dict(&d, "s")
	testing.expect(t, !dok, "s is a dict")
	_, aok := value_as_bytes(v)
	testing.expect(t, !aok, "dict as bytes")
}

@(test)
test_unsorted_dict_accepted_in_input_order :: proc(t: ^testing.T) {
	v := decode_ok(t, "d1:bi1e1:ai2ee")
	defer value_destroy(v)
	d, ok := value_as_dict(v)
	testing.expect(t, ok, "not a dict")
	testing.expect_value(t, transmute(string)d.entries[0].key, "b")
	testing.expect_value(t, transmute(string)d.entries[1].key, "a")
}

@(test)
test_decode_prefix_reports_consumed :: proc(t: ^testing.T) {
	input := "d8:msg_typei1e5:piecei0eeDATA"
	v, used, err := decode_prefix(transmute([]u8)input)
	testing.expect(t, err.kind == .None, "decode_prefix failed")
	testing.expect_value(t, input[used:], "DATA")
	_, is_dict := value_as_dict(v)
	testing.expect(t, is_dict, "not a dict")
	value_destroy(v)
	_, terr := decode(transmute([]u8)input)
	testing.expect_value(t, terr.kind, Error_Kind.Trailing_Data)
}

nested_input :: proc(depth: int, alloc_ok: bool) -> []u8 {
	out := make([]u8, depth * 2)
	for i in 0 ..< depth {
		out[i] = 'l'
		out[depth + i] = 'e'
	}
	_ = alloc_ok
	return out
}

@(test)
test_depth_limit :: proc(t: ^testing.T) {
	ok_input := nested_input(MAX_DEPTH, true)
	defer delete(ok_input)
	v, err := decode(ok_input)
	testing.expect(t, err.kind == .None, "max depth rejected")
	if err.kind == .None {
		value_destroy(v)
	}
	deep := nested_input(MAX_DEPTH + 1, true)
	defer delete(deep)
	_, derr := decode(deep)
	testing.expect_value(t, derr.kind, Error_Kind.Too_Deep)
	testing.expect_value(t, derr.offset, MAX_DEPTH)
	bomb := make([]u8, 100_000)
	defer delete(bomb)
	for i in 0 ..< len(bomb) {
		bomb[i] = 'l'
	}
	_, berr := decode(bomb)
	testing.expect_value(t, berr.kind, Error_Kind.Too_Deep)
	dicts := make([dynamic]u8, context.allocator)
	for _ in 0 ..< 100 {
		_ = dyn_push_string(&dicts, "d1:a")
	}
	defer delete(dicts)
	_, derr2 := decode(dicts[:])
	testing.expect_value(t, derr2.kind, Error_Kind.Too_Deep)
}

@(test)
test_encode_roundtrip_and_sorting :: proc(t: ^testing.T) {
	v := decode_ok(t, "d1:bl1:xi-3ee1:ad1:ci1eee")
	defer value_destroy(v)
	expect_encode(t, v, "d1:ad1:ci1ee1:bl1:xi-3eee")
	out, err := encode(v)
	testing.expect(t, err.kind == .None, "encode failed")
	if err.kind != .None {
		return
	}
	defer if len(out) > 0 {
		delete(out)
	}
	v2, err2 := decode(out)
	testing.expect(t, err2.kind == .None, "re-decode failed")
	if err2.kind == .None {
		defer value_destroy(v2)
		expect_encode(t, v2, transmute(string)out)
	}
}

@(test)
test_encode_scalars :: proc(t: ^testing.T) {
	buf := make([dynamic]u8, context.allocator)
	defer delete(buf)
	testing.expect(t, encode_int(&buf, min(i64)) == Error{}, "int min")
	testing.expect(t, encode_int(&buf, 0) == Error{}, "int 0")
	testing.expect(t, encode_bytes(&buf, transmute([]u8)string("hi")) == Error{}, "bytes")
	testing.expect_value(t, transmute(string)buf[:], "i-9223372036854775808ei0e2:hi")
	expect_encode(t, Value(i64(-5)), "i-5e")
	expect_encode(t, Value(transmute([]u8)string("")), "0:")
}

@(test)
test_find_raw_dict_value :: proc(t: ^testing.T) {
	data := transmute([]u8)string("d1:zi9e4:infod1:bi2e1:ai1eee")
	raw, ok := find_raw_dict_value(data, "info")
	testing.expect(t, ok, "info span missing")
	testing.expect_value(t, transmute(string)raw, "d1:bi2e1:ai1ee")
	raw2, ok2 := find_raw_dict_value(data, "z")
	testing.expect(t, ok2 && transmute(string)raw2 == "i9e", "scalar span wrong")
	_, ok3 := find_raw_dict_value(data, "nope")
	testing.expect(t, !ok3, "phantom key")
	_, ok4 := find_raw_dict_value(transmute([]u8)string("i1e"), "info")
	testing.expect(t, !ok4, "non-dict matched")
	// The raw span hashes the original bytes, unlike a sorted re-encode.
	v := decode_ok(t, transmute(string)data)
	defer value_destroy(v)
	d, dok := value_as_dict(v)
	testing.expect(t, dok, "not a dict")
	info, iok := dict_get_dict(&d, "info")
	testing.expect(t, iok && transmute(string)info.raw == transmute(string)raw, "raw mismatch")
}

@(test)
test_empty_containers :: proc(t: ^testing.T) {
	v := decode_ok(t, "le")
	defer value_destroy(v)
	l, ok := value_as_list(v)
	testing.expect(t, ok && len(l.items) == 0, "empty list wrong")
	expect_encode(t, v, "le")
	v2 := decode_ok(t, "de")
	defer value_destroy(v2)
	d, dok := value_as_dict(v2)
	testing.expect(t, dok && len(d.entries) == 0, "empty dict wrong")
	expect_encode(t, v2, "de")
}

@(test)
test_encode_depth_cap :: proc(t: ^testing.T) {
	v: Value = i64(1)
	for _ in 0 ..< 100 {
		inner := make([]Value, 1, context.allocator)
		inner[0] = v
		v = List{items = inner}
	}
	defer value_destroy(v, context.allocator)
	_, err := encode(v, context.allocator)
	testing.expect(t, err.kind == .Too_Deep, "over-deep constructed value must fail encode")
}