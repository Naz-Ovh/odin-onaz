// Rule sets for the acceptance property test.
package schema_export

import "core:testing"
import v "onaz:valo"

@(test)
test_accept_text_lengths_and_transforms :: proc(t: ^testing.T) {
	accept_modes(t, v.str("s", .Required), 1, 100)
	accept_modes(t, v.str("s", .Trim, v.min(2), v.max(6)), 2, 100)
	accept_modes(t, v.str("s", .Required, .Trim, v.min(1)), 3, 100)
	accept_modes(t, v.str("s", .Lower, v.range(3, 12), .Alnum), 4, 20)
	accept_modes(t, v.str("s", .Upper, .Hex, v.exact_len(8)), 5, 20)
	accept_modes(t, v.str("s", v.min(5), v.max(5)), 6, 20)
	accept_modes(t, v.str("s", v.range(2, 4)), 7, 100)
	accept_modes(t, v.str("s", .Nullable, v.max(3)), 8, 100)
	accept_modes(t, v.str("s", .Required, v.default("d")), 9, 100)
}

@(test)
test_accept_text_formats_and_patterns :: proc(t: ^testing.T) {
	accept_modes(t, v.str("s", .Email), 11, 20)
	accept_modes(t, v.str("s", .Url), 12, 20)
	accept_modes(t, v.str("s", .Uuid), 13, 20)
	accept_modes(t, v.str("s", .Ipv4), 14, 20)
	accept_modes(t, v.str("s", .Ipv6), 15, 20)
	accept_modes(t, v.str("s", .Date_Iso), 16, 20)
	accept_modes(t, v.str("s", .Rfc3339), 17, 20)
	accept_modes(t, v.str("s", .Slug, v.min(2), v.max(20)), 18, 20)
	accept_modes(t, v.str("s", .Semver), 19, 20)
	accept_modes(t, v.str("s", .Hex), 20, 20)
	accept_modes(t, v.str("s", .Digits), 21, 20)
	accept_modes(t, v.str("s", .Alpha), 22, 20)
	accept_modes(t, v.str("s", .Alnum), 23, 20)
	accept_modes(t, v.str("s", .Slug, .Hex), 24, 20)
	accept_modes(t, v.str("s", .Required, .Nullable, .Email), 25, 20)
}

@(test)
test_accept_text_affixes_and_choices :: proc(t: ^testing.T) {
	accept_modes(t, v.str("s", v.prefix("ab")), 31, 20)
	accept_modes(t, v.str("s", v.suffix("yz")), 32, 20)
	accept_modes(t, v.str("s", v.contains("q.q")), 33, 20)
	accept_modes(t, v.str("s", v.prefix("ab"), v.suffix("yz"), v.contains("q.q")), 34, 3)
	accept_modes(t, v.str("s", .Nullable, v.one_of({"x", "y", "yes", "Red"})), 35, 20)
	accept_modes(t, v.str("s", v.one_of({"x", "y", "yes"}), v.one_of({"y", "yes", "no"})), 36, 20)
	// These steps read the letter case, so the schema leaves them out and stays wider.
	accept_modes(t, v.str("s", .Lower, .Slug), 37, 20)
	accept_modes(t, v.str("s", .Upper, v.prefix("AB")), 38, 3)
	accept_modes(t, v.str("s", .Trim, .Email), 39, 20)
	accept_modes(t, v.str("s", .Lower, v.one_of({"red", "x"})), 40, 20)
}

@(test)
test_accept_integers :: proc(t: ^testing.T) {
	accept_modes(t, v.i8_rule("n", .Positive, v.max(100)), 41, 100)
	accept_modes(t, v.i32_rule("n", v.range(-5, 5), v.multiple_of(2)), 42, 100)
	accept_modes(t, v.u8_rule("n", v.gt(10), v.lt(200), v.multiple_of(5)), 43, 20)
	accept_modes(t, v.i64_rule("n", v.min(-9_000_000_000), v.multiple_of(3), v.multiple_of(-4)), 44, 20)
	accept_modes(t, v.u64_rule("n", v.min_u64(1 << 60), v.max_u64(max(u64) - 5)), 45, 5)
	accept_modes(t, v.u16_rule("n", .Nullable, .Positive), 46, 100)
	accept_modes(t, v.i16_rule("n", .Negative, v.default_i64(-3)), 47, 100)
	accept_modes(t, v.uint_rule("n", v.range_u64(10, 100)), 48, 100)
	accept_modes(t, v.int_rule("n", v.multiple_of(0)), 49, 0)
	accept_modes(t, v.u32_rule("n", v.max(-1)), 50, 0)
}

@(test)
test_accept_floats :: proc(t: ^testing.T) {
	accept_modes(t, v.f64_rule("n", .Positive, v.lt(10.5)), 51, 100)
	accept_modes(t, v.f32_rule("n", v.range(-1.5, 2.5), v.multiple_of(2)), 52, 20)
	accept_modes(t, v.f64_rule("n", .Negative, v.min(-100), v.gt(-50.5)), 53, 20)
	accept_modes(t, v.f64_rule("n", .Non_Negative, v.multiple_of(3)), 54, 20)
	accept_modes(t, v.f64_rule("n", .Finite, .Nullable), 55, 100)
	accept_modes(t, v.f64_rule("n", .Positive, v.min(0)), 56, 100)
	accept_modes(t, v.f64_rule("n", v.gt(2.5), v.lt(10.5)), 57, 100)
}

@(test)
test_accept_bool_and_arrays :: proc(t: ^testing.T) {
	accept_modes(t, v.bool_rule("b", .Must_Be_True, .Nullable), 61, 100)
	accept_modes(t, v.bool_rule("b", .Must_Be_False), 62, 100)
	accept_modes(t, v.bool_rule("b", v.default_bool(true)), 63, 100)
	accept_modes(t, v.array_str("a", .Required, .Unique, v.max(4), v.each_str(.Slug, v.min(1))), 64, 20)
	accept_modes(t, v.array_i64("a", v.min(1), v.each_int(.Positive, v.max(50))), 65, 100)
	accept_modes(t, v.array_u64("a", v.exact_len(2), v.each_uint(v.max(9))), 66, 100)
	accept_modes(t, v.array_f64("a", .Unique, v.each_float(.Positive)), 67, 100)
	accept_modes(t, v.array_bool("a", .Non_Empty, v.each_bool(.Must_Be_True)), 68, 100)
	accept_modes(t, v.array_str("a", .Nullable, v.each_str(.Trim, .Email)), 69, 100)
	accept_modes(t, v.array_str("a", v.each_str(.Lower, .Hex), v.each_str(v.max(6))), 70, 100)
	accept_modes(t, v.array_i64("a", v.range(1, 3)), 71, 100)
	accept_modes(t, v.array_i64("a", v.max(-1)), 72, 0)
}

@(test)
test_accept_fixed_arrays :: proc(t: ^testing.T) {
	ints: [3]i16
	strs: [2]string
	floats: [2]f32
	accept_modes(t, v.field("a", &ints, v.each_int(v.range(-5, 5))), 81, 100)
	accept_modes(t, v.field("a", &strs, v.each_str(.Slug), .Required), 82, 20)
	accept_modes(t, v.field("a", &floats, v.each_float(.Non_Negative)), 83, 100)
}

@(test)
test_accept_objects_and_item_lists :: proc(t: ^testing.T) {
	kid := []v.Field {
		v.str("k", .Required, .Slug),
		v.i32_rule("n", v.min(0)),
		v.object("deep", {v.bool_rule("z", .Must_Be_True)}, .Strict),
	}
	accept_modes(t, v.object("o", kid, .Required), 91, 50)
	accept_modes(t, v.object("o", {v.str("k")}, .Nullable), 92, 100)
	accept_modes(t, v.object("o", {v.str("k", .Required)}, .Strict), 93, 100)
	accept_modes(t, v.array_of("list", (^[]Item)(nil), bind_item, .Non_Empty, v.max(3)), 94, 100)
	accept_modes(t, v.array_of("list", (^[dynamic]Item)(nil), bind_item, .Nullable), 95, 100)
}
