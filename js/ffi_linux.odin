#+build linux
package js

import "core:c"

// QJS_SUPPORTED is true only where libfdm_qjs.a is built (Linux for now); the stub
// file defines it false so engine_create reports Js_Error.Unsupported elsewhere.
QJS_SUPPORTED :: true

foreign import qjs {"lib/libfdm_qjs.a", "system:m"}

// The only declarations that cross into C live here. JSValue never reaches Odin:
// every string/byte buffer is converted at this boundary (see engine.odin).
foreign qjs {
	fdm_qjs_runtime_new :: proc "c" (memory_limit: c.size_t, max_stack: c.size_t, on_interrupt: Interrupt_Handler, opaque: rawptr) -> ^JSRuntime ---
	fdm_qjs_context_new :: proc "c" (rt: ^JSRuntime) -> ^JSContext ---
	fdm_qjs_free :: proc "c" (rt: ^JSRuntime, ctx: ^JSContext) ---
	fdm_qjs_update_stack_top :: proc "c" (rt: ^JSRuntime) ---
	fdm_qjs_str_free :: proc "c" (ctx: ^JSContext, ptr: cstring) ---
	fdm_qjs_eval :: proc "c" (ctx: ^JSContext, src: cstring, len: c.size_t, filename: cstring, out: ^Fdm_Qjs_Str, msg: ^Fdm_Qjs_Str, stack: ^Fdm_Qjs_Str) -> c.int ---
	fdm_qjs_call :: proc "c" (ctx: ^JSContext, name: cstring, name_len: c.size_t, args: [^]Fdm_Qjs_Str, argc: c.size_t, out: ^Fdm_Qjs_Str, msg: ^Fdm_Qjs_Str, stack: ^Fdm_Qjs_Str) -> c.int ---
	fdm_qjs_set_global_string :: proc "c" (ctx: ^JSContext, name: cstring, name_len: c.size_t, value: cstring, value_len: c.size_t, msg: ^Fdm_Qjs_Str, stack: ^Fdm_Qjs_Str) -> c.int ---
	fdm_qjs_run_jobs :: proc "c" (ctx: ^JSContext, msg: ^Fdm_Qjs_Str, stack: ^Fdm_Qjs_Str) -> c.int ---
	fdm_qjs_run_gc :: proc "c" (rt: ^JSRuntime) ---
	fdm_qjs_set_memory_limit :: proc "c" (rt: ^JSRuntime, limit: c.size_t) ---
	fdm_qjs_memory_usage :: proc "c" (rt: ^JSRuntime, out: ^[6]i64) ---
	fdm_qjs_compile :: proc "c" (ctx: ^JSContext, src: cstring, len: c.size_t, filename: cstring, strip_flag: c.int, buf: ^^u8, buf_len: ^c.size_t, msg: ^Fdm_Qjs_Str, stack: ^Fdm_Qjs_Str) -> c.int ---
	fdm_qjs_buf_free :: proc "c" (ctx: ^JSContext, buf: ^u8) ---
	fdm_qjs_eval_bytecode :: proc "c" (ctx: ^JSContext, buf: [^]u8, len: c.size_t, out: ^Fdm_Qjs_Str, msg: ^Fdm_Qjs_Str, stack: ^Fdm_Qjs_Str) -> c.int ---
}
