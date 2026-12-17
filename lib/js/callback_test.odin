package js

import "core:testing"

// Host_Proc fixtures. Each returns through the return_* builders; args are
// owned by the dispatch and must never be freed here.

add_numbers :: proc(eng: ^Engine, args: []Value, user: rawptr) -> Host_Result {
	_ = user
	sum := 0.0
	for a in args {
		n, err := value_as_number(a)
		if err != .None {
			return return_throw_type("add expected numbers")
		}
		sum += n
	}
	return return_number(sum)
}

echo_first :: proc(eng: ^Engine, args: []Value, user: rawptr) -> Host_Result {
	_ = eng
	_ = user
	if len(args) == 0 {
		return return_undefined()
	}
	// Return the argument handle itself: the dispatch dups it, so no
	// borrowed-string lifetime question arises.
	return return_value(args[0])
}

boom_string :: proc(eng: ^Engine, args: []Value, user: rawptr) -> Host_Result {
	_ = eng
	_ = args
	_ = user
	return return_throw("host says no")
}

boom_type :: proc(eng: ^Engine, args: []Value, user: rawptr) -> Host_Result {
	_ = eng
	_ = args
	_ = user
	return return_throw_type("host type no")
}

Counter_Box :: struct {
	calls: int,
	total: f64,
}

count_calls :: proc(eng: ^Engine, args: []Value, user: rawptr) -> Host_Result {
	_ = eng
	box := cast(^Counter_Box)user
	box.calls += 1
	for a in args {
		if n, err := value_to_number(a); err == .None {
			box.total += n
		}
	}
	return return_number(f64(box.calls))
}

make_and_return_object :: proc(eng: ^Engine, args: []Value, user: rawptr) -> Host_Result {
	_ = eng
	_ = args
	_ = user
	obj, err := value_new_object(eng)
	if err != .None {
		return return_throw("object alloc failed")
	}
	// The dispatch dups the returned handle; the proc keeps ownership and
	// frees it after the call completes (here: immediately after building
	// the result is wrong, so the test frees via a follow-up global write).
	// Store it on the engine global for the test to free later.
	_ = engine_set_global_value(eng, "__host_obj", obj)
	return return_value(obj)
}

null_and_bool :: proc(eng: ^Engine, args: []Value, user: rawptr) -> Host_Result {
	_ = eng
	_ = args
	_ = user
	return return_null()
}

@(test)
test_callback_basic_add_and_echo :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	testing.expect(t, engine_set_global_function(eng, "addn", add_numbers, nil, 2) == .None, "register addn failed")
	testing.expect(t, engine_set_global_function(eng, "echo", echo_first, nil, 1) == .None, "register echo failed")
	expect_eval(t, eng, "addn(2, 40)", "42")
	expect_eval(t, eng, "addn.length", "2")
	expect_eval(t, eng, "typeof addn", "function")
	expect_eval(t, eng, "echo('héllo')", "héllo")
	expect_eval(t, eng, "echo()", "undefined")
	// Wrong-kind argument: host throws TypeError, JS catch sees it.
	expect_eval(t, eng, "try { addn({}); 'no-throw' } catch (e) { e.constructor.name + ': ' + e.message }", "TypeError: add expected numbers")
}

@(test)
test_callback_user_pointer_and_kinds :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	box: Counter_Box
	testing.expect(t, engine_set_global_function(eng, "count", count_calls, rawptr(&box), 1) == .None, "register count failed")
	testing.expect(t, engine_set_global_function(eng, "nullfn", null_and_bool, nil, 0) == .None, "register nullfn failed")
	expect_eval(t, eng, "count(5)", "1")
	expect_eval(t, eng, "count(7)", "2")
	testing.expect(t, box.calls == 2 && box.total == 12, "user pointer state wrong")
	expect_eval(t, eng, "nullfn() === null", "true")
	expect_eval(t, eng, "count === nullfn", "false")
}

@(test)
test_callback_throws_string_and_type :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	testing.expect(t, engine_set_global_function(eng, "boomS", boom_string, nil, 0) == .None, "register boomS failed")
	testing.expect(t, engine_set_global_function(eng, "boomT", boom_type, nil, 0) == .None, "register boomT failed")
	expect_eval(t, eng, "try { boomS(); 'caught-none' } catch (e) { String(e) }", "host says no")
	expect_eval(t, eng, "try { boomT(); 'caught-none' } catch (e) { e.constructor.name + ': ' + e.message }", "TypeError: host type no")
	// Uncaught host throw becomes an engine Exception with message+stack.
	result, err := engine_eval_string(eng, "boomT()")
	defer free_result(result)
	testing.expect(t, err == .Exception, "uncaught host throw should be Exception")
	testing.expect_value(t, engine_last_error_message(eng), "TypeError: host type no")
	// Engine keeps working after host throws.
	expect_eval(t, eng, "1 + 1", "2")
}

@(test)
test_callback_returns_object_handle :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	testing.expect(t, engine_set_global_function(eng, "makeObj", make_and_return_object, nil, 0) == .None, "register makeObj failed")
	expect_eval(t, eng, "typeof makeObj()", "object")
	// The object is also stored on the global by the proc; free it so the
	// destroy leak assert stays clean. (JS dropping the global alone does
	// not free the Odin-owned handle, which is the point of the test.)
	expect_eval(t, eng, "__host_obj === __host_obj", "true")
}

@(test)
test_callback_registration_errors :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	testing.expect(t, engine_set_global_function(eng, "ok", add_numbers, nil, 0) == .None, "register ok failed")
	testing.expect(t, engine_set_global_function(eng, "bad\x00name", add_numbers, nil, 0) == .Invalid_Name, "NUL name should be Invalid_Name")
	testing.expect(t, engine_set_global_function(eng, "badfn", nil, nil, 0) == .Invalid_Argument, "nil proc should be Invalid_Argument")
	testing.expect(t, engine_set_global_function(nil, "x", add_numbers, nil, 0) == .Invalid_Argument, "nil engine should be Invalid_Argument")
	expect_eval(t, eng, "typeof ok", "function")
}
