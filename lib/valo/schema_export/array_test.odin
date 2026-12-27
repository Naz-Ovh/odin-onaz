// Exact schema text for array steps, element steps, nested objects and `array_of`.
package schema_export

import "core:mem"
import "core:testing"
import v "onaz:valo"

A_PRE :: `{"type":"object","properties":{"a":`
A_POST :: `}}`
A_REQ :: `},"required":["a"]}`

@(test)
test_array_presence_and_counts :: proc(t: ^testing.T) {
	a: []string
	s :: `"items":{"type":"string"}}`
	expect_schema(t, {v.field("a", &a, .Required)}, A_PRE + `{"type":"array","minItems":1,` + s + A_REQ)
	// The required message makes the key required, but valo does not count the items for it.
	expect_schema(t, {v.field("a", &a, v.required("need"))}, A_PRE + `{"type":"array",` + s + A_REQ)
	expect_schema(t, {v.field("a", &a, .Non_Empty)}, A_PRE + `{"type":"array","minItems":1,` + s + A_POST)
	expect_schema(t, {v.field("a", &a, .Unique)}, A_PRE + `{"type":"array","uniqueItems":true,` + s + A_POST)
	expect_schema(t, {v.field("a", &a, .Nullable)}, A_PRE + `{"type":["array","null"],` + s + A_POST)
	expect_schema(t, {v.field("a", &a, .Optional)}, A_PRE + `{"type":"array",` + s + A_POST)
	expect_schema(t, {v.field("a", &a, v.min(2))}, A_PRE + `{"type":"array","minItems":2,` + s + A_POST)
	expect_schema(t, {v.field("a", &a, v.max(5))}, A_PRE + `{"type":"array","maxItems":5,` + s + A_POST)
	expect_schema(t, {v.field("a", &a, v.range(1, 3))}, A_PRE + `{"type":"array","minItems":1,"maxItems":3,` + s + A_POST)
	expect_schema(t, {v.field("a", &a, v.exact_len(4))}, A_PRE + `{"type":"array","minItems":4,"maxItems":4,` + s + A_POST)
	expect_schema(
		t,
		{v.field("a", &a, v.min(1), v.min(3), v.min(2), v.max(9), v.max(7), v.max(8))},
		A_PRE + `{"type":"array","minItems":3,"maxItems":7,` + s + A_POST,
	)
	// No count is below zero.
	expect_schema(t, {v.field("a", &a, v.max(-1))}, A_PRE + `{"type":"array","minItems":1,"maxItems":0,` + s + A_POST)
	expect_schema(t, {v.field("a", &a, v.min(-4))}, A_PRE + `{"type":"array",` + s + A_POST)
}

@(test)
test_array_element_steps :: proc(t: ^testing.T) {
	strs: []string
	ints: []i8
	uints: [dynamic]u8
	floats: []f64
	bools: []bool
	expect_schema(
		t,
		{v.field("a", &strs, v.each_str(.Required))},
		A_PRE + `{"type":"array","items":{"type":"string","minLength":1}}` + A_POST,
	)
	expect_schema(
		t,
		{v.field("a", &ints, v.each_int(.Positive))},
		A_PRE + `{"type":"array","items":{"type":"integer","minimum":1,"maximum":127}}` + A_POST,
	)
	expect_schema(
		t,
		{v.field("a", &uints, v.each_uint(v.max(9)))},
		A_PRE + `{"type":"array","items":{"type":"integer","minimum":0,"maximum":9}}` + A_POST,
	)
	expect_schema(
		t,
		{v.field("a", &floats, v.each_float(.Positive))},
		A_PRE + `{"type":"array","items":{"type":"number","exclusiveMinimum":0}}` + A_POST,
	)
	expect_schema(
		t,
		{v.field("a", &bools, v.each_bool(.Must_Be_True))},
		A_PRE + `{"type":"array","items":{"type":"boolean","const":true}}` + A_POST,
	)
}

@(test)
test_array_elements_are_never_null_or_defaulted :: proc(t: ^testing.T) {
	strs: []string
	ints: []i64
	// valo refuses a null element whatever the element steps say.
	expect_schema(
		t,
		{v.field("a", &strs, v.each_str(.Nullable, .Required, v.default("x")))},
		A_PRE + `{"type":"array","items":{"type":"string","minLength":1}}` + A_POST,
	)
	expect_schema(
		t,
		{v.field("a", &ints, v.each_int(.Nullable, v.default_i64(3)))},
		A_PRE + `{"type":"array","items":{"type":"integer","format":"int64",` +
		`"minimum":-9223372036854775808,"maximum":9223372036854775807}}` + A_POST,
	)
}

@(test)
test_array_several_element_pipes_run_in_order :: proc(t: ^testing.T) {
	strs: []string
	expect_schema(
		t,
		{v.field("a", &strs, v.each_str(.Email), v.each_str(.Hex, v.min(1)))},
		A_PRE + `{"type":"array","items":{"type":"string","format":"email","minLength":1,"pattern":"^[0-9a-fA-F]+$"}}` + A_POST,
		Options{rune_len = true},
	)
	// A Trim in the first pipe changes what the second one sees.
	expect_schema(
		t,
		{v.field("a", &strs, v.each_str(.Trim), v.each_str(.Email))},
		A_PRE + `{"type":"array","items":{"type":"string"}}` + A_POST,
	)
}

@(test)
test_array_element_gaps_have_an_items_path :: proc(t: ^testing.T) {
	strs: []string
	expect_gaps(
		t,
		{v.field("tags", &strs, v.each_str(.Trim, .Email, .Lower))},
		{"tags[]", "tags[]", "tags[]"},
		{GAP_TRIM, GAP_AFTER_TRIM, GAP_CASE},
	)
}

@(test)
test_array_unique_on_scalars_is_written :: proc(t: ^testing.T) {
	floats: []f64
	expect_schema(
		t,
		{v.field("a", &floats, .Unique, v.each_float(.Positive))},
		A_PRE + `{"type":"array","uniqueItems":true,"items":{"type":"number","exclusiveMinimum":0}}` + A_POST,
	)
}

@(test)
test_array_of_steps_and_unique_gap :: proc(t: ^testing.T) {
	items: []Item
	item :: `{"type":"object","properties":{"name":{"type":"string","minLength":1},` +
		`"qty":{"type":"integer","format":"int64","minimum":1,"maximum":9}},"required":["name"]}`
	expect_schema(
		t,
		{v.array_of("a", &items, bind_item, .Required, v.range(1, 4))},
		A_PRE + `{"type":"array","minItems":1,"maxItems":4,"items":` + item + `}` + A_REQ,
	)
	expect_schema(
		t,
		{v.array_of("a", &items, bind_item, .Nullable)},
		A_PRE + `{"type":["array","null"],"items":` + item + `}` + A_POST,
	)
	// valo compares item memory, not JSON values, so the rule cannot be written.
	expect_schema(t, {v.array_of("a", &items, bind_item, .Unique)}, A_PRE + `{"type":"array","items":` + item + `}` + A_POST)
	expect_gaps(t, {v.array_of("a", &items, bind_item, .Unique)}, {"a"}, {GAP_UNIQUE_OBJECTS})
}

trim_item_bind :: proc(item: ^Item, buf: []v.Field) -> []v.Field {
	buf[0] = v.field("name", &item.name, .Trim, v.max(3))
	return buf[:1]
}

@(test)
test_array_of_gap_paths :: proc(t: ^testing.T) {
	items: []Item
	expect_gaps(
		t,
		{v.object("o", {v.array_of("items", &items, trim_item_bind)})},
		{"o.items[].name", "o.items[].name"},
		{GAP_TRIM, GAP_AFTER_TRIM_MAX},
	)
}

Aligned :: struct #align (64) {
	a: u8,
	b: [100]u8,
}

bind_aligned :: proc(item: ^Aligned, buf: []v.Field) -> []v.Field {
	good := uintptr(item) % 64 == 0 && item.a == 0 && item.b[99] == 0 && len(buf) >= ITEM_FIELDS
	buf[0] = v.str("good" if good else "bad")
	return buf[:1]
}

@(test)
test_array_of_item_is_zeroed_and_aligned :: proc(t: ^testing.T) {
	items: []Aligned
	expect_schema(
		t,
		{v.array_of("a", &items, bind_aligned)},
		A_PRE + `{"type":"array","items":{"type":"object","properties":{"good":{"type":"string"}}}}` + A_POST,
	)
}

@(test)
test_array_of_with_bad_layout_is_a_gap :: proc(t: ^testing.T) {
	items: []Item
	field := v.array_of("a", &items, bind_item)
	spec := field.spec.(v.Array_Of_Spec)
	spec.elem_align = 3
	field.spec = spec
	expect_schema(t, {field}, A_PRE + `{"type":"array","items":{}}` + A_POST)
	expect_gaps(t, {field}, {"a[]"}, {GAP_ITEM_LAYOUT})
	spec.elem_align = 8
	spec.bind_trampoline = nil
	field.spec = spec
	expect_schema(t, {field}, A_PRE + `{"type":"array","items":{}}` + A_POST)
}

@(test)
test_object_steps :: proc(t: ^testing.T) {
	kid := []v.Field{v.str("k")}
	expect_schema(
		t,
		{v.object("a", kid)},
		A_PRE + `{"type":"object","properties":{"k":{"type":"string"}}}` + A_POST,
	)
	expect_schema(
		t,
		{v.object("a", kid, .Nullable)},
		A_PRE + `{"type":["object","null"],"properties":{"k":{"type":"string"}}}` + A_POST,
	)
	expect_schema(
		t,
		{v.object("a", kid, .Required, .Strict)},
		A_PRE + `{"type":"object","properties":{"k":{"type":"string"}},"additionalProperties":false}` + A_REQ,
	)
	expect_schema(
		t,
		{v.object("a", kid, v.required("need"))},
		A_PRE + `{"type":"object","properties":{"k":{"type":"string"}}}` + A_REQ,
	)
	// Strict is only for that object, not for the ones inside it.
	inner := []v.Field{v.object("in", kid)}
	expect_schema(
		t,
		{v.object("a", inner, .Strict)},
		A_PRE + `{"type":"object","properties":{"in":{"type":"object","properties":{"k":{"type":"string"}}}},"additionalProperties":false}` + A_POST,
	)
}

@(test)
test_strict_option_closes_every_object :: proc(t: ^testing.T) {
	items: []Item
	strict := Options{strict = true}
	inner := []v.Field{v.str("k")}
	item :: `{"type":"object","properties":{"name":{"type":"string","minLength":1},` +
		`"qty":{"type":"integer","format":"int64","minimum":1,"maximum":9}},"required":["name"],"additionalProperties":false}`
	expect_schema(
		t,
		{v.object("a", inner), v.array_of("b", &items, bind_item)},
		`{"type":"object","properties":{"a":{"type":"object","properties":{"k":{"type":"string"}},"additionalProperties":false},` +
		`"b":{"type":"array","items":` + item + `}},"additionalProperties":false}`,
		strict,
	)
}

@(test)
test_object_gap_paths_and_names :: proc(t: ^testing.T) {
	expect_gaps(
		t,
		{v.object("outer", {v.object("inner", {v.str("s", .Trim)})})},
		{"outer.inner.s"},
		{GAP_TRIM},
	)
}

@(test)
test_duplicate_names_keep_the_first :: proc(t: ^testing.T) {
	expect_schema(
		t,
		{v.str("a", .Required), v.bool_rule("a"), v.str("b")},
		`{"type":"object","properties":{"a":{"type":"string","minLength":1},"b":{"type":"string"}},"required":["a"]}`,
	)
	expect_gaps(t, {v.str("a"), v.bool_rule("a")}, {"a"}, {GAP_DUPLICATE})
}

@(test)
test_field_names_are_escaped :: proc(t: ^testing.T) {
	expect_schema(
		t,
		{v.str("q\"b\\n"), v.str("")},
		`{"type":"object","properties":{"q\"b\\n":{"type":"string"},"":{"type":"string"}}}`,
	)
}

@(test)
test_kind_and_spec_mismatch_is_a_gap :: proc(t: ^testing.T) {
	f := v.str("x")
	f.kind = .I8
	expect_schema(t, {f}, `{"type":"object","properties":{"x":{}}}`)
	expect_gaps(t, {f}, {"x"}, {GAP_MISMATCH})
	// A field with no rule at all.
	expect_schema(t, {v.Field{name = "n"}}, `{"type":"object","properties":{"n":{}}}`)
}

Tree :: struct {
	kids: []Tree,
}

bind_tree :: proc(item: ^Tree, buf: []v.Field) -> []v.Field {
	buf[0] = v.array_of("kids", &item.kids, bind_tree)
	return buf[:1]
}

@(test)
test_self_containing_array_of_stops_too_deep :: proc(t: ^testing.T) {
	kids: []Tree
	dst: [dynamic]u8
	defer delete(dst)
	append(&dst, "XY")
	err := write_schema(&dst, {v.array_of("kids", &kids, bind_tree)})
	testing.expect_value(t, err, Error.Too_Deep)
	// The old bytes stay and nothing else is left behind.
	testing.expect_value(t, string(dst[:]), "XY")
	_, serr := schema({v.array_of("kids", &kids, bind_tree)})
	testing.expect_value(t, serr, Error.Too_Deep)
}

@(test)
test_self_containing_object_stops_too_deep :: proc(t: ^testing.T) {
	cycle: [1]v.Field
	cycle[0] = v.object("self", cycle[:])
	_, err := schema(cycle[:])
	testing.expect_value(t, err, Error.Too_Deep)
}

@(test)
test_depth_limit_is_exact :: proc(t: ^testing.T) {
	// The root is level 1, so MAX_DEPTH - 1 nested objects still fit.
	for nested in ([]int{1, MAX_DEPTH - 1, MAX_DEPTH}) {
		chain: [MAX_DEPTH + 1][1]v.Field
		chain[nested][0] = v.str("leaf")
		for i := nested - 1; i >= 0; i -= 1 {
			chain[i][0] = v.object("o", chain[i + 1][:])
		}
		text, err := schema(chain[0][:])
		testing.expect_value(t, err, Error.None if nested < MAX_DEPTH else Error.Too_Deep)
		if err == .None {
			expect_parses(t, text)
		}
		delete(text)
	}
}

@(test)
test_out_of_memory_leaves_the_buffer_as_it_was :: proc(t: ^testing.T) {
	backing: [48]u8
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])
	dst: [dynamic]u8
	dst.allocator = mem.arena_allocator(&arena)
	s: string
	err := write_schema(&dst, {v.field("a", &s), v.field("b", &s), v.field("c", &s)})
	testing.expect_value(t, err, Error.Out_Of_Memory)
	testing.expect_value(t, len(dst), 0)
}

@(test)
test_gaps_stay_when_the_export_stops :: proc(t: ^testing.T) {
	cycle: [2]v.Field
	cycle[0] = v.str("s", .Trim)
	cycle[1] = v.object("self", cycle[:])
	gaps: [dynamic]Gap
	defer gaps_destroy(&gaps)
	buf: [dynamic]u8
	defer delete(buf)
	testing.expect_value(t, write_schema(&buf, cycle[:], {}, &gaps), Error.Too_Deep)
	testing.expect(t, len(gaps) > 0)
	testing.expect_value(t, len(buf), 0)
}
