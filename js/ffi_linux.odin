#+build linux
package js

import "core:c"

// QJS_SUPPORTED is true only where libonaz_qjs.a is built (Linux for now); the stub
// file defines it false so engine_create reports Js_Error.Unsupported elsewhere.
QJS_SUPPORTED :: true

foreign import qjs {"lib/libonaz_qjs.a", "system:m"}

// The only declarations that cross into C live here. JSValue never reaches Odin:
// every string/byte buffer is converted at this boundary (see engine.odin).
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
}
