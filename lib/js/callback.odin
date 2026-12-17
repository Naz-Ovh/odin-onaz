package js

// Host callbacks (D3): JS calls registered Odin procs. QuickJS invokes a C
// closure (see c/shim.c host_trampoline), whose opaque is a Host_Record
// {dispatch, host} allocated by the shim; host is the Host_Fn record this
// package allocated. The dispatch is host_dispatch below, a "c" proc QuickJS
// reaches through the trampoline. It restores the Odin context, converts
// argv to typed Values on the owning engine, calls the user's Host_Proc,
// and converts its Host_Result through the onaz_qjs_ret_* builders. A
// Host_Proc error result becomes a JS exception (throw string / TypeError).
//
// Ownership: argument handles passed to the Host_Proc are owned by the
// dispatch for the duration of the call; the proc must not free them (the
// dispatch frees every argument handle after the proc returns). A handle a
// proc returns stays owned by the proc's caller; the dispatch dups it into
// the return slot. Registration records live in the engine until destroy.
//
// The Host_Proc runs on the thread driving the engine, inside a JS run; it
// must not re-enter engine entry points on the same engine.

import "base:runtime"
import "core:c"

// Host_Proc is the Odin side of a JS-callable function. eng is the engine
// the call arrived on, args are typed values owned by the dispatch (never
// freed by the proc), and user is the opaque pointer from registration.
Host_Proc :: proc "odin" (eng: ^Engine, args: []Value, user: rawptr) -> Host_Result

// Host_Result is what a Host_Proc hands back. kind selects the payload JS
// receives; the zero value is undefined. Build results with return_*.
Host_Result :: struct {
	kind:          Host_Result_Kind,
	value:         Value,
	number:        f64,
	boolean:       bool,
	text:          string,
	throw_message: string,
	throw_type:    string,
}

// Host_Result_Kind selects which Host_Result payload JS receives.
Host_Result_Kind :: enum {
	Undefined,
	Null,
	Bool,
	Number,
	String,
	Value_Handle,
	Throw_String,
	Throw_Type,
}

// Host_Fn is one registration: the proc, its user pointer, its owning
// engine, the registrant's context (restored for every call, so the
// handler sees the caller's allocator and logger), and the next record
// (engines keep a newest-first list so destroy frees every record
// exactly once).
Host_Fn :: struct {
	handler: Host_Proc,
	user: rawptr,
	eng:  ^Engine,
	next: ^Host_Fn,
	saved_context: runtime.Context,
}

// Dispatch_Proc is the C trampoline's target in Odin terms: int fn(ctx,
// host, argc, argv, pret). pret is an opaque JSValue slot in C; Odin writes
// it only through the ret_* builders and never sizes it. QuickJS is in
// callbacks only via the shim; this proc is entered from C so it is "c".
Dispatch_Proc :: proc "c" (ctx: ^JSContext, host: rawptr, argc: c.int, argv: rawptr, pret: rawptr) -> c.int

// host_dispatch converts argv to Values, calls the user proc, converts the
// result back, and frees the argument handles. It is entered from C with no
// Odin context, so it restores the context captured when the proc was
// registered (JS runs synchronously on the registrant's thread). host is
// the ^Host_Fn record; its eng field is the owning engine.
host_dispatch :: proc "c" (ctx: ^JSContext, host: rawptr, argc: c.int, argv: rawptr, pret: rawptr) -> c.int {
	if host == nil {
		return 1
	}
	record := cast(^Host_Fn)host
	context = record.saved_context
	eng := record.eng
	if eng == nil || eng.ctx == nil {
		return 1
	}
	n := int(argc)
	if n < 0 {
		n = 0
	}
	args := make([]Value, n, eng.allocator)
	if args == nil && n > 0 {
		return 1
	}
	defer delete(args, eng.allocator)
	for i in 0 ..< n {
		h := onaz_qjs_handle_from_arg(ctx, c.int(i), argv, argc)
		args[i] = Value{eng = eng, handle = h}
	}
	result := record.handler(eng, args, record.user)
	rc := apply_host_result(eng, result, pret)
	for a in args {
		value_free(a)
	}
	return rc
}

// apply_host_result converts a Host_Result into the C pret slot.
apply_host_result :: proc(eng: ^Engine, result: Host_Result, pret: rawptr) -> c.int {
	ctx := eng.ctx
	switch result.kind {
	case .Undefined:
		return onaz_qjs_ret_undefined(pret)
	case .Null:
		return onaz_qjs_ret_null(pret)
	case .Bool:
		return onaz_qjs_ret_bool(ctx, c.int(1 if result.boolean else 0), pret)
	case .Number:
		return onaz_qjs_ret_number(ctx, result.number, pret)
	case .String:
		return onaz_qjs_ret_string(ctx, cast(cstring)raw_data(result.text), c.size_t(len(result.text)), pret)
	case .Value_Handle:
		if result.value.eng != eng || !value_is_valid(result.value) {
			msg := "host callback returned a value from another engine"
			return onaz_qjs_ret_throw_type(ctx, cast(cstring)raw_data(msg), c.size_t(len(msg)), pret)
		}
		return onaz_qjs_ret_handle(ctx, result.value.handle, pret)
	case .Throw_String:
		return onaz_qjs_ret_throw(ctx, cast(cstring)raw_data(result.throw_message), c.size_t(len(result.throw_message)), pret)
	case .Throw_Type:
		return onaz_qjs_ret_throw_type(ctx, cast(cstring)raw_data(result.throw_type), c.size_t(len(result.throw_type)), pret)
	case:
		return onaz_qjs_ret_undefined(pret)
	}
}

// return_undefined builds an undefined Host_Result.
return_undefined :: proc() -> Host_Result {
	return Host_Result{kind = .Undefined}
}

// return_null builds a null Host_Result.
return_null :: proc() -> Host_Result {
	return Host_Result{kind = .Null}
}

// return_bool builds a boolean Host_Result.
return_bool :: proc(b: bool) -> Host_Result {
	return Host_Result{kind = .Bool, boolean = b}
}

// return_number builds a number Host_Result.
return_number :: proc(n: f64) -> Host_Result {
	return Host_Result{kind = .Number, number = n}
}

// return_string builds a string Host_Result over borrowed bytes (JS copies on
// the dispatch, after the proc returns: the bytes must stay valid until then,
// so do not free a temp string in a defer inside the proc).
return_string :: proc(s: string) -> Host_Result {
	return Host_Result{kind = .String, text = s}
}

// return_value returns an existing Value (must belong to the engine the
// call arrived on; the dispatch dups it into the return slot).
return_value :: proc(v: Value) -> Host_Result {
	return Host_Result{kind = .Value_Handle, value = v}
}

// return_throw makes JS throw the string s.
return_throw :: proc(s: string) -> Host_Result {
	return Host_Result{kind = .Throw_String, throw_message = s}
}

// return_throw_type makes JS throw a TypeError with message s.
return_throw_type :: proc(s: string) -> Host_Result {
	return Host_Result{kind = .Throw_Type, throw_type = s}
}

// engine_set_global_function installs fn as globalThis[name] with JS arity
// length and passes user through unchanged. The registration record is
// owned by the engine and freed in engine_destroy.
@(require_results)
engine_set_global_function :: proc(eng: ^Engine, name: string, fn: Host_Proc, user: rawptr = nil, length: int = 0) -> Js_Error {
	if eng == nil || eng.ctx == nil {
		return .Invalid_Argument
	}
	if fn == nil {
		return .Invalid_Argument
	}
	if has_nul(name) {
		return .Invalid_Name
	}
	host := new(Host_Fn, eng.allocator)
	if host == nil {
		return .Allocation_Failed
	}
	host.handler = fn
	host.user = user
	host.eng = eng
	host.saved_context = context
	host.next = eng.hosts
	run_begin(eng)
	msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_set_global_function(eng.ctx, cast(cstring)raw_data(name), c.size_t(len(name)), rawptr(host_dispatch), rawptr(host), c.int(length), &msg, &stack)
	err := finish_run(eng, code, msg, stack)
	if err != .None {
		if eng.hosts == host {
			eng.hosts = host.next
		}
		free(host, eng.allocator)
		return err
	}
	eng.hosts = host
	return .None
}
