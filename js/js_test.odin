package js

import "core:strconv"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

// Ported from crates/fdm-js/src/tests.rs. Every returned string/slice is freed here; the
// engine frees its last-error copies on the next run and on destroy, so a passing run
// under ODIN_TEST_FAIL_ON_BAD_MEMORY means zero leaked Odin memory.

make_engine :: proc(t: ^testing.T) -> ^Engine {
	eng, err := engine_create()
	if !testing.expect(t, err == .None, "engine_create failed") {
		testing.fail_now(t)
	}
	return eng
}

free_result :: proc(s: string) {
	if len(s) > 0 {
		delete(transmute([]u8)s)
	}
}

expect_eval :: proc(t: ^testing.T, eng: ^Engine, source: string, expected: string) {
	result, err := engine_eval_string(eng, source)
	defer free_result(result)
	testing.expectf(t, err == .None, "eval %q: got error %v", source, err)
	testing.expectf(t, result == expected, "eval %q: got %q, want %q", source, result, expected)
}

expect_eval_error :: proc(t: ^testing.T, eng: ^Engine, source: string, expected: Js_Error) {
	result, err := engine_eval_string(eng, source)
	defer free_result(result)
	testing.expectf(t, err == expected, "eval %q: got %v, want %v", source, err, expected)
}

expect_call :: proc(t: ^testing.T, eng: ^Engine, name: string, args: []string, expected: string) {
	result, err := engine_call(eng, name, args)
	defer free_result(result)
	testing.expectf(t, err == .None, "call %q: got error %v", name, err)
	testing.expectf(t, result == expected, "call %q: got %q, want %q", name, result, expected)
}

@(test)
test_eval_returns_completion_value :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	expect_eval(t, eng, "1 + 2", "3")
	expect_eval(t, eng, "'a' + 'b'", "ab")
	expect_eval(t, eng, "var x = 5;", "undefined")
	expect_eval(t, eng, "[1, 2, 3].map(n => n * 2).join(',')", "2,4,6")
	expect_eval(t, eng, "JSON.stringify({a: [1, 'é']})", "{\"a\":[1,\"é\"]}")
}

@(test)
test_globals_persist_between_runs :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	expect_eval(t, eng, "var counter = 0; function bump(by) { counter += Number(by); return counter; }", "undefined")
	expect_call(t, eng, "bump", []string{"2"}, "2")
	expect_call(t, eng, "bump", []string{"3"}, "5")
	expect_eval(t, eng, "counter", "5")
}

@(test)
test_call_passes_string_arguments :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	expect_eval(t, eng, "function rev(s) { return s.split('').reverse().join(''); } function join() { return [...arguments].join('|'); }", "undefined")
	// Reversing splits the surrogate pair; lone surrogates come back as U+FFFD.
	result, err := engine_call(eng, "rev", []string{"abc\U0001F600x"})
	defer free_result(result)
	testing.expect(t, err == .None, "rev call failed")
	testing.expect(t, strings.has_prefix(result, "x"), "rev should start with x")
	testing.expect(t, strings.has_suffix(result, "cba"), "rev should end with cba")
	testing.expect(t, strings.contains(result, "\uFFFD"), "rev should contain U+FFFD")
	expect_call(t, eng, "join", []string{}, "")
	expect_call(t, eng, "join", []string{"a", "", "c\x00d"}, "a||c\x00d")
	expect_call(t, eng, "rev", []string{"né"}, "én")
}

@(test)
test_call_errors :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	_, err := engine_call(eng, "missing", []string{})
	testing.expect(t, err == .Not_A_Function, "missing should be Not_A_Function")
	expect_eval(t, eng, "var notFn = 3;", "undefined")
	_, err = engine_call(eng, "notFn", []string{})
	testing.expect(t, err == .Not_A_Function, "notFn should be Not_A_Function")
	_, err = engine_call(eng, "a\x00b", []string{})
	testing.expect(t, err == .Invalid_Name, "NUL name should be Invalid_Name")
}

@(test)
test_exceptions_carry_message_and_stack :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	expect_eval_error(t, eng, "function f() { throw new TypeError('bad thing'); }\nf();", .Exception)
	testing.expect_value(t, engine_last_error_message(eng), "TypeError: bad thing")
	testing.expect(t, strings.contains(engine_last_error_stack(eng), "at f"), "stack should contain at f")
	expect_eval_error(t, eng, "throw 'plain'", .Exception)
	testing.expect_value(t, engine_last_error_message(eng), "plain")
	testing.expect_value(t, engine_last_error_stack(eng), "")
	expect_eval_error(t, eng, "this is not js", .Exception)
	testing.expect(t, strings.has_prefix(engine_last_error_message(eng), "SyntaxError"), "syntax error message")
	// A throw whose toString throws again still comes back as an error, not a crash.
	expect_eval_error(t, eng, "throw { toString() { throw 1; } }", .Exception)
	// The engine still works afterwards.
	expect_eval(t, eng, "40 + 2", "42")
}

@(test)
test_infinite_loop_times_out :: proc(t: ^testing.T) {
	config := config_default()
	config.timeout_ms = 200
	eng, err := engine_create(config)
	testing.expect(t, err == .None, "engine_create failed")
	defer engine_destroy(eng)
	start := time.tick_now()
	expect_eval_error(t, eng, "for (;;) {}", .Timeout)
	took := time.tick_diff(start, time.tick_now())
	testing.expectf(t, took >= 200 * time.Millisecond && took < 2 * time.Second, "timeout took %v", took)
	// try/catch cannot swallow the stop.
	expect_eval_error(t, eng, "try { while (true) {} } catch (e) { 'caught' }", .Timeout)
	// The next run gets a fresh deadline.
	expect_eval(t, eng, "1", "1")
	expect_eval(t, eng, "function spin() { for (;;) {} }", "undefined")
	result, call_err := engine_call(eng, "spin", []string{})
	defer free_result(result)
	testing.expect(t, call_err == .Timeout, "spin should time out")
}

@(test)
test_catastrophic_regex_times_out :: proc(t: ^testing.T) {
	config := config_default()
	config.timeout_ms = 200
	eng, err := engine_create(config)
	testing.expect(t, err == .None, "engine_create failed")
	defer engine_destroy(eng)
	expect_eval_error(t, eng, "/^(a+)+$/.test('a'.repeat(40) + 'b')", .Timeout)
}

@(test)
test_default_timeout_is_two_seconds :: proc(t: ^testing.T) {
	testing.expect_value(t, config_default().timeout_ms, i64(2000))
	eng := make_engine(t)
	defer engine_destroy(eng)
	engine_set_timeout_ms(eng, 50)
	expect_eval_error(t, eng, "while (1) {}", .Timeout)
}

@(test)
test_memory_limit_stops_allocation :: proc(t: ^testing.T) {
	config := config_default()
	config.memory_limit = 16 << 20
	eng, create_err := engine_create(config)
	testing.expect(t, create_err == .None, "engine_create failed")
	defer engine_destroy(eng)
	expect_eval_error(t, eng, "var a = []; for (;;) a.push(new Array(1000).fill(1.5));", .Out_Of_Memory)
	expect_eval_error(t, eng, "'x'.repeat(64 << 20).length", .Out_Of_Memory)
	// Drop the big array: the engine recovers.
	expect_eval(t, eng, "a = null;", "null")
	expect_eval(t, eng, "[1,2,3].length", "3")
}

@(test)
test_deep_recursion_is_an_error_not_a_crash :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	expect_eval_error(t, eng, "function r(n) { return r(n + 1) + 1; } r(0)", .Exception)
	testing.expect_value(t, engine_last_error_message(eng), "RangeError: Maximum call stack size exceeded")
	expect_eval(t, eng, "2 * 21", "42")
	depth, err := engine_eval_string(eng, "var depth = 0; function e() { depth++; e(); } try { e(); } catch (_) {} depth")
	defer free_result(depth)
	testing.expect(t, err == .None, "depth eval failed")
	depth_n, _ := strconv.parse_int(depth)
	testing.expectf(t, depth_n > 100, "recursion depth %q should exceed 100", depth)
}

@(test)
test_no_host_access :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	globals := "['std','os','print','require','process','fetch','XMLHttpRequest','setTimeout','scriptArgs','Deno','Bun'].filter(k => typeof globalThis[k] !== 'undefined').join(',')"
	expect_eval(t, eng, globals, "")
	// Dynamic import has no module loader behind it.
	result, err := engine_eval_string(eng, "import('os')")
	defer free_result(result)
	testing.expect(t, err != .None || result == "[object Promise]", "import should fail or return a pending promise")
}

Cancel_Box :: struct {
	handle: Cancel_Handle,
}

cancel_thread :: proc(data: rawptr) {
	box := cast(^Cancel_Box)data
	time.sleep(100 * time.Millisecond)
	engine_cancel(box.handle)
}

@(test)
test_cancel_from_another_thread :: proc(t: ^testing.T) {
	config := config_default()
	config.timeout_ms = 30_000
	eng, err := engine_create(config)
	testing.expect(t, err == .None, "engine_create failed")
	defer engine_destroy(eng)
	box := Cancel_Box{handle = engine_cancel_handle(eng)}
	th := thread.create_and_start_with_data(rawptr(&box), cancel_thread)
	start := time.tick_now()
	expect_eval_error(t, eng, "for (;;) {}", .Cancelled)
	testing.expect(t, time.tick_diff(start, time.tick_now()) < 5 * time.Second, "cancel took too long")
	thread.join(th)
	thread.destroy(th)
	// The cancel was used up by that run.
	expect_eval(t, eng, "'ok'", "ok")
}

Move_Box :: struct {
	eng: ^Engine,
	ok:  bool,
}

move_thread :: proc(data: rawptr) {
	box := cast(^Move_Box)data
	box.ok = false
	worker_result, _ := engine_eval_string(box.eng, "where = 'worker';")
	free_result(worker_result)
	depth, derr := engine_eval_string(box.eng, "function d(n) { return n ? d(n - 1) + 1 : 0; } d(100)")
	free_result(depth)
	// Deep but legal recursion works on the new thread stack too.
	box.ok = derr == .None
}

@(test)
test_engine_moves_between_threads :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	expect_eval(t, eng, "var where = 'main';", "undefined")
	box := Move_Box{eng = eng}
	th := thread.create_and_start_with_data(rawptr(&box), move_thread)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, box.ok, "worker thread evals failed")
	expect_eval(t, eng, "where", "worker")
}

@(test)
test_engines_are_independent :: proc(t: ^testing.T) {
	a := make_engine(t)
	defer engine_destroy(a)
	b := make_engine(t)
	defer engine_destroy(b)
	expect_eval(t, a, "var shared = 1;", "undefined")
	expect_eval(t, b, "typeof shared", "undefined")
}

@(test)
test_set_global_string_and_run_jobs :: proc(t: ^testing.T) {
	eng := make_engine(t)
	defer engine_destroy(eng)
	testing.expect(t, engine_set_global_string(eng, "greeting", "héllo\x00world") == .None, "set_global_string failed")
	expect_eval(t, eng, "greeting", "héllo\x00world")
	testing.expect(t, engine_set_global_string(eng, "a\x00b", "x") == .Invalid_Name, "NUL name should be Invalid_Name")
	expect_eval(t, eng, "Promise.resolve().then(() => { globalThis.jobbed = 42; }); 'queued'", "queued")
	testing.expect(t, engine_run_jobs(eng) == .None, "run_jobs failed")
	expect_eval(t, eng, "globalThis.jobbed", "42")
	expect_eval(t, eng, "queueMicrotask(() => { throw new TypeError('job bad'); }); 'queued2'", "queued2")
	testing.expect(t, engine_run_jobs(eng) == .Exception, "throwing job should be Exception")
	testing.expect(t, strings.contains(engine_last_error_message(eng), "job bad"), "job error message")
}

@(test)
test_bytecode_roundtrip_gc_and_memory :: proc(t: ^testing.T) {
	src := "var k = 40; function add(a) { return String(+a + k + 2); } 'loaded'"
	maker := make_engine(t)
	defer engine_destroy(maker)
	full, ferr := engine_compile(maker, src, false)
	defer delete(full)
	testing.expect(t, ferr == .None, "compile full failed")
	stripped, serr := engine_compile(maker, src, true)
	defer delete(stripped)
	testing.expect(t, serr == .None, "compile stripped failed")
	testing.expect(t, len(stripped) < len(full), "stripped bytecode should be smaller")
	// Compiling does not run the code.
	expect_eval(t, maker, "typeof add", "undefined")

	eng := make_engine(t)
	defer engine_destroy(eng)
	loaded, lerr := engine_eval_bytecode(eng, stripped)
	defer free_result(loaded)
	testing.expect(t, lerr == .None, "eval_bytecode failed")
	testing.expect_value(t, loaded, "loaded")
	expect_call(t, eng, "add", []string{"1"}, "43")
	result, rerr := engine_eval_string(eng, "add.toString()")
	defer free_result(result)
	testing.expect(t, rerr == .None, "add.toString failed")
	testing.expect(t, !strings.contains(result, "return"), "stripped code has no source text")

	before := engine_memory_usage(eng)
	testing.expect(t, before.allocated > 0 && before.allocations > 0, "memory usage should be positive")
	expect_eval(t, eng, "var junk = []; for (var i = 0; i < 1000; i++) { var o = {}; o.self = o; junk.push(o); } junk = null;", "null")
	grown := engine_memory_usage(eng).allocated
	engine_gc(eng)
	testing.expectf(t, engine_memory_usage(eng).allocated < grown, "gc should shrink allocated memory")

	// A lower limit makes allocations fail; raising it again recovers.
	engine_set_memory_limit(eng, engine_memory_usage(eng).allocated + 64 * 1024)
	expect_eval_error(t, eng, "var big = []; for (;;) big.push(new Array(1000).fill(1));", .Out_Of_Memory)
	expect_eval(t, eng, "big = null", "null")
	engine_set_memory_limit(eng, 64 << 20)
	expect_call(t, eng, "add", []string{"2"}, "44")

	// Garbage bytecode is an error value, not a crash.
	other := make_engine(t)
	defer engine_destroy(other)
	bad, berr := engine_eval_bytecode(other, []u8{1, 2, 3})
	defer free_result(bad)
	testing.expect(t, berr == .Exception, "garbage bytecode should be Exception")
}
