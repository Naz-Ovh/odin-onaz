#+build !linux
package js

import "core:c"

// QJS_SUPPORTED is false here; engine_create returns Js_Error.Unsupported without
// touching any of these stubs, but the names must exist so the shared engine code
// type-checks for windows_amd64 / darwin_amd64.
QJS_SUPPORTED :: false

onaz_qjs_runtime_new :: proc "c" (_: c.size_t, _: c.size_t, _: Interrupt_Handler, _: rawptr) -> ^JSRuntime { return nil }
onaz_qjs_context_new :: proc "c" (_: ^JSRuntime) -> ^JSContext { return nil }
onaz_qjs_free :: proc "c" (_: ^JSRuntime, _: ^JSContext) {}
onaz_qjs_update_stack_top :: proc "c" (_: ^JSRuntime) {}
onaz_qjs_str_free :: proc "c" (_: ^JSContext, _: cstring) {}
onaz_qjs_eval :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: cstring, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_call :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: [^]Onaz_Qjs_Str, _: c.size_t, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_set_global_string :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: cstring, _: c.size_t, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_run_jobs :: proc "c" (_: ^JSContext, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_run_gc :: proc "c" (_: ^JSRuntime) {}
onaz_qjs_set_memory_limit :: proc "c" (_: ^JSRuntime, _: c.size_t) {}
onaz_qjs_memory_usage :: proc "c" (_: ^JSRuntime, out: ^[6]i64) { out^ = {} }
onaz_qjs_compile :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: cstring, _: c.int, _: ^^u8, _: ^c.size_t, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_buf_free :: proc "c" (_: ^JSContext, _: ^u8) {}
onaz_qjs_eval_bytecode :: proc "c" (_: ^JSContext, _: [^]u8, _: c.size_t, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
