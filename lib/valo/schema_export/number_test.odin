// Exact schema text for the integer, float and boolean steps.
package schema_export

import "core:strconv"
import "core:testing"
import v "onaz:valo"

N_PRE :: `{"type":"object","properties":{"n":`
N_POST :: `}}`
N_REQ :: `},"required":["n"]}`

@(test)
test_int_bounds_keep_the_tighter_limit :: proc(t: ^testing.T) {
	n: i32
	W :: `"minimum":-2147483648,"maximum":2147483647`
	expect_schema(t, {v.field("n", &n, v.min(5))}, N_PRE + `{"type":"integer","minimum":5,"maximum":2147483647}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.max(5))}, N_PRE + `{"type":"integer","minimum":-2147483648,"maximum":5}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.range(1, 9))}, N_PRE + `{"type":"integer","minimum":1,"maximum":9}` + N_POST)
	expect_schema(
		t,
		{v.field("n", &n, v.min(5), v.min(3), v.min(8), v.max(50), v.max(60), v.range(0, 40))},
		N_PRE + `{"type":"integer","minimum":8,"maximum":40}` + N_POST,
	)
	// A step wider than the type does not widen the type.
	expect_schema(
		t,
		{v.field("n", &n, v.min(-9_000_000_000), v.max(9_000_000_000))},
		N_PRE + `{"type":"integer",` + W + `}` + N_POST,
	)
	u: u8
	expect_schema(t, {v.field("n", &u, v.max(1000), v.min(-5))}, N_PRE + `{"type":"integer","minimum":0,"maximum":255}` + N_POST)
}

@(test)
test_int_actions_and_exclusive_limits :: proc(t: ^testing.T) {
	n: i8
	expect_schema(t, {v.field("n", &n, .Positive)}, N_PRE + `{"type":"integer","minimum":1,"maximum":127}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Non_Negative)}, N_PRE + `{"type":"integer","minimum":0,"maximum":127}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Negative)}, N_PRE + `{"type":"integer","minimum":-128,"maximum":-1}` + N_POST)
	// For whole numbers `> 5` is `>= 6`.
	expect_schema(t, {v.field("n", &n, v.gt(5))}, N_PRE + `{"type":"integer","minimum":6,"maximum":127}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.lt(5))}, N_PRE + `{"type":"integer","minimum":-128,"maximum":4}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Required)}, N_PRE + `{"type":"integer","minimum":-128,"maximum":127}` + N_REQ)
	expect_schema(
		t,
		{v.field("n", &n, .Nullable, v.min(1))},
		N_PRE + `{"type":["integer","null"],"minimum":1,"maximum":127}` + N_POST,
	)
}

@(test)
test_int_multiple_of :: proc(t: ^testing.T) {
	n: i16
	W :: `"minimum":-32768,"maximum":32767`
	expect_schema(t, {v.field("n", &n, v.multiple_of(5))}, N_PRE + `{"type":"integer",` + W + `,"multipleOf":5}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.multiple_of(-4))}, N_PRE + `{"type":"integer",` + W + `,"multipleOf":4}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.multiple_of(5), v.multiple_of(5))}, N_PRE + `{"type":"integer",` + W + `,"multipleOf":5}` + N_POST)
	expect_schema(
		t,
		{v.field("n", &n, v.multiple_of(4), v.multiple_of(6), v.multiple_of(-9))},
		N_PRE + `{"type":"integer",` + W + `,"multipleOf":4,"allOf":[{"multipleOf":6},{"multipleOf":9}]}` + N_POST,
	)
	// Zero divides nothing: the limits contradict.
	expect_schema(t, {v.field("n", &n, v.multiple_of(0))}, N_PRE + `{"type":"integer","minimum":1,"maximum":0}` + N_POST)
	big: i64
	expect_schema(
		t,
		{v.field("n", &big, v.multiple_of(min(i64)))},
		N_PRE + `{"type":"integer","format":"int64","minimum":-9223372036854775808,"maximum":9223372036854775807,` +
		`"multipleOf":9223372036854775808}` + N_POST,
	)
}

@(test)
test_int_default :: proc(t: ^testing.T) {
	n: u8
	expect_schema(t, {v.field("n", &n, v.default_i64(7))}, N_PRE + `{"type":"integer","minimum":0,"maximum":255,"default":7}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.default_u64(200))}, N_PRE + `{"type":"integer","minimum":0,"maximum":255,"default":200}` + N_POST)
	// A default makes the key optional.
	expect_schema(t, {v.field("n", &n, .Required, v.default_i64(7))}, N_PRE + `{"type":"integer","minimum":0,"maximum":255,"default":7}` + N_POST)
	// A default that does not fit the type is left out.
	expect_schema(t, {v.field("n", &n, v.default_i64(300))}, N_PRE + `{"type":"integer","minimum":0,"maximum":255}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.default_i64(-1))}, N_PRE + `{"type":"integer","minimum":0,"maximum":255}` + N_POST)
	expect_gaps(t, {v.field("n", &n, v.default_i64(300))}, {"n"}, {GAP_DEFAULT})
	i: i8
	expect_schema(t, {v.field("n", &i, v.default_i64(-100))}, N_PRE + `{"type":"integer","minimum":-128,"maximum":127,"default":-100}` + N_POST)
}

@(test)
test_uint_limits :: proc(t: ^testing.T) {
	n: u64
	F :: `"type":"integer","format":"uint64"`
	expect_schema(
		t,
		{v.field("n", &n, v.min_u64(1 << 60), v.max_u64(max(u64) - 1))},
		N_PRE + `{` + F + `,"minimum":1152921504606846976,"maximum":18446744073709551614}` + N_POST,
	)
	expect_schema(
		t,
		{v.field("n", &n, v.range_u64(10, 20))},
		N_PRE + `{` + F + `,"minimum":10,"maximum":20}` + N_POST,
	)
	expect_schema(t, {v.field("n", &n, .Positive)}, N_PRE + `{` + F + `,"minimum":1,"maximum":18446744073709551615}` + N_POST)
	// Signed limits on an unsigned field are plain numbers: a negative minimum changes nothing,
	// a negative maximum leaves no value.
	expect_schema(t, {v.field("n", &n, v.min(-3), v.gt(-9))}, N_PRE + `{` + F + `,"minimum":0,"maximum":18446744073709551615}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.max(-1))}, N_PRE + `{` + F + `,"minimum":0,"maximum":-1}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.lt(0))}, N_PRE + `{` + F + `,"minimum":0,"maximum":-1}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.multiple_of(3))}, N_PRE + `{` + F + `,"minimum":0,"maximum":18446744073709551615,"multipleOf":3}` + N_POST)
}

@(test)
test_float_limits :: proc(t: ^testing.T) {
	n: f64
	expect_schema(t, {v.field("n", &n, v.min(1.5))}, N_PRE + `{"type":"number","minimum":1.5}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.max(2.5))}, N_PRE + `{"type":"number","maximum":2.5}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.range(-1.5, 2))}, N_PRE + `{"type":"number","minimum":-1.5,"maximum":2}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.gt(0.1), v.lt(0.2))}, N_PRE + `{"type":"number","exclusiveMinimum":0.1,"exclusiveMaximum":0.2}` + N_POST)
	// Limits written as whole numbers are read as floats.
	expect_schema(t, {v.field("n", &n, v.min_i(3), v.max_i(9))}, N_PRE + `{"type":"number","minimum":3,"maximum":9}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.range_i(1, 4), v.gt_i(2), v.lt_i(9))}, N_PRE + `{"type":"number","exclusiveMinimum":2,"maximum":4}` + N_POST)
}

@(test)
test_float_actions :: proc(t: ^testing.T) {
	n: f32
	expect_schema(t, {v.field("n", &n, .Positive)}, N_PRE + `{"type":"number","exclusiveMinimum":0}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Non_Negative)}, N_PRE + `{"type":"number","minimum":0}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Negative)}, N_PRE + `{"type":"number","exclusiveMaximum":0}` + N_POST)
	// A JSON number is always finite.
	expect_schema(t, {v.field("n", &n, .Finite)}, N_PRE + `{"type":"number"}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Required, .Nullable)}, N_PRE + `{"type":["number","null"]}` + N_REQ)
}

@(test)
test_float_tighter_limit_and_ties :: proc(t: ^testing.T) {
	n: f64
	expect_schema(t, {v.field("n", &n, v.min(1.5), v.gt(1.25), v.min(1.0))}, N_PRE + `{"type":"number","minimum":1.5}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.min(1.5), v.gt(1.75))}, N_PRE + `{"type":"number","exclusiveMinimum":1.75}` + N_POST)
	// At the same value the exclusive limit is tighter, whatever the order.
	expect_schema(t, {v.field("n", &n, .Positive, v.min(0))}, N_PRE + `{"type":"number","exclusiveMinimum":0}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.min(0), .Positive)}, N_PRE + `{"type":"number","exclusiveMinimum":0}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.max(3.0), v.lt(3.0), v.max(2.0))}, N_PRE + `{"type":"number","maximum":2}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.max(3.0), v.lt(3.0))}, N_PRE + `{"type":"number","exclusiveMaximum":3}` + N_POST)
}

@(test)
test_float_not_finite_limits :: proc(t: ^testing.T) {
	n: f64
	inf := max(f64)
	inf *= 2
	nan := inf - inf
	// A limit of infinity or NaN is read as valo reads it.
	expect_schema(t, {v.field("n", &n, v.min(-inf), v.max(inf), v.min(nan), v.max(nan))}, N_PRE + `{"type":"number"}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.gt(-inf), v.lt(inf))}, N_PRE + `{"type":"number"}` + N_POST)
	never :: `{"type":"number","minimum":1,"maximum":0}`
	expect_schema(t, {v.field("n", &n, v.min(inf))}, N_PRE + never + N_POST)
	expect_schema(t, {v.field("n", &n, v.max(-inf))}, N_PRE + never + N_POST)
	expect_schema(t, {v.field("n", &n, v.gt(nan))}, N_PRE + never + N_POST)
	expect_schema(t, {v.field("n", &n, v.lt(nan))}, N_PRE + never + N_POST)
	expect_schema(t, {v.field("n", &n, v.gt(inf))}, N_PRE + never + N_POST)
	expect_schema(t, {v.field("n", &n, v.lt(-inf))}, N_PRE + never + N_POST)
	expect_schema(t, {v.field("n", &n, v.default_f64(inf))}, N_PRE + `{"type":"number"}` + N_POST)
	expect_gaps(t, {v.field("n", &n, v.default_f64(nan))}, {"n"}, {GAP_DEFAULT})
}

@(test)
test_float_multiple_of_and_default :: proc(t: ^testing.T) {
	n: f64
	expect_schema(t, {v.field("n", &n, v.multiple_of(2))}, N_PRE + `{"type":"number","multipleOf":2}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.multiple_of(-3), v.multiple_of(5))}, N_PRE + `{"type":"number","multipleOf":3,"allOf":[{"multipleOf":5}]}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.multiple_of(0))}, N_PRE + `{"type":"number","minimum":1,"maximum":0}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.default_f64(2.5))}, N_PRE + `{"type":"number","default":2.5}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.default_i64(3))}, N_PRE + `{"type":"number","default":3}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Required, v.default_f64(2.5))}, N_PRE + `{"type":"number","default":2.5}` + N_POST)
}

@(test)
test_floats_are_written_so_that_they_read_back_the_same :: proc(t: ^testing.T) {
	values := []f64{0.1, 0.2, 1.0 / 3.0, 1e21, 1e-7, 123456789.123456789, 5e-324, 1.7976931348623157e308, -2.5, 0.30000000000000004}
	for value in values {
		n: f64
		text, err := schema({v.field("n", &n, v.min(value))})
		testing.expect_value(t, err, Error.None)
		defer delete(text)
		// The number sits between `"minimum":` and the closing braces.
		prefix :: `{"type":"object","properties":{"n":{"type":"number","minimum":`
		testing.expect(t, len(text) > len(prefix) + 3)
		number := text[len(prefix):len(text) - 3]
		back, ok := strconv.parse_f64(number)
		testing.expectf(t, ok && back == value, "%v was written as %s", value, number)
	}
}

@(test)
test_big_integers_are_exact :: proc(t: ^testing.T) {
	n: u64
	// 2^53 + 1 cannot be held by a float: it must be written as an integer.
	expect_schema(
		t,
		{v.field("n", &n, v.min_u64(9007199254740993))},
		N_PRE + `{"type":"integer","format":"uint64","minimum":9007199254740993,"maximum":18446744073709551615}` + N_POST,
	)
}

@(test)
test_bool_rules :: proc(t: ^testing.T) {
	n: bool
	expect_schema(t, {v.field("n", &n, .Must_Be_True)}, N_PRE + `{"type":"boolean","const":true}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Must_Be_False)}, N_PRE + `{"type":"boolean","const":false}` + N_POST)
	// `const` would refuse null, so a nullable field lists its values.
	expect_schema(t, {v.field("n", &n, .Nullable, .Must_Be_True)}, N_PRE + `{"type":["boolean","null"],"enum":[true,null]}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Nullable, .Must_Be_False)}, N_PRE + `{"type":["boolean","null"],"enum":[false,null]}` + N_POST)
	// Both at once leave no boolean.
	expect_schema(t, {v.field("n", &n, .Must_Be_True, .Must_Be_False)}, N_PRE + `{"type":"boolean","enum":[]}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Nullable, .Must_Be_True, .Must_Be_False)}, N_PRE + `{"type":["boolean","null"],"enum":[null]}` + N_POST)
	expect_schema(t, {v.field("n", &n, v.default_bool(true))}, N_PRE + `{"type":"boolean","default":true}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Required, v.default_bool(false))}, N_PRE + `{"type":"boolean","default":false}` + N_POST)
	expect_schema(t, {v.field("n", &n, .Required)}, N_PRE + `{"type":"boolean"}` + N_REQ)
}

check_i64_never :: proc(v: i64) -> bool {
	return v > 0
}

check_u64_never :: proc(v: u64) -> bool {
	return v > 0
}

check_f64_never :: proc(v: f64) -> bool {
	return v > 0
}

check_bool_never :: proc(v: bool) -> bool {
	return v
}

@(test)
test_check_steps_are_gaps :: proc(t: ^testing.T) {
	i: i32
	u: u32
	f: f64
	b: bool
	fields := []v.Field {
		v.field("i", &i, v.check(check_i64_never)),
		v.field("u", &u, v.check(check_u64_never)),
		v.field("f", &f, v.check(check_f64_never)),
		v.field("b", &b, v.check(check_bool_never)),
	}
	expect_gaps(t, fields, {"i", "u", "f", "b"}, {GAP_CHECK, GAP_CHECK, GAP_CHECK, GAP_CHECK})
}
