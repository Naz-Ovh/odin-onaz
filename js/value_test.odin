package js

import "core:testing"

// helpers shared with jsdecipher-style tests live in js_test.odin
// (make_engine, expect_eval, free_result). Every Value created here is
// freed, and every engine destroyed, so a passing run under
// ODIN_TEST_FAIL_ON_BAD_MEMORY plus a clean JS_FreeRuntime means no
// JSValue refcount leaked.

@(test)
test_value_scalar_roundtrip :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)

	undef, uerr := value_new_undefined(eng)
	testing.expect(t, uerr == .None, "new undefined failed")
	defer value_free(undef)
	testing.expect_value(t, value_kind(undef), Value_Kind.Undefined)

	nullv, nerr := value_new_null(eng)
	testing.expect(t, nerr == .None, "new null failed")
	defer value_free(nullv)
	testing.expect_value(t, value_kind(nullv), Value_Kind.Null)

	tru, terr := value_new_bool(eng, true)
	testing.expect(t, terr == .None, "new bool failed")
	defer value_free(tru)
	testing.expect_value(t, value_kind(tru), Value_Kind.Bool)
	b, berr := value_as_bool(tru)
	testing.expect(t, berr == .None && b, "as_bool true failed")

	num, numerr := value_new_number(eng, 3.5)
	testing.expect(t, numerr == .None, "new number failed")
	defer value_free(num)
	testing.expect_value(t, value_kind(num), Value_Kind.Number)
	n, nerr2 := value_as_number(num)
	testing.expect(t, nerr2 == .None && n == 3.5, "as_number failed")
	coerced, cerr := value_to_number(tru)
	testing.expect(t, cerr == .None && coerced == 1, "to_number(true) should be 1")

	strv, serr := value_new_string(eng, "hé\x00llo")
	testing.expect(t, serr == .None, "new string failed")
	defer value_free(strv)
	testing.expect_value(t, value_kind(strv), Value_Kind.String)
	s, sserr := value_as_string(strv)
	defer free_result(s)
	testing.expect(t, sserr == .None && s == "hé\x00llo", "as_string roundtrip failed")
	// to_string coerces rather than requiring a string value.
	ts, tserr := value_to_string(num)
	defer free_result(ts)
	testing.expect(t, tserr == .None && ts == "3.5", "to_string(3.5) failed")
	// as_* refuses the wrong kind without coercing.
	_, baderr := value_as_string(num)
	testing.expect(t, baderr == .Invalid_Argument, "as_string(number) should refuse")
	_, baderr2 := value_as_number(strv)
	testing.expect(t, baderr2 == .Invalid_Argument, "as_number(string) should refuse")
}

@(test)
test_value_object_and_array_props :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)

	obj, oerr := value_new_object(eng)
	testing.expect(t, oerr == .None, "new object failed")
	defer value_free(obj)
	testing.expect_value(t, value_kind(obj), Value_Kind.Object)

	namev, nerr := value_new_string(eng, "fdm")
	testing.expect(t, nerr == .None, "new name failed")
	defer value_free(namev)
	testing.expect(t, value_set_prop(obj, "name", namev) == .None, "set_prop name failed")
	got_name, gerr := value_get_prop(obj, "name")
	testing.expect(t, gerr == .None, "get_prop name failed")
	defer value_free(got_name)
	gs, gserr := value_as_string(got_name)
	defer free_result(gs)
	testing.expect(t, gserr == .None && gs == "fdm", "name roundtrip failed")

	arr, aerr := value_new_array(eng)
	testing.expect(t, aerr == .None, "new array failed")
	defer value_free(arr)
	testing.expect_value(t, value_kind(arr), Value_Kind.Array)
	testing.expect(t, engine_set_global_value(eng, "__arr", arr) == .None, "set global arr failed")
	one, oneerr := value_new_number(eng, 1)
	testing.expect(t, oneerr == .None, "new 1 failed")
	defer value_free(one)
	two, twoerr := value_new_number(eng, 2)
	testing.expect(t, twoerr == .None, "new 2 failed")
	defer value_free(two)
	testing.expect(t, value_set_index(arr, 0, one) == .None, "set_index 0 failed")
	testing.expect(t, value_set_index(arr, 1, two) == .None, "set_index 1 failed")
	length, lerr := value_length(arr)
	testing.expect(t, lerr == .None && length == 2, "array length should be 2")
	elem, eerr := value_get_index(arr, 1)
	testing.expect(t, eerr == .None, "get_index failed")
	defer value_free(elem)
	ev, everr := value_as_number(elem)
	testing.expect(t, everr == .None && ev == 2, "elem should be 2")
	// Missing index reads undefined, not an error.
	missing, merr := value_get_index(arr, 99)
	testing.expect(t, merr == .None, "get_index 99 failed")
	defer value_free(missing)
	testing.expect_value(t, value_kind(missing), Value_Kind.Undefined)
	// JS sees the same array.
	expect_eval(t, eng, "__arr.join('-')", "1-2")
}

@(test)
test_value_eval_and_global :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)

	v, err := engine_eval_value(eng, "({a: 41, b: 'x'}).a + 1")
	testing.expect(t, err == .None, "eval value failed")
	defer value_free(v)
	n, nerr := value_as_number(v)
	testing.expect(t, nerr == .None && n == 42, "eval value should be 42")

	title, terr := value_new_string(eng, "hello")
	testing.expect(t, terr == .None, "new title failed")
	defer value_free(title)
	testing.expect(t, engine_set_global_value(eng, "title", title) == .None, "set global title failed")
	expect_eval(t, eng, "title + '!'", "hello!")

	obj, oerr := engine_eval_value(eng, "({n: [10, 20]})")
	testing.expect(t, oerr == .None, "eval object failed")
	defer value_free(obj)
	inner, ierr := value_get_prop(obj, "n")
	testing.expect(t, ierr == .None, "get n failed")
	defer value_free(inner)
	e0, e0err := value_get_index(inner, 0)
	testing.expect(t, e0err == .None, "get n[0] failed")
	defer value_free(e0)
	v0, v0err := value_as_number(e0)
	testing.expect(t, v0err == .None && v0 == 10, "n[0] should be 10")
}

@(test)
test_value_exceptions_and_zero :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)

	// Throwing getter surfaces as .Exception with the engine message set.
	ev, eerr := engine_eval_value(eng, "({ get boom() { throw new TypeError('getter bad'); } })")
	testing.expect(t, eerr == .None, "eval getter obj failed")
	defer value_free(ev)
	_, gerr := value_get_prop(ev, "boom")
	testing.expect(t, gerr == .Exception, "throwing getter should be Exception")
	testing.expect_value(t, engine_last_error_message(eng), "TypeError: getter bad")

	// Throwing setter surfaces the same way.
	sv, serr := engine_eval_value(eng, "({ set boom(v) { throw new RangeError('setter bad'); } })")
	testing.expect(t, serr == .None, "eval setter obj failed")
	defer value_free(sv)
	one, oneerr := value_new_number(eng, 1)
	testing.expect(t, oneerr == .None, "new one failed")
	defer value_free(one)
	serr2 := value_set_prop(sv, "boom", one)
	testing.expect(t, serr2 == .Exception, "throwing setter should be Exception")
	testing.expect_value(t, engine_last_error_message(eng), "RangeError: setter bad")

	// Zero Value: undefined kind, getters take zero paths, free is a no-op.
	zero: Value
	testing.expect_value(t, value_kind(zero), Value_Kind.Undefined)
	testing.expect(t, !value_is_valid(zero), "zero value must be invalid")
	zb, zberr := value_to_bool(zero)
	testing.expect(t, zberr == .None && !zb, "zero to_bool should be false")
	_, zserr := value_as_string(zero)
	testing.expect(t, zserr == .Invalid_Argument, "zero as_string should refuse")
	value_free(zero)
	value_free(zero)
}

@(test)
test_value_refcount_leak_pressure :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	// Many handles created, read, set, freed, and dropped without free;
	// JS_FreeRuntime on destroy asserts nothing leaked.
	for i in 0 ..< 200 {
		v, err := value_new_object(eng)
		testing.expect(t, err == .None, "pressure new object failed")
		num, nerr := value_new_number(eng, f64(i))
		testing.expect(t, nerr == .None, "pressure new number failed")
		testing.expect(t, value_set_prop(v, "i", num) == .None, "pressure set failed")
		got, gerr := value_get_prop(v, "i")
		testing.expect(t, gerr == .None, "pressure get failed")
		gv, gverr := value_as_number(got)
		testing.expect(t, gverr == .None && int(gv) == i, "pressure value mismatch")
		value_free(got)
		value_free(num)
		if i % 2 == 0 {
			value_free(v)
		}
		// odd iterations intentionally drop v unfreed; destroy must still
		// free the table without tripping the runtime leak assert.
	}
	engine_gc(eng)
	testing.expect(t, engine_memory_usage(eng).allocated >= 0, "usage read failed")
}

@(test)
test_value_cross_engine_refused :: proc(t: ^testing.T) {
	a := make_engine(t)
	defer engine_destroy(a)
	b := make_engine(t)
	defer engine_destroy(b)
	va, aerr := value_new_number(a, 1)
	testing.expect(t, aerr == .None, "cross new failed")
	defer value_free(va)
	objb, berr := value_new_object(b)
	testing.expect(t, berr == .None, "cross obj failed")
	defer value_free(objb)
	testing.expect(t, value_set_prop(objb, "x", va) == .Invalid_Argument, "cross-engine set_prop should refuse")
	testing.expect(t, engine_set_global_value(b, "x", va) == .Invalid_Argument, "cross-engine set_global should refuse")
}
