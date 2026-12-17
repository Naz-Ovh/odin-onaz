package dbus

import "core:testing"

@(test)
test_primitive_round_trips :: proc(t: ^testing.T) {
	w := writer_make(context.temp_allocator)
	w_u8(&w, 0xab)
	w_i16(&w, -1234)
	w_u16(&w, 60000)
	w_bool(&w, true)
	w_i32(&w, -77)
	w_u32(&w, 4000000000)
	w_i64(&w, -1234567890123)
	w_u64(&w, 18446744073709551615)
	w_f64(&w, 2.5)
	w_unix_fd(&w, 9)
	w_object_path(&w, "/org/example/Path")
	w_signature(&w, "a{sv}")
	bytes := writer_bytes(&w)
	r := reader_make(bytes)
	testing.expect_value(t, r_u8(&r), u8(0xab))
	testing.expect_value(t, r_i16(&r), i16(-1234))
	testing.expect_value(t, r_u16(&r), u16(60000))
	testing.expect(t, r_bool(&r))
	testing.expect_value(t, r_i32(&r), i32(-77))
	testing.expect_value(t, r_u32(&r), u32(4000000000))
	testing.expect_value(t, r_i64(&r), i64(-1234567890123))
	testing.expect_value(t, r_u64(&r), u64(18446744073709551615))
	testing.expect_value(t, r_f64(&r), 2.5)
	testing.expect_value(t, r_unix_fd(&r), u32(9))
	testing.expect_value(t, r_object_path(&r), "/org/example/Path")
	testing.expect_value(t, r_signature(&r), "a{sv}")
	testing.expect(t, r.ok && r.pos == len(bytes), "primitives fully read")
}

@(test)
test_alignment_edges :: proc(t: ^testing.T) {
	// u8 then i64: seven pad bytes, value at offset 8.
	w := writer_make(context.temp_allocator)
	w_u8(&w, 1)
	before := len(w.buf)
	w_i64(&w, -2)
	bytes := writer_bytes(&w)
	testing.expect_value(t, before, 1)
	testing.expect_value(t, int(bytes[8]), 0xfe)
	for i in 1 ..< 8 {
		testing.expect_value(t, bytes[i], u8(0))
	}
	// u8 then u16 (one pad), u16 then struct (six pads).
	w2 := writer_make(context.temp_allocator)
	w_u8(&w2, 7)
	w_u16(&w2, 0x1234)
	w_struct(&w2, proc(w_: ^Writer) { w_i32(w_, 5) })
	r := reader_make(writer_bytes(&w2))
	testing.expect_value(t, r_u8(&r), u8(7))
	testing.expect_value(t, r_u16(&r), u16(0x1234))
	testing.expect(t, r_align(&r, 8))
	testing.expect_value(t, r_i32(&r), i32(5))
	testing.expect(t, r.ok)
}

variant_of :: proc(sig: string, inner: Value) -> Value {
	boxed := new(Value, context.temp_allocator)
	boxed^ = inner
	return Variant_Value{sig = sig, val = boxed}
}

array_of :: proc(items: ..Value) -> Value {
	out := make([dynamic]Value, context.temp_allocator)
	for item in items {
		append(&out, item)
	}
	return out[:]
}

struct_of :: proc(items: ..Value) -> Value {
	out := make([dynamic]Value, context.temp_allocator)
	for item in items {
		append(&out, item)
	}
	return Struct_Value{fields = out[:]}
}

value_eq :: proc(a, b: Value) -> bool {
	switch av in a {
	case u8:
		bv, ok := b.(u8)
		return ok && av == bv
	case bool:
		bv, ok := b.(bool)
		return ok && av == bv
	case i16:
		bv, ok := b.(i16)
		return ok && av == bv
	case u16:
		bv, ok := b.(u16)
		return ok && av == bv
	case i32:
		bv, ok := b.(i32)
		return ok && av == bv
	case u32:
		bv, ok := b.(u32)
		return ok && av == bv
	case i64:
		bv, ok := b.(i64)
		return ok && av == bv
	case u64:
		bv, ok := b.(u64)
		return ok && av == bv
	case f64:
		bv, ok := b.(f64)
		return ok && av == bv
	case string:
		bv, ok := b.(string)
		return ok && av == bv
	case []Value:
		bv, ok := b.([]Value)
		if !ok || len(av) != len(bv) { return false }
		for item, i in av {
			if !value_eq(item, bv[i]) { return false }
		}
		return true
	case []Dict_Entry:
		bv, ok := b.([]Dict_Entry)
		if !ok || len(av) != len(bv) { return false }
		for entry, i in av {
			if !value_eq(entry.key, bv[i].key) || !value_eq(entry.val, bv[i].val) { return false }
		}
		return true
	case Struct_Value:
		bv, ok := b.(Struct_Value)
		if !ok || len(av.fields) != len(bv.fields) { return false }
		for field, i in av.fields {
			if !value_eq(field, bv.fields[i]) { return false }
		}
		return true
	case Variant_Value:
		bv, ok := b.(Variant_Value)
		if !ok || av.sig != bv.sig || av.val == nil || bv.val == nil { return false }
		return value_eq(av.val^, bv.val^)
	}
	return false
}

round_trip :: proc(t: ^testing.T, sig: string, want: Value) -> Value {
	w := writer_make(context.temp_allocator)
	wok := write_value(&w, sig, want)
	testing.expect(t, wok, "write ok")
	r := reader_make(writer_bytes(&w))
	got, rok := read_value(&r, sig)
	testing.expect(t, rok && r.ok, "read ok")
	if rok {
		testing.expect(t, value_eq(got, want), "round trip equal")
	}
	return got
}

@(test)
test_value_round_trips :: proc(t: ^testing.T) {
	round_trip(t, "y", u8(200))
	round_trip(t, "b", true)
	round_trip(t, "n", i16(-999))
	round_trip(t, "q", u16(65535))
	round_trip(t, "i", i32(-3))
	round_trip(t, "u", u32(7))
	round_trip(t, "x", i64(99))
	round_trip(t, "t", u64(123456789))
	round_trip(t, "d", f64(-0.25))
	round_trip(t, "h", u32(4))
	round_trip(t, "s", "héllo")
	round_trip(t, "o", "/a/b")
	round_trip(t, "g", "a{sv}")
	round_trip(t, "v", variant_of("u", u32(3)))
	round_trip(t, "v", variant_of("v", variant_of("s", "deep")))
	round_trip(t, "as", array_of("one", "two"))
	round_trip(t, "ay", array_of(u8(1), u8(2), u8(3)))
	round_trip(t, "ax", array_of(i64(1), i64(-2)))
	round_trip(t, "aav", array_of(array_of(variant_of("b", true))))
	round_trip(t, "(is)", struct_of(i32(1), "x"))
	round_trip(t, "((ii)(sb))", struct_of(struct_of(i32(1), i32(2)), struct_of("k", false)))
	round_trip(t, "as", array_of())
}

@(test)
test_dict_of_variant_round_trip :: proc(t: ^testing.T) {
	entries := make([dynamic]Dict_Entry, context.temp_allocator)
	append(&entries, Dict_Entry{key = "count", val = variant_of("u", u32(3))})
	append(&entries, Dict_Entry{key = "pair", val = variant_of("(is)", struct_of(i32(9), "nine"))})
	append(&entries, Dict_Entry{key = "list", val = variant_of("ai", array_of(i32(1), i32(2)))})
	want: Value = entries[:]
	got := round_trip(t, "a{sv}", want)
	decoded, is_dict := got.([]Dict_Entry)
	testing.expect(t, is_dict && len(decoded) == 3, "dict decoded")
	if is_dict && len(decoded) == 3 {
		testing.expect_value(t, decoded[0].key.(string), "count")
		testing.expect_value(t, decoded[0].val.(Variant_Value).val^.(u32), u32(3))
	}
	// Struct holding a dict of variants and an array of variants.
	menu_entries := make([dynamic]Dict_Entry, context.temp_allocator)
	append(&menu_entries, Dict_Entry{key = "label", val = variant_of("s", "Settings")})
	menu := struct_of(i32(9), Value(menu_entries[:]), array_of(variant_of("y", u8(1))))
	round_trip(t, "(ia{sv}av)", menu)
	// Dict with non-string keys.
	by_int := make([dynamic]Dict_Entry, context.temp_allocator)
	append(&by_int, Dict_Entry{key = i32(5), val = "five"})
	round_trip(t, "a{is}", Value(by_int[:]))
}

@(test)
test_signature_validation :: proc(t: ^testing.T) {
	valid := [8]string{"", "y", "a{sv}", "(isav)", "aa{sa(iiay)}", "v", "aai", "(a{sv}v)"}
	for sig in valid {
		testing.expect(t, valid_signature(sig), sig)
	}
	invalid := [13]string{"a", "(", "()", "{sv}", "a{vv}", "a{(i)s}", "(i", "a}", "z", "a{{sv}v}", "(i))", ")i(", "a{sa}"}
	for sig in invalid {
		testing.expect(t, !valid_signature(sig), sig)
	}
	deep := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 40 { append(&deep, '(') }
	append(&deep, 'i')
	for _ in 0 ..< 40 { append(&deep, ')') }
	testing.expect(t, !valid_signature(string(deep[:])), "40-deep struct rejected")
	long_sig := make([]u8, 256, context.temp_allocator)
	for &c in long_sig { c = 'y' }
	testing.expect(t, !valid_signature(string(long_sig)), "256-byte signature rejected")
	testing.expect(t, valid_complete_type("a{sv}"))
	testing.expect(t, !valid_complete_type("is"))
	testing.expect(t, !valid_complete_type(""))
}

@(test)
test_malformed_reads_rejected :: proc(t: ^testing.T) {
	// Truncated i64.
	r := reader_make([]u8{1, 2, 3, 4})
	_, ok := read_value(&r, "x")
	testing.expect(t, !ok && !r.ok, "truncated i64 rejected")
	// String terminator must be NUL.
	bad_term := []u8{3, 0, 0, 0, 'a', 'b', 'c', 'X'}
	r2 := reader_make(bad_term)
	_ = r_string(&r2)
	testing.expect(t, !r2.ok, "non-NUL string terminator rejected")
	// Array byte length beyond the buffer.
	w := writer_make(context.temp_allocator)
	w_u32(&w, 1 << 20)
	append(&w.buf, ..[]u8{1, 2, 3})
	r3 := reader_make(writer_bytes(&w))
	_, aok := r_array_end(&r3, 1)
	testing.expect(t, !aok, "oversized array rejected")
	// 40-deep nested variants exceed the depth bound.
	deep := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 40 { append(&deep, 1, 'v', 0) }
	append(&deep, 1, 'y', 0, 0x42)
	r4 := reader_make(deep[:])
	_, vok := read_value(&r4, "v", context.allocator)
	testing.expect(t, !vok, "deep variant rejected")
	// Truncated dict value rejects and frees partials (allocator-tracked).
	entries := make([dynamic]Dict_Entry, context.temp_allocator)
	append(&entries, Dict_Entry{key = "k", val = variant_of("u", u32(1))})
	w6 := writer_make(context.temp_allocator)
	testing.expect(t, write_value(&w6, "a{sv}", Value(entries[:])))
	full := writer_bytes(&w6)
	r6 := reader_make(full[:len(full) - 1])
	_, dok := read_value(&r6, "a{sv}", context.allocator)
	testing.expect(t, !dok, "truncated dict rejected")
}

@(test)
test_decode_oversized_rejected :: proc(t: ^testing.T) {
	mk_hdr :: proc(body_len, fields_len: u32, msg_type: u8) -> [16]u8 {
		h: [16]u8
		h[0] = 'l'
		h[1] = msg_type
		h[3] = 1
		h[4] = u8(body_len); h[5] = u8(body_len >> 8); h[6] = u8(body_len >> 16); h[7] = u8(body_len >> 24)
		h[8] = 1
		h[12] = u8(fields_len); h[13] = u8(fields_len >> 8); h[14] = u8(fields_len >> 16); h[15] = u8(fields_len >> 24)
		return h
	}
	h1 := mk_hdr(5 * 1024 * 1024, 0, 1)
	_, _, st1 := decode_message(h1[:])
	testing.expect_value(t, st1, Decode_Status.Invalid)
	h2 := mk_hdr(0, 70000, 1)
	_, _, st2 := decode_message(h2[:])
	testing.expect_value(t, st2, Decode_Status.Invalid)
	h3 := mk_hdr(0, 0, 9)
	_, _, st3 := decode_message(h3[:])
	testing.expect_value(t, st3, Decode_Status.Invalid)
	bad_ver := mk_hdr(0, 0, 1)
	bad_ver[3] = 2
	_, _, st4 := decode_message(bad_ver[:])
	testing.expect_value(t, st4, Decode_Status.Invalid)
}

@(test)
test_write_value_mismatch_rejected :: proc(t: ^testing.T) {
	w := writer_make(context.temp_allocator)
	testing.expect(t, !write_value(&w, "i", Value("text")), "string for i rejected")
	testing.expect(t, !write_value(&w, "a{sv}", array_of()), "array for dict rejected")
	st := struct_of(i32(1))
	testing.expect(t, !write_value(&w, "(is)", st), "short struct rejected")
	testing.expect(t, !write_value(&w, "a{", u32(1)), "bad signature rejected")
	testing.expect(t, !write_value(&w, "v", variant_of("zz", u32(1))), "bad variant sig rejected")
}

@(test)
test_value_clone_and_free :: proc(t: ^testing.T) {
	w := writer_make(context.temp_allocator)
	entries := make([dynamic]Dict_Entry, context.temp_allocator)
	append(&entries, Dict_Entry{key = "k", val = variant_of("ai", array_of(i32(4), i32(5)))})
	testing.expect(t, write_value(&w, "a{sv}", Value(entries[:])))
	r := reader_make(writer_bytes(&w))
	src, ok := read_value(&r, "a{sv}", context.allocator)
	testing.expect(t, ok, "read for clone")
	cloned := value_clone(src, context.allocator)
	testing.expect(t, value_eq(src, cloned), "clone equals source")
	value_free(src, context.allocator)
	value_free(cloned, context.allocator)
	testing.expect_value(t, value_kind(Value(u32(1))), "u")
	testing.expect_value(t, value_kind(Value("s")), "s")
}
