#+build windows
package js

import "core:c"

// QJS_SUPPORTED is true only where libonaz_qjs.lib is built (see build_lib.ps1
// and the owner runbook in README.md); the stub file defines it false so
// engine_create reports Js_Error.Unsupported on targets with no archive.
QJS_SUPPORTED :: true

// MSVC library built by build_lib.ps1: same pinned quickjs-ng 0.17.0 sources
// plus c/shim.c, compiled with /O2 /MD (matching Odin's default CRT) by cl or
// clang-cl and archived with lib.exe. See README.md "Windows" for flags.
foreign import qjs {"lib/libonaz_qjs.lib"}

// The only declarations that cross into C live here. JSValue never reaches Odin:
// every string/byte buffer is converted at this boundary (see engine.odin,
// value.odin, callback.odin). Typed handles are plain u32 table indices.
foreign qjs {
	onaz_qjs_runtime_new :: proc "c" (memory_limit: c.size_t, max_stack: c.size_t, on_interrupt: Interrupt_Handler, opaque: rawptr) -> ^JSRuntime ---
	onaz_qjs_context_new :: proc "c" (rt: ^JSRuntime) -> ^JSContext ---
	onaz_qjs_free :: proc "c" (rt: ^JSRuntime, ctx: ^JSContext) ---
	onaz_qjs_update_stack_top :: proc "c" (rt: ^JSRuntime) ---
	onaz_qjs_str_free :: proc "c" (ctx: ^JSContext, ptr: cstring) ---
	onaz_qjs_eval :: proc "c" (ctx: ^JSContext, src: cstring, len: c.size_t, filename: cstring, out: ^Onaz_Qjs_Str, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_call :: proc "c" (ctx: ^JSContext, name: cstring, name_len: c.size_t, args: [^]Onaz_Qjs_Str, argc: c.size_t, out: ^Onaz_Qjs_Str, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_set_global_string :: proc "c" (ctx: ^JSContext, name: cstring, name_len: c.size_t, value: cstring, value_len: c.size_t, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_run_jobs :: proc "c" (ctx: ^JSContext, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_run_gc :: proc "c" (rt: ^JSRuntime) ---
	onaz_qjs_set_memory_limit :: proc "c" (rt: ^JSRuntime, limit: c.size_t) ---
	onaz_qjs_memory_usage :: proc "c" (rt: ^JSRuntime, out: ^[6]i64) ---
	onaz_qjs_compile :: proc "c" (ctx: ^JSContext, src: cstring, len: c.size_t, filename: cstring, strip_flag: c.int, buf: ^^u8, buf_len: ^c.size_t, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_buf_free :: proc "c" (ctx: ^JSContext, buf: ^u8) ---
	onaz_qjs_eval_bytecode :: proc "c" (ctx: ^JSContext, buf: [^]u8, len: c.size_t, out: ^Onaz_Qjs_Str, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---

	// Typed values and host callbacks (value.odin, callback.odin).
	onaz_qjs_set_global_function :: proc "c" (ctx: ^JSContext, name: cstring, name_len: c.size_t, fn: rawptr, host: rawptr, length: c.int, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_ret_undefined :: proc "c" (pret: rawptr) -> c.int ---
	onaz_qjs_ret_null :: proc "c" (pret: rawptr) -> c.int ---
	onaz_qjs_ret_bool :: proc "c" (ctx: ^JSContext, v: c.int, pret: rawptr) -> c.int ---
	onaz_qjs_ret_number :: proc "c" (ctx: ^JSContext, v: f64, pret: rawptr) -> c.int ---
	onaz_qjs_ret_string :: proc "c" (ctx: ^JSContext, s: cstring, len: c.size_t, pret: rawptr) -> c.int ---
	onaz_qjs_ret_handle :: proc "c" (ctx: ^JSContext, h: u32, pret: rawptr) -> c.int ---
	onaz_qjs_ret_throw :: proc "c" (ctx: ^JSContext, s: cstring, len: c.size_t, pret: rawptr) -> c.int ---
	onaz_qjs_ret_throw_type :: proc "c" (ctx: ^JSContext, s: cstring, len: c.size_t, pret: rawptr) -> c.int ---
	onaz_qjs_handle_new_undefined :: proc "c" (ctx: ^JSContext) -> u32 ---
	onaz_qjs_handle_new_null :: proc "c" (ctx: ^JSContext) -> u32 ---
	onaz_qjs_handle_new_bool :: proc "c" (ctx: ^JSContext, v: c.int) -> u32 ---
	onaz_qjs_handle_new_number :: proc "c" (ctx: ^JSContext, v: f64) -> u32 ---
	onaz_qjs_handle_new_string :: proc "c" (ctx: ^JSContext, s: cstring, len: c.size_t) -> u32 ---
	onaz_qjs_handle_new_object :: proc "c" (ctx: ^JSContext) -> u32 ---
	onaz_qjs_handle_new_array :: proc "c" (ctx: ^JSContext) -> u32 ---
	onaz_qjs_handle_free :: proc "c" (ctx: ^JSContext, h: u32) ---
	onaz_qjs_handle_kind :: proc "c" (ctx: ^JSContext, h: u32) -> c.int ---
	onaz_qjs_handle_to_bool :: proc "c" (ctx: ^JSContext, h: u32, out: ^c.int) -> c.int ---
	onaz_qjs_handle_to_number :: proc "c" (ctx: ^JSContext, h: u32, out: ^f64) -> c.int ---
	onaz_qjs_handle_to_string :: proc "c" (ctx: ^JSContext, h: u32, out: ^Onaz_Qjs_Str, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_handle_as_string :: proc "c" (ctx: ^JSContext, h: u32, out: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_handle_as_number :: proc "c" (ctx: ^JSContext, h: u32, out: ^f64) -> c.int ---
	onaz_qjs_handle_length :: proc "c" (ctx: ^JSContext, h: u32, out: ^i64) -> c.int ---
	onaz_qjs_handle_get_prop :: proc "c" (ctx: ^JSContext, h: u32, prop: cstring, prop_len: c.size_t, out: ^u32, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_handle_get_index :: proc "c" (ctx: ^JSContext, h: u32, idx: u32, out: ^u32, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_handle_set_prop :: proc "c" (ctx: ^JSContext, h: u32, prop: cstring, prop_len: c.size_t, value: u32, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_handle_set_index :: proc "c" (ctx: ^JSContext, h: u32, idx: u32, value: u32, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_set_global_handle :: proc "c" (ctx: ^JSContext, name: cstring, name_len: c.size_t, value: u32, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
	onaz_qjs_handle_from_arg :: proc "c" (ctx: ^JSContext, idx: c.int, argv: rawptr, argc: c.int) -> u32 ---
	onaz_qjs_eval_handle :: proc "c" (ctx: ^JSContext, src: cstring, len: c.size_t, filename: cstring, out: ^u32, msg: ^Onaz_Qjs_Str, stack: ^Onaz_Qjs_Str) -> c.int ---
}
