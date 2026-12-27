// Exact schema text for every target kind.
package schema_export

import "core:testing"
import v "onaz:valo"

@(test)
test_string_and_bool :: proc(t: ^testing.T) {
	s: string
	b: bool
	expect_schema(t, {v.field("s", &s)}, `{"type":"object","properties":{"s":{"type":"string"}}}`)
	expect_schema(t, {v.field("b", &b)}, `{"type":"object","properties":{"b":{"type":"boolean"}}}`)
}

@(test)
test_write_schema_appends_and_repeats_the_same_bytes :: proc(t: ^testing.T) {
	a, b: string
	fields := []v.Field{v.field("b", &b, .Required, .Email), v.field("a", &a, v.min(1))}
	dst: [dynamic]u8
	defer delete(dst)
	append(&dst, "XY")
	testing.expect_value(t, write_schema(&dst, fields), Error.None)
	first_len := len(dst)
	testing.expect_value(t, write_schema(&dst, fields), Error.None)
	text := string(dst[:])
	testing.expect_value(t, text[:2], "XY")
	testing.expect_value(t, len(dst), 2 + 2 * (first_len - 2))
	// Same rules, same bytes; fields stay in the order they were given.
	testing.expect_value(t, text[2:first_len], text[first_len:])
	testing.expect(t, text[2:first_len] != "")
	testing.expect_value(
		t,
		text[2:first_len],
		`{"type":"object","properties":{"b":{"type":"string","format":"email","minLength":1},"a":{"type":"string","minLength":1}},"required":["b"]}`,
	)
}

@(test)
test_empty_object :: proc(t: ^testing.T) {
	expect_schema(t, {}, `{"type":"object","properties":{}}`)
	expect_schema(t, {}, `{"type":"object","properties":{},"additionalProperties":false}`, Options{strict = true})
}

@(test)
test_signed_integer_widths :: proc(t: ^testing.T) {
	a: i8
	b: i16
	c: i32
	d: i64
	e: int
	expect_schema(t, {v.field("a", &a)}, `{"type":"object","properties":{"a":{"type":"integer","minimum":-128,"maximum":127}}}`)
	expect_schema(t, {v.field("b", &b)}, `{"type":"object","properties":{"b":{"type":"integer","minimum":-32768,"maximum":32767}}}`)
	expect_schema(
		t,
		{v.field("c", &c)},
		`{"type":"object","properties":{"c":{"type":"integer","minimum":-2147483648,"maximum":2147483647}}}`,
	)
	i64_text := `{"type":"object","properties":{"d":{"type":"integer","format":"int64",` +
		`"minimum":-9223372036854775808,"maximum":9223372036854775807}}}`
	expect_schema(t, {v.field("d", &d)}, i64_text)
	when size_of(int) == 8 {
		expect_schema(t, {v.field("d", &e)}, i64_text)
	}
}

@(test)
test_unsigned_integer_widths :: proc(t: ^testing.T) {
	a: u8
	b: u16
	c: u32
	d: u64
	e: uint
	expect_schema(t, {v.field("a", &a)}, `{"type":"object","properties":{"a":{"type":"integer","minimum":0,"maximum":255}}}`)
	expect_schema(t, {v.field("b", &b)}, `{"type":"object","properties":{"b":{"type":"integer","minimum":0,"maximum":65535}}}`)
	expect_schema(t, {v.field("c", &c)}, `{"type":"object","properties":{"c":{"type":"integer","minimum":0,"maximum":4294967295}}}`)
	u64_text := `{"type":"object","properties":{"d":{"type":"integer","format":"uint64",` +
		`"minimum":0,"maximum":18446744073709551615}}}`
	expect_schema(t, {v.field("d", &d)}, u64_text)
	when size_of(uint) == 8 {
		expect_schema(t, {v.field("d", &e)}, u64_text)
	}
}

@(test)
test_float_kinds :: proc(t: ^testing.T) {
	a: f32
	b: f64
	expect_schema(t, {v.field("a", &a)}, `{"type":"object","properties":{"a":{"type":"number"}}}`)
	expect_schema(t, {v.field("b", &b)}, `{"type":"object","properties":{"b":{"type":"number"}}}`)
}

@(test)
test_slice_and_dynamic_arrays :: proc(t: ^testing.T) {
	s: []string
	b: [dynamic]bool
	i: []i8
	u: [dynamic]u16
	f: []f32
	expect_schema(t, {v.field("s", &s)}, `{"type":"object","properties":{"s":{"type":"array","items":{"type":"string"}}}}`)
	expect_schema(t, {v.field("b", &b)}, `{"type":"object","properties":{"b":{"type":"array","items":{"type":"boolean"}}}}`)
	expect_schema(
		t,
		{v.field("i", &i)},
		`{"type":"object","properties":{"i":{"type":"array","items":{"type":"integer","minimum":-128,"maximum":127}}}}`,
	)
	expect_schema(
		t,
		{v.field("u", &u)},
		`{"type":"object","properties":{"u":{"type":"array","items":{"type":"integer","minimum":0,"maximum":65535}}}}`,
	)
	expect_schema(t, {v.field("f", &f)}, `{"type":"object","properties":{"f":{"type":"array","items":{"type":"number"}}}}`)
}

@(test)
test_fixed_arrays_have_exact_counts :: proc(t: ^testing.T) {
	s: [2]string
	b: [1]bool
	i: [3]i64
	u: [4]u8
	f: [5]f64
	expect_schema(
		t,
		{v.field("s", &s)},
		`{"type":"object","properties":{"s":{"type":"array","minItems":2,"maxItems":2,"items":{"type":"string"}}}}`,
	)
	expect_schema(
		t,
		{v.field("b", &b)},
		`{"type":"object","properties":{"b":{"type":"array","minItems":1,"maxItems":1,"items":{"type":"boolean"}}}}`,
	)
	i_text := `{"type":"object","properties":{"i":{"type":"array","minItems":3,"maxItems":3,"items":` +
		`{"type":"integer","format":"int64","minimum":-9223372036854775808,"maximum":9223372036854775807}}}}`
	expect_schema(t, {v.field("i", &i)}, i_text)
	expect_schema(
		t,
		{v.field("u", &u)},
		`{"type":"object","properties":{"u":{"type":"array","minItems":4,"maxItems":4,"items":{"type":"integer","minimum":0,"maximum":255}}}}`,
	)
	expect_schema(
		t,
		{v.field("f", &f)},
		`{"type":"object","properties":{"f":{"type":"array","minItems":5,"maxItems":5,"items":{"type":"number"}}}}`,
	)
}

@(test)
test_fixed_array_with_exact_len_step_that_disagrees :: proc(t: ^testing.T) {
	s: [2]string
	// The count must be 2 and 3 at once: the limits contradict, so nothing passes.
	expect_schema(
		t,
		{v.field("s", &s, v.exact_len(3))},
		`{"type":"object","properties":{"s":{"type":"array","minItems":3,"maxItems":2,"items":{"type":"string"}}}}`,
	)
}

@(test)
test_targetless_array_rules :: proc(t: ^testing.T) {
	i_text := `{"type":"object","properties":{"i":{"type":"array","items":` +
		`{"type":"integer","format":"int64","minimum":-9223372036854775808,"maximum":9223372036854775807}}}}`
	u_text := `{"type":"object","properties":{"u":{"type":"array","items":` +
		`{"type":"integer","format":"uint64","minimum":0,"maximum":18446744073709551615}}}}`
	expect_schema(t, {v.array_str("s")}, `{"type":"object","properties":{"s":{"type":"array","items":{"type":"string"}}}}`)
	expect_schema(t, {v.array_i64("i")}, i_text)
	expect_schema(t, {v.array_u64("u")}, u_text)
	expect_schema(t, {v.array_f64("f")}, `{"type":"object","properties":{"f":{"type":"array","items":{"type":"number"}}}}`)
	expect_schema(t, {v.array_bool("b")}, `{"type":"object","properties":{"b":{"type":"array","items":{"type":"boolean"}}}}`)
}

@(test)
test_targetless_scalar_rules :: proc(t: ^testing.T) {
	expect_schema(t, {v.str("s")}, `{"type":"object","properties":{"s":{"type":"string"}}}`)
	expect_schema(t, {v.bool_rule("b")}, `{"type":"object","properties":{"b":{"type":"boolean"}}}`)
	expect_schema(t, {v.i8_rule("a")}, `{"type":"object","properties":{"a":{"type":"integer","minimum":-128,"maximum":127}}}`)
	expect_schema(t, {v.u16_rule("a")}, `{"type":"object","properties":{"a":{"type":"integer","minimum":0,"maximum":65535}}}`)
	expect_schema(t, {v.f32_rule("a")}, `{"type":"object","properties":{"a":{"type":"number"}}}`)
}

@(test)
test_nested_object :: proc(t: ^testing.T) {
	expect_schema(
		t,
		{v.object("o", {v.str("a", .Required), v.bool_rule("b")}, .Required)},
		`{"type":"object","properties":{"o":{"type":"object","properties":{"a":{"type":"string","minLength":1},"b":{"type":"boolean"}},"required":["a"]}},"required":["o"]}`,
	)
}

Item :: struct {
	name: string,
	qty:  int,
	next: []Item,
}

bind_item :: proc(item: ^Item, buf: []v.Field) -> []v.Field {
	buf[0] = v.field("name", &item.name, .Required)
	buf[1] = v.field("qty", &item.qty, v.range(1, 9))
	return buf[:2]
}

@(test)
test_array_of_slice_and_dynamic :: proc(t: ^testing.T) {
	items: []Item
	more: [dynamic]Item
	want_item :: `{"type":"object","properties":{"name":{"type":"string","minLength":1},` +
		`"qty":{"type":"integer","format":"int64","minimum":1,"maximum":9}},"required":["name"]}`
	expect_schema(
		t,
		{v.array_of("items", &items, bind_item)},
		`{"type":"object","properties":{"items":{"type":"array","items":` + want_item + `}}}`,
	)
	expect_schema(
		t,
		{v.array_of("more", &more, bind_item, .Non_Empty)},
		`{"type":"object","properties":{"more":{"type":"array","minItems":1,"items":` + want_item + `}}}`,
	)
}

@(test)
test_every_target_kind_has_a_result :: proc(t: ^testing.T) {
	// A field of every kind, with a rule type that fits and one that does not.
	for kind in v.Target_Kind {
		text, err := schema({sample_field(kind)})
		testing.expect_value(t, err, Error.None)
		expect_parses(t, text)
		delete(text)
		mismatch := v.Field{name = "x", kind = kind, spec = v.Bool_Spec{}}
		if kind == .Bool {
			mismatch.spec = v.Str_Spec{}
		}
		text, err = schema({mismatch})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, text, `{"type":"object","properties":{"x":{}}}`)
		delete(text)
	}
}

// sample_field builds a field of the given kind with a rule type that fits it.
sample_field :: proc(kind: v.Target_Kind) -> v.Field {
	f := v.Field{name = "x", kind = kind}
	switch scalar_class(kind) {
	case .String:
		f.spec = v.Str_Spec{}
	case .Bool:
		f.spec = v.Bool_Spec{}
	case .Signed:
		f.spec = v.Int_Spec{}
	case .Unsigned:
		f.spec = v.Uint_Spec{}
	case .Float:
		f.spec = v.Float_Spec{}
	case .None:
		f.spec = sample_array_spec(kind)
	}
	return f
}

// sample_array_spec returns a rule type that fits an array, object or `array_of` kind.
sample_array_spec :: proc(kind: v.Target_Kind) -> v.Field_Spec {
	#partial switch kind {
	case .Object:
		return v.Object_Spec{}
	case .Array_Of_Slice, .Array_Of_Dyn:
		return v.Array_Of_Spec{}
	case .Array_Of_Pure:
		return v.Str_Array_Spec{}
	case .None:
		return v.Str_Spec{}
	}
	#partial switch scalar_class(array_elem_kind(kind)) {
	case .String:
		return v.Str_Array_Spec{}
	case .Bool:
		return v.Bool_Array_Spec{}
	case .Signed:
		return v.Int_Array_Spec{}
	case .Unsigned:
		return v.Uint_Array_Spec{}
	}
	return v.Float_Array_Spec{}
}

@(test)
test_array_elem_kind_follows_the_valo_layout :: proc(t: ^testing.T) {
	testing.expect_value(t, array_elem_kind(.Slice_String), v.Target_Kind.String)
	testing.expect_value(t, array_elem_kind(.Slice_F64), v.Target_Kind.F64)
	testing.expect_value(t, array_elem_kind(.Dyn_I16), v.Target_Kind.I16)
	testing.expect_value(t, array_elem_kind(.Dyn_Uint), v.Target_Kind.Uint)
	testing.expect_value(t, array_elem_kind(.Fixed_Bool), v.Target_Kind.Bool)
	testing.expect_value(t, array_elem_kind(.Fixed_F32), v.Target_Kind.F32)
	testing.expect_value(t, array_elem_kind(.Object), v.Target_Kind.None)
	testing.expect_value(t, array_elem_kind(.String), v.Target_Kind.None)
}
