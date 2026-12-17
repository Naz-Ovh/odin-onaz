package js

// Typed JS values (D3). A Value is an opaque index into a per-context C table
// that owns the duplicated JSValue; Odin code never holds a JSValue and never
// touches a refcount. The zero Value is invalid (kind reports .Undefined and
// every getter takes its zero path). Freeing a Value with value_free (or
// letting the engine die) drops the table's reference exactly once; reading
// a freed handle yields undefined in C instead of crashing.
//
// Exceptions raised by property/index access land in the engine's last-error
// slots like eval does (engine_last_error_message/stack), and the proc
// returns .Exception with the zero Value. Scalar getters that cannot convert
// return the zero value plus .Invalid_Argument (as_* family) or coerce like
// JS does (to_* family).

import "core:c"

// Value_Kind mirrors the C kind codes in shim.c kind_of. The zero Value reads
// as .Undefined because handle 0 is invalid and C maps it to undefined.
Value_Kind :: enum {
	Undefined,
	Null,
	Bool,
	Number,
	String,
	Object,
	Function,
	Array,
	Exception,
	Other,
}

// One JS value owned by an engine's handle table. Copyable by value; the
// engine pointer only routes the call, ownership is the handle itself.
Value :: struct {
	eng:    ^Engine,
	handle: u32,
}

// value_new_undefined builds an undefined value on eng.
@(require_results)
value_new_undefined :: proc(eng: ^Engine) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	h := onaz_qjs_handle_new_undefined(eng.ctx)
	if h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = h}, .None
}

// value_new_null builds a null value on eng.
@(require_results)
value_new_null :: proc(eng: ^Engine) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	h := onaz_qjs_handle_new_null(eng.ctx)
	if h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = h}, .None
}

// value_new_bool builds a boolean value on eng.
@(require_results)
value_new_bool :: proc(eng: ^Engine, b: bool) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	h := onaz_qjs_handle_new_bool(eng.ctx, c.int(1 if b else 0))
	if h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = h}, .None
}

// value_new_number builds a number value on eng.
@(require_results)
value_new_number :: proc(eng: ^Engine, n: f64) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	h := onaz_qjs_handle_new_number(eng.ctx, n)
	if h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = h}, .None
}

// value_new_string copies s (embedded NULs preserved) into a string value.
@(require_results)
value_new_string :: proc(eng: ^Engine, s: string) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	h := onaz_qjs_handle_new_string(eng.ctx, cast(cstring)raw_data(s), c.size_t(len(s)))
	if h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = h}, .None
}

// value_new_object builds an empty object on eng.
@(require_results)
value_new_object :: proc(eng: ^Engine) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	h := onaz_qjs_handle_new_object(eng.ctx)
	if h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = h}, .None
}

// value_new_array builds an empty array on eng.
@(require_results)
value_new_array :: proc(eng: ^Engine) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	h := onaz_qjs_handle_new_array(eng.ctx)
	if h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = h}, .None
}

// value_free drops the table's reference. Safe on the zero Value, on nil
// engines, and twice (the second free is a C no-op). After free the handle
// reads as undefined.
value_free :: proc(v: Value) {
	if v.eng != nil && v.eng.ctx != nil && v.handle != 0 {
		onaz_qjs_handle_free(v.eng.ctx, v.handle)
	}
}

// value_kind reports what the value is. The zero Value is .Undefined.
value_kind :: proc(v: Value) -> Value_Kind {
	if v.eng == nil || v.eng.ctx == nil || v.handle == 0 {
		return .Undefined
	}
	switch onaz_qjs_handle_kind(v.eng.ctx, v.handle) {
	case 0:
		return .Undefined
	case 1:
		return .Null
	case 2:
		return .Bool
	case 3:
		return .Number
	case 4:
		return .String
	case 5:
		return .Object
	case 6:
		return .Function
	case 7:
		return .Array
	case 8:
		return .Exception
	case:
		return .Other
	}
}

// value_is_valid is true for a handle that still refers to a live value on a
// live engine. It is kind-based: a freed handle reads undefined, and so does
// a genuine undefined, so prefer freeing explicitly and zeroing the Value.
value_is_valid :: proc(v: Value) -> bool {
	return v.eng != nil && v.eng.ctx != nil && v.handle != 0
}

// value_to_bool coerces like JS Boolean(v) (JS_ToBool).
@(require_results)
value_to_bool :: proc(v: Value) -> (bool, Js_Error) {
	if !value_is_valid(v) {
		return false, .None
	}
	out: c.int
	if onaz_qjs_handle_to_bool(v.eng.ctx, v.handle, &out) != 0 {
		return false, .Exception
	}
	return out != 0, .None
}

// value_to_number coerces like JS Number(v) (JS_ToFloat64).
@(require_results)
value_to_number :: proc(v: Value) -> (f64, Js_Error) {
	if !value_is_valid(v) {
		return 0, .None
	}
	out: f64
	if onaz_qjs_handle_to_number(v.eng.ctx, v.handle, &out) != 0 {
		return 0, .Exception
	}
	return out, .None
}

// value_to_string coerces like JS String(v); the result is caller-owned
// (free with the allocator given, like engine_eval results).
@(require_results)
value_to_string :: proc(v: Value, allocator := context.allocator) -> (string, Js_Error) {
	if !value_is_valid(v) {
		return "", .None
	}
	eng := v.eng
	clear_last_errors(eng)
	out, msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_handle_to_string(eng.ctx, v.handle, &out, &msg, &stack)
	result, err := run_finish(eng, code, out, msg, stack, allocator)
	return result, err
}

// value_as_string reads a string without coercion; .Invalid_Argument when the
// value is not a string. The result is caller-owned.
@(require_results)
value_as_string :: proc(v: Value, allocator := context.allocator) -> (string, Js_Error) {
	if !value_is_valid(v) {
		return "", .Invalid_Argument
	}
	eng := v.eng
	out: Onaz_Qjs_Str
	if onaz_qjs_handle_as_string(eng.ctx, v.handle, &out) != 0 {
		return "", .Invalid_Argument
	}
	return take_qjs_string(eng, out, allocator), .None
}

// value_as_number reads a number without coercion; .Invalid_Argument when the
// value is not a number.
@(require_results)
value_as_number :: proc(v: Value) -> (f64, Js_Error) {
	if !value_is_valid(v) {
		return 0, .Invalid_Argument
	}
	out: f64
	if onaz_qjs_handle_as_number(v.eng.ctx, v.handle, &out) != 0 {
		return 0, .Invalid_Argument
	}
	return out, .None
}

// value_as_bool reads a boolean without coercion; .Invalid_Argument when the
// value is not a boolean.
@(require_results)
value_as_bool :: proc(v: Value) -> (bool, Js_Error) {
	if value_kind(v) != .Bool {
		return false, .Invalid_Argument
	}
	b, err := value_to_bool(v)
	if err != .None {
		return false, err
	}
	return b, .None
}

// value_length is JS length of an array or array-like; .Invalid_Argument on
// failure to read.
@(require_results)
value_length :: proc(v: Value) -> (i64, Js_Error) {
	if !value_is_valid(v) {
		return 0, .Invalid_Argument
	}
	out: i64
	if onaz_qjs_handle_length(v.eng.ctx, v.handle, &out) != 0 {
		return 0, .Invalid_Argument
	}
	return out, .None
}

// value_get_prop reads obj[prop] as a new owned Value. A throwing getter
// returns .Exception with the message in the engine's last-error slots.
@(require_results)
value_get_prop :: proc(v: Value, prop: string) -> (Value, Js_Error) {
	if !value_is_valid(v) {
		return {}, .Invalid_Argument
	}
	eng := v.eng
	clear_last_errors(eng)
	out_h: u32
	msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_handle_get_prop(eng.ctx, v.handle, cast(cstring)raw_data(prop), c.size_t(len(prop)), &out_h, &msg, &stack)
	if err := finish_value_op(eng, code, msg, stack); err != .None {
		return {}, err
	}
	if out_h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = out_h}, .None
}

// value_get_index reads obj[idx] as a new owned Value.
@(require_results)
value_get_index :: proc(v: Value, idx: u32) -> (Value, Js_Error) {
	if !value_is_valid(v) {
		return {}, .Invalid_Argument
	}
	eng := v.eng
	clear_last_errors(eng)
	out_h: u32
	msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_handle_get_index(eng.ctx, v.handle, idx, &out_h, &msg, &stack)
	if err := finish_value_op(eng, code, msg, stack); err != .None {
		return {}, err
	}
	if out_h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = out_h}, .None
}

// value_set_prop sets obj[prop] = value (the value handle stays owned by the
// caller; C dups it into the object). A throwing setter returns .Exception.
@(require_results)
value_set_prop :: proc(v: Value, prop: string, value: Value) -> Js_Error {
	if !value_is_valid(v) || !value_is_valid(value) || v.eng != value.eng {
		return .Invalid_Argument
	}
	eng := v.eng
	clear_last_errors(eng)
	msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_handle_set_prop(eng.ctx, v.handle, cast(cstring)raw_data(prop), c.size_t(len(prop)), value.handle, &msg, &stack)
	return finish_value_op(eng, code, msg, stack)
}

// value_set_index sets obj[idx] = value.
@(require_results)
value_set_index :: proc(v: Value, idx: u32, value: Value) -> Js_Error {
	if !value_is_valid(v) || !value_is_valid(value) || v.eng != value.eng {
		return .Invalid_Argument
	}
	eng := v.eng
	clear_last_errors(eng)
	msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_handle_set_index(eng.ctx, v.handle, idx, value.handle, &msg, &stack)
	return finish_value_op(eng, code, msg, stack)
}

// engine_set_global_value installs v as globalThis[name] (v stays owned by
// the caller). A throwing setter returns .Exception.
@(require_results)
engine_set_global_value :: proc(eng: ^Engine, name: string, v: Value) -> Js_Error {
	if eng == nil || eng.ctx == nil {
		return .Invalid_Argument
	}
	if v.eng != eng || !value_is_valid(v) {
		return .Invalid_Argument
	}
	if has_nul(name) {
		return .Invalid_Name
	}
	clear_last_errors(eng)
	msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_set_global_handle(eng.ctx, cast(cstring)raw_data(name), c.size_t(len(name)), v.handle, &msg, &stack)
	return finish_value_op(eng, code, msg, stack)
}

// engine_eval_value runs source and returns the completion value as an owned
// Value (no String coercion), under the same limits as engine_eval_string.
@(require_results)
engine_eval_value :: proc(eng: ^Engine, source: string) -> (Value, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return {}, .Invalid_Argument
	}
	src, serr := make_nul_terminated(raw_data(source), len(source), eng.allocator)
	if serr != .None {
		return {}, serr
	}
	defer delete(src, eng.allocator)
	run_begin(eng)
	out_h: u32
	msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_eval_handle(eng.ctx, cast(cstring)&src[0], c.size_t(len(source)), EVAL_FILENAME, &out_h, &msg, &stack)
	if err := finish_run(eng, code, msg, stack); err != .None {
		return {}, err
	}
	if out_h == 0 {
		return {}, .Out_Of_Memory
	}
	return Value{eng = eng, handle = out_h}, .None
}

// finish_value_op turns a shim code (no result string) into a Js_Error and
// lands msg/stack in the engine, mirroring run_finish without a result.
finish_value_op :: proc(eng: ^Engine, code: c.int, msg: Onaz_Qjs_Str, stack: Onaz_Qjs_Str) -> Js_Error {
	eng.last_message = take_qjs_string(eng, msg, eng.allocator)
	eng.last_stack = take_qjs_string(eng, stack, eng.allocator)
	switch code {
	case ONAZ_QJS_OK:
		clear_last_errors(eng)
		return .None
	case ONAZ_QJS_OUT_OF_MEMORY:
		return .Out_Of_Memory
	case:
		return .Exception
	}
}

// finish_run is finish_value_op for a run that already went through
// run_begin (deadline/stop state lives in the guard).
finish_run :: proc(eng: ^Engine, code: c.int, msg: Onaz_Qjs_Str, stack: Onaz_Qjs_Str) -> Js_Error {
	guard := eng.guard
	stopped := guard.stopped
	guard.has_deadline = false
	guard.stopped = .None
	eng.last_message = take_qjs_string(eng, msg, eng.allocator)
	eng.last_stack = take_qjs_string(eng, stack, eng.allocator)
	switch code {
	case ONAZ_QJS_OK:
		clear_last_errors(eng)
		return .None
	case:
		if stopped == .Timeout {
			return .Timeout
		}
		if stopped == .Cancelled {
			return .Cancelled
		}
		switch code {
		case ONAZ_QJS_OUT_OF_MEMORY:
			return .Out_Of_Memory
		case ONAZ_QJS_NOT_FUNCTION:
			return .Not_A_Function
		case:
			return .Exception
		}
	}
}
