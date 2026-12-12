#+build !linux
package js

import "core:c"

// QJS_SUPPORTED is false here; engine_create returns Js_Error.Unsupported without
// touching any of these stubs, but the names must exist so the shared engine code
// type-checks for windows_amd64 / darwin_amd64.
QJS_SUPPORTED :: false

fdm_qjs_runtime_new :: proc "c" (_: c.size_t, _: c.size_t, _: Interrupt_Handler, _: rawptr) -> ^JSRuntime { return nil }
fdm_qjs_context_new :: proc "c" (_: ^JSRuntime) -> ^JSContext { return nil }
fdm_qjs_free :: proc "c" (_: ^JSRuntime, _: ^JSContext) {}
fdm_qjs_update_stack_top :: proc "c" (_: ^JSRuntime) {}
fdm_qjs_str_free :: proc "c" (_: ^JSContext, _: cstring) {}
fdm_qjs_eval :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: cstring, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str) -> c.int { return FDM_QJS_THROWN }
fdm_qjs_call :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: [^]Fdm_Qjs_Str, _: c.size_t, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str) -> c.int { return FDM_QJS_THROWN }
fdm_qjs_set_global_string :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: cstring, _: c.size_t, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str) -> c.int { return FDM_QJS_THROWN }
fdm_qjs_run_jobs :: proc "c" (_: ^JSContext, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str) -> c.int { return FDM_QJS_THROWN }
fdm_qjs_run_gc :: proc "c" (_: ^JSRuntime) {}
fdm_qjs_set_memory_limit :: proc "c" (_: ^JSRuntime, _: c.size_t) {}
fdm_qjs_memory_usage :: proc "c" (_: ^JSRuntime, out: ^[6]i64) { out^ = {} }
fdm_qjs_compile :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: cstring, _: c.int, _: ^^u8, _: ^c.size_t, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str) -> c.int { return FDM_QJS_THROWN }
fdm_qjs_buf_free :: proc "c" (_: ^JSContext, _: ^u8) {}
fdm_qjs_eval_bytecode :: proc "c" (_: ^JSContext, _: [^]u8, _: c.size_t, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str, _: ^Fdm_Qjs_Str) -> c.int { return FDM_QJS_THROWN }
