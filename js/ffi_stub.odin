#+build !linux
#+build !windows
#+build !darwin
package js

import "core:c"

// QJS_SUPPORTED is false here; engine_create returns Js_Error.Unsupported without
// touching any of these stubs, but the names must exist so the shared engine,
// value and callback code type-checks for every target.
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

onaz_qjs_set_global_function :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: rawptr, _: rawptr, _: c.int, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_ret_undefined :: proc "c" (_: rawptr) -> c.int { return 1 }
onaz_qjs_ret_null :: proc "c" (_: rawptr) -> c.int { return 1 }
onaz_qjs_ret_bool :: proc "c" (_: ^JSContext, _: c.int, _: rawptr) -> c.int { return 1 }
onaz_qjs_ret_number :: proc "c" (_: ^JSContext, _: f64, _: rawptr) -> c.int { return 1 }
onaz_qjs_ret_string :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: rawptr) -> c.int { return 1 }
onaz_qjs_ret_handle :: proc "c" (_: ^JSContext, _: u32, _: rawptr) -> c.int { return 1 }
onaz_qjs_ret_throw :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: rawptr) -> c.int { return 1 }
onaz_qjs_ret_throw_type :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: rawptr) -> c.int { return 1 }
onaz_qjs_handle_new_undefined :: proc "c" (_: ^JSContext) -> u32 { return 0 }
onaz_qjs_handle_new_null :: proc "c" (_: ^JSContext) -> u32 { return 0 }
onaz_qjs_handle_new_bool :: proc "c" (_: ^JSContext, _: c.int) -> u32 { return 0 }
onaz_qjs_handle_new_number :: proc "c" (_: ^JSContext, _: f64) -> u32 { return 0 }
onaz_qjs_handle_new_string :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t) -> u32 { return 0 }
onaz_qjs_handle_new_object :: proc "c" (_: ^JSContext) -> u32 { return 0 }
onaz_qjs_handle_new_array :: proc "c" (_: ^JSContext) -> u32 { return 0 }
onaz_qjs_handle_free :: proc "c" (_: ^JSContext, _: u32) {}
onaz_qjs_handle_kind :: proc "c" (_: ^JSContext, _: u32) -> c.int { return 0 }
onaz_qjs_handle_to_bool :: proc "c" (_: ^JSContext, _: u32, _: ^c.int) -> c.int { return 1 }
onaz_qjs_handle_to_number :: proc "c" (_: ^JSContext, _: u32, _: ^f64) -> c.int { return 1 }
onaz_qjs_handle_to_string :: proc "c" (_: ^JSContext, _: u32, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_handle_as_string :: proc "c" (_: ^JSContext, _: u32, _: ^Onaz_Qjs_Str) -> c.int { return -1 }
onaz_qjs_handle_as_number :: proc "c" (_: ^JSContext, _: u32, _: ^f64) -> c.int { return 1 }
onaz_qjs_handle_length :: proc "c" (_: ^JSContext, _: u32, _: ^i64) -> c.int { return 1 }
onaz_qjs_handle_get_prop :: proc "c" (_: ^JSContext, _: u32, _: cstring, _: c.size_t, _: ^u32, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_handle_get_index :: proc "c" (_: ^JSContext, _: u32, _: u32, _: ^u32, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_handle_set_prop :: proc "c" (_: ^JSContext, _: u32, _: cstring, _: c.size_t, _: u32, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_handle_set_index :: proc "c" (_: ^JSContext, _: u32, _: u32, _: u32, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_set_global_handle :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: u32, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
onaz_qjs_handle_from_arg :: proc "c" (_: ^JSContext, _: c.int, _: rawptr, _: c.int) -> u32 { return 0 }
onaz_qjs_eval_handle :: proc "c" (_: ^JSContext, _: cstring, _: c.size_t, _: cstring, _: ^u32, _: ^Onaz_Qjs_Str, _: ^Onaz_Qjs_Str) -> c.int { return ONAZ_QJS_THROWN }
