package js

// QuickJS-ng (quickjs-ng 0.17.0) wrapper: one sandboxed runtime + context per Engine,
// Scripts get ECMAScript globals only: no std/os modules, files, network or timers
// (see c/shim.c).
//
// Ownership: strings and byte slices returned by eval/call/compile are allocated with
// the caller-supplied allocator and freed by the caller (delete with that allocator).
// The last-error message/stack belong to the engine and stay valid until the next run
// or engine_destroy. All C-owned buffers are copied here and freed via the shim.

import "base:intrinsics"
import "core:c"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"

// Opaque C handles; QuickJS JSValue never crosses into Odin (shim owns it in C).
JSRuntime :: struct {}
JSContext :: struct {}

// A UTF-8 string viewed by C. ptr is not NUL-terminated for arguments; strings the
// shim hands back come from JS_ToCStringLen and are freed with onaz_qjs_str_free.
Onaz_Qjs_Str :: struct {
	ptr: cstring,
	len:  c.size_t,
}

// JSInterruptHandler: a non-zero return stops the running script with an uncatchable error.
Interrupt_Handler :: proc "c" (rt: ^JSRuntime, opaque: rawptr) -> c.int

// Return codes shared with c/shim.c.
ONAZ_QJS_OK :: c.int(0)
ONAZ_QJS_THROWN :: c.int(1)
ONAZ_QJS_OUT_OF_MEMORY :: c.int(2)
ONAZ_QJS_NOT_FUNCTION :: c.int(3)

// Default limits.
DEFAULT_MEMORY_LIMIT :: 128 << 20
DEFAULT_MAX_STACK :: 512 << 10
DEFAULT_TIMEOUT_MS :: i64(2000)
// Largest timeout that cannot overflow a Duration when converted to nanoseconds.
MAX_TIMEOUT_MS :: i64(4_000_000_000_000)

EVAL_FILENAME :: cstring("<onaz>")

// Resource limits of one Engine. The zero value is valid: every zero field takes its
// default. A negative timeout_ms disables the wall-clock limit.
Config :: struct {
	memory_limit:  uint, // heap limit in bytes (QuickJS accounting)
	max_stack_size: uint, // JS stack limit in bytes, from where each run starts
	timeout_ms:    i64,  // wall-clock limit of one eval/call/run_jobs, milliseconds
}

// Why a run did not produce a value. Exception details are in
// engine_last_error_message / engine_last_error_stack after such a return.
Js_Error :: enum {
	None,
	Init,
	Exception,
	Timeout,
	Cancelled,
	Out_Of_Memory,
	Not_A_Function,
	Invalid_Name,
	Invalid_Argument,
	Allocation_Failed,
	Unsupported,
}

// Heap statistics (JS_ComputeMemoryUsage), in bytes unless noted.
Memory_Usage :: struct {
	allocated:       uint, // everything QuickJS allocated (memory_limit compares to this)
	allocations:     uint, // number of live allocations
	used:            uint, // bytes attributed to objects, strings, functions, shapes, atoms
	bytecode:        uint, // bytecode of all live functions
	source_and_debug: uint, // function source text and debug info of all live functions
	strings:         uint, // string data
}

Stop_Kind :: enum {
	None,
	Timeout,
	Cancelled,
}

// State the interrupt callback reads. Reached from C only through the opaque pointer
// engine_create hands the runtime; freed only after the runtime is freed.
Interrupt_Guard :: struct {
	deadline:         time.Tick,
	has_deadline:     bool,
	cancel_requested: u32, // atomic: Release store in engine_cancel pairs with the
	// Acquire exchange in on_interrupt (the flag carries no other data).
	stopped:          Stop_Kind, // written by the callback on the running thread,
	// read in run_finish on that same thread after the script returned.
}

// A copyable handle that cancels the run in progress from any thread, like the Rust
// CancelHandle. A cancel that arrives while nothing runs stops the next run at its
// first poll; each cancel stops exactly one run (the callback consumes the flag).
Cancel_Handle :: ^Interrupt_Guard

// One QuickJS runtime with one global context. Globals set by one run stay for later
// runs. Not safe for concurrent runs: one thread drives an engine at a time, but the
// engine may move between threads (every run re-bases the stack check).
Engine :: struct {
	rt:           ^JSRuntime,
	ctx:          ^JSContext,
	guard:        ^Interrupt_Guard,
	allocator:    mem.Allocator,
	timeout_ms:   i64,
	last_message: string,
	last_stack:   string,
	hosts:        ^Host_Fn, // callback registrations, freed in engine_destroy
}

// The default limits: 128 MiB heap, 512 KiB JS stack, 2 s per run.
config_default :: proc() -> Config {
	return Config{
		memory_limit = DEFAULT_MEMORY_LIMIT,
		max_stack_size = DEFAULT_MAX_STACK,
		timeout_ms = DEFAULT_TIMEOUT_MS,
	}
}

// QuickJS calls this every ~10 000 interpreter steps and while a regex runs.
// It is a cdecl callback (the signature C expects); it touches only the guard and
// monotonic ticks and never allocates.
on_interrupt :: proc "c" (_: ^JSRuntime, opaque: rawptr) -> c.int {
	if opaque == nil {
		return 0
	}
	guard := cast(^Interrupt_Guard)opaque
	// Atomic: the flag carries no other data, and the pairing store is Release in
	// engine_cancel, so this Acquire exchange observes a cancel promptly at a poll.
	if intrinsics.atomic_exchange_explicit(&guard.cancel_requested, u32(0), .Acquire) != 0 {
		guard.stopped = .Cancelled
		return 1
	}
	if guard.has_deadline && time.tick_diff(guard.deadline, time.tick_now()) >= 0 {
		guard.stopped = .Timeout
		return 1
	}
	return 0
}

// Creates an engine with the given limits (zero fields take defaults).
// Returns .Unsupported where no libonaz_qjs.a is built, .Init when QuickJS cannot
// create its runtime or context.
@(require_results)
engine_create :: proc(config: Config = {}, allocator := context.allocator) -> (^Engine, Js_Error) {
	if !QJS_SUPPORTED {
		return nil, .Unsupported
	}
	memory_limit := config.memory_limit
	if memory_limit == 0 {
		memory_limit = DEFAULT_MEMORY_LIMIT
	}
	max_stack := config.max_stack_size
	if max_stack == 0 {
		max_stack = DEFAULT_MAX_STACK
	}
	timeout_ms := config.timeout_ms
	if timeout_ms == 0 {
		timeout_ms = DEFAULT_TIMEOUT_MS
	}
	guard := new(Interrupt_Guard, allocator)
	if guard == nil {
		return nil, .Allocation_Failed
	}
	eng := new(Engine, allocator)
	if eng == nil {
		free(guard, allocator)
		return nil, .Allocation_Failed
	}
	eng.allocator = allocator
	eng.guard = guard
	eng.timeout_ms = timeout_ms
	rt := onaz_qjs_runtime_new(c.size_t(memory_limit), c.size_t(max_stack), on_interrupt, rawptr(guard))
	if rt == nil {
		free(guard, allocator)
		free(eng, allocator)
		return nil, .Init
	}
	eng.rt = rt
	ctx := onaz_qjs_context_new(rt)
	if ctx == nil {
		onaz_qjs_free(rt, nil)
		free(guard, allocator)
		free(eng, allocator)
		return nil, .Init
	}
	eng.ctx = ctx
	return eng, .None
}

// Frees the context, runtime and guard (in that order, once). Nil-safe; also safe on
// a zero Engine. After destroy the engine and its cancel handle must not be used.
engine_destroy :: proc(eng: ^Engine) {
	if eng == nil {
		return
	}
	allocator := eng.allocator
	if eng.rt != nil {
		onaz_qjs_free(eng.rt, eng.ctx)
	}
	record := eng.hosts
	for record != nil {
		next := record.next
		free(record, allocator)
		record = next
	}
	free_owned_string(eng.last_message, allocator)
	free_owned_string(eng.last_stack, allocator)
	if eng.guard != nil {
		free(eng.guard, allocator)
	}
	free(eng, allocator)
}

// The exception message of the last run (String(error)), borrowed from the engine.
// Empty when the last run was not .Exception. Valid until the next run or destroy.
engine_last_error_message :: proc(eng: ^Engine) -> string {
	if eng == nil {
		return ""
	}
	return eng.last_message
}

// The exception stack of the last run when the thrown value is an Error, else empty.
// Borrowed from the engine; valid until the next run or destroy.
engine_last_error_stack :: proc(eng: ^Engine) -> string {
	if eng == nil {
		return ""
	}
	return eng.last_stack
}

// Changes the time limit for later runs (milliseconds; <= 0 disables it).
engine_set_timeout_ms :: proc(eng: ^Engine, timeout_ms: i64) {
	if eng != nil {
		eng.timeout_ms = timeout_ms
	}
}

// Changes the heap limit for later allocations (bytes). Lowering it below what is
// already allocated makes the next allocations fail with .Out_Of_Memory.
engine_set_memory_limit :: proc(eng: ^Engine, bytes: uint) {
	if eng != nil && eng.rt != nil {
		onaz_qjs_set_memory_limit(eng.rt, c.size_t(bytes))
	}
}

// A handle to cancel the run in progress from any thread. Nil for a nil engine.
engine_cancel_handle :: proc(eng: ^Engine) -> Cancel_Handle {
	if eng == nil {
		return nil
	}
	return eng.guard
}

// Asks the running script to stop; the current run returns .Cancelled. Safe to call
// from any thread, including through a Cancel_Handle copied to another thread.
engine_cancel :: proc(handle: Cancel_Handle) {
	if handle != nil {
		// Seq_Cst store (core:sync default): must be visible to the running thread
		// before its next interrupt poll; the callback pairs it with an Acquire exchange.
		sync.atomic_store(&handle.cancel_requested, u32(1))
	}
}

// Runs the script as global code and returns String(completion value) ("undefined"
// for statements without a value), owned by the caller. Source is copied with a NUL
// terminator because JS_Eval reads src[len].
@(require_results)
engine_eval :: proc(eng: ^Engine, source: []u8, allocator := context.allocator) -> (string, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return "", .Invalid_Argument
	}
	src := cast(cstring)empty_ptr(source)
	return eval_ptr(eng, src, len(source), allocator)
}

// engine_eval for Odin strings: the bytes are read in place (eval copies them).
@(require_results)
engine_eval_string :: proc(eng: ^Engine, source: string, allocator := context.allocator) -> (string, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return "", .Invalid_Argument
	}
	return eval_ptr(eng, cast(cstring)raw_data(source), len(source), allocator)
}

// Calls the global function `name` with string arguments (this = globalThis) and
// returns String(result), owned by the caller. Argument bytes are copied by the shim.
@(require_results)
engine_call :: proc(eng: ^Engine, name: string, args: []string, allocator := context.allocator) -> (string, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return "", .Invalid_Argument
	}
	if has_nul(name) {
		return "", .Invalid_Name
	}
	raw_args := make([]Onaz_Qjs_Str, len(args), allocator)
	if len(raw_args) == 0 && len(args) > 0 {
		return "", .Allocation_Failed
	}
	defer delete(raw_args, allocator)
	for arg, i in args {
		raw_args[i] = Onaz_Qjs_Str{ptr = cast(cstring)raw_data(arg), len = c.size_t(len(arg))}
	}
	argv := cast([^]Onaz_Qjs_Str)rawptr(nil)
	if len(raw_args) > 0 {
		argv = cast([^]Onaz_Qjs_Str)&raw_args[0]
	}
	run_begin(eng)
	out, msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_call(eng.ctx, cast(cstring)raw_data(name), c.size_t(len(name)), argv, c.size_t(len(raw_args)), &out, &msg, &stack)
	result, err := run_finish(eng, code, out, msg, stack, allocator)
	if err == .Not_A_Function {
		// The shim reports the code only; surface the name like the Rust engine does.
		clear_last_errors(eng)
		owned, ok := clone_string(name, eng.allocator)
		eng.last_message = owned if ok else ""
	}
	return result, err
}

// Sets globalThis[name] to the string `value` (embedded NULs preserved). Returns
// .Invalid_Name for a NUL in `name`, or the run error if setting threw.
@(require_results)
engine_set_global_string :: proc(eng: ^Engine, name: string, value: string) -> Js_Error {
	if eng == nil || eng.ctx == nil {
		return .Invalid_Argument
	}
	if has_nul(name) {
		return .Invalid_Name
	}
	run_begin(eng)
	msg, stack: Onaz_Qjs_Str
	empty: Onaz_Qjs_Str
	code := onaz_qjs_set_global_string(eng.ctx, cast(cstring)raw_data(name), c.size_t(len(name)), cast(cstring)raw_data(value), c.size_t(len(value)), &msg, &stack)
	discarded, err := run_finish(eng, code, empty, msg, stack, eng.allocator)
	free_owned_string(discarded, eng.allocator)
	return err
}

// Drains pending jobs (promise reactions) until none remain, under the same timeout,
// memory and cancel rules as eval. A throwing job returns .Exception.
@(require_results)
engine_run_jobs :: proc(eng: ^Engine) -> Js_Error {
	if eng == nil || eng.ctx == nil {
		return .Invalid_Argument
	}
	run_begin(eng)
	msg, stack: Onaz_Qjs_Str
	empty: Onaz_Qjs_Str
	code := onaz_qjs_run_jobs(eng.ctx, &msg, &stack)
	discarded, err := run_finish(eng, code, empty, msg, stack, eng.allocator)
	free_owned_string(discarded, eng.allocator)
	return err
}

// Runs QuickJS cycle collection now; also frees garbage only cycles keep alive.
engine_gc :: proc(eng: ^Engine) {
	if eng != nil && eng.rt != nil {
		onaz_qjs_run_gc(eng.rt)
	}
}

// What the heap holds now (JS_ComputeMemoryUsage).
engine_memory_usage :: proc(eng: ^Engine) -> Memory_Usage {
	if eng == nil || eng.rt == nil {
		return Memory_Usage{}
	}
	out: [6]i64
	onaz_qjs_memory_usage(eng.rt, &out)
	return Memory_Usage{
		allocated = nonneg(out[0]),
		allocations = nonneg(out[1]),
		used = nonneg(out[2]),
		bytecode = nonneg(out[3]),
		source_and_debug = nonneg(out[4]),
		strings = nonneg(out[5]),
	}
}

// Compiles `source` as global code without running it and returns QuickJS bytecode
// for engine_eval_bytecode, owned by the caller. With `strip`, function source text
// and debug info are left out. Bytecode is trusted input: QuickJS does not validate
// it against a hostile producer, so only feed back bytes this package produced.
@(require_results)
engine_compile :: proc(eng: ^Engine, source: string, strip: bool, allocator := context.allocator) -> ([]u8, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return nil, .Invalid_Argument
	}
	src, serr := make_nul_terminated(raw_data(source), len(source), allocator)
	if serr != .None {
		return nil, serr
	}
	defer delete(src, allocator)
	run_begin(eng)
	buf: ^u8
	buf_len: c.size_t
	msg, stack: Onaz_Qjs_Str
	empty: Onaz_Qjs_Str
	code := onaz_qjs_compile(eng.ctx, cast(cstring)&src[0], c.size_t(len(source)), EVAL_FILENAME, c.int(1 if strip else 0), &buf, &buf_len, &msg, &stack)
	discarded, err := run_finish(eng, code, empty, msg, stack, eng.allocator)
	free_owned_string(discarded, eng.allocator)
	if err != .None {
		if buf != nil {
			onaz_qjs_buf_free(eng.ctx, buf)
		}
		return nil, err
	}
	if buf == nil {
		return nil, .Out_Of_Memory
	}
	out := make([]u8, int(buf_len), allocator)
	if buf_len > 0 && out == nil {
		onaz_qjs_buf_free(eng.ctx, buf)
		return nil, .Allocation_Failed
	}
	if buf_len > 0 {
		copy(out, (cast([^]u8)buf)[:int(buf_len)])
	}
	onaz_qjs_buf_free(eng.ctx, buf)
	return out, .None
}

// Runs bytecode from engine_compile and returns String(completion value), owned by
// the caller, like engine_eval.
@(require_results)
engine_eval_bytecode :: proc(eng: ^Engine, bytecode: []u8, allocator := context.allocator) -> (string, Js_Error) {
	if eng == nil || eng.ctx == nil {
		return "", .Invalid_Argument
	}
	run_begin(eng)
	out, msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_eval_bytecode(eng.ctx, cast([^]u8)empty_ptr(bytecode), c.size_t(len(bytecode)), &out, &msg, &stack)
	return run_finish(eng, code, out, msg, stack, allocator)
}

// --- internals ---

@(require_results)
eval_ptr :: proc(eng: ^Engine, ptr: cstring, len: int, allocator: mem.Allocator) -> (string, Js_Error) {
	src, serr := make_nul_terminated(cast([^]u8)ptr, len, allocator)
	if serr != .None {
		return "", serr
	}
	defer delete(src, allocator)
	run_begin(eng)
	out, msg, stack: Onaz_Qjs_Str
	code := onaz_qjs_eval(eng.ctx, cast(cstring)&src[0], c.size_t(len), EVAL_FILENAME, &out, &msg, &stack)
	return run_finish(eng, code, out, msg, stack, allocator)
}

// Copies `len` bytes plus the NUL JS_Eval reads at src[len]. Caller frees with delete.
@(require_results)
make_nul_terminated :: proc(ptr: [^]u8, len: int, allocator: mem.Allocator) -> ([]u8, Js_Error) {
	buf := make([]u8, len + 1, allocator)
	if buf == nil {
		return nil, .Allocation_Failed
	}
	if len > 0 {
		copy(buf, ptr[:len])
	}
	buf[len] = 0
	return buf, .None
}

// A data pointer valid even for an empty slice (the shim reads zero bytes then).
empty_ptr :: proc(data: []u8) -> ^u8 {
	if len(data) == 0 {
		return &empty_byte
	}
	return &data[0]
}

empty_byte: u8

has_nul :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == 0 {
			return true
		}
	}
	return false
}

// Arms deadline/cancel state and re-bases the stack check on this thread. No script
// runs yet, so the interrupt callback cannot be reading the guard right now.
run_begin :: proc(eng: ^Engine) {
	clear_last_errors(eng)
	guard := eng.guard
	guard.stopped = .None
	guard.has_deadline = eng.timeout_ms > 0
	if guard.has_deadline {
		timeout_ms := min(eng.timeout_ms, MAX_TIMEOUT_MS)
		guard.deadline = time.tick_add(time.tick_now(), time.Duration(timeout_ms) * time.Millisecond)
	}
	onaz_qjs_update_stack_top(eng.rt)
}

// Takes the script result: copies every C string out, then frees each C string once.
// Message/stack land in the engine (engine allocator); the result uses `allocator`.
@(require_results)
run_finish :: proc(eng: ^Engine, code: c.int, out: Onaz_Qjs_Str, msg: Onaz_Qjs_Str, stack: Onaz_Qjs_Str, allocator: mem.Allocator) -> (string, Js_Error) {
	guard := eng.guard
	stopped := guard.stopped
	guard.has_deadline = false
	guard.stopped = .None
	result := take_qjs_string(eng, out, allocator)
	eng.last_message = take_qjs_string(eng, msg, eng.allocator)
	eng.last_stack = take_qjs_string(eng, stack, eng.allocator)
	switch code {
	case ONAZ_QJS_OK:
		clear_last_errors(eng)
		return result, .None
	case:
		if stopped == .Timeout {
			return result, .Timeout
		}
		if stopped == .Cancelled {
			return result, .Cancelled
		}
		switch code {
		case ONAZ_QJS_OUT_OF_MEMORY:
			return result, .Out_Of_Memory
		case ONAZ_QJS_NOT_FUNCTION:
			return result, .Not_A_Function
		case:
			if len(eng.last_message) == 0 && stopped == .None {
				owned, ok := clone_string("exception (not convertible to a string)", eng.allocator)
				if ok {
					eng.last_message = owned
				}
			}
			return result, .Exception
		}
	}
}

// Copies one shim string and frees the C buffer. Empty when the shim gave none.
take_qjs_string :: proc(eng: ^Engine, s: Onaz_Qjs_Str, allocator: mem.Allocator) -> string {
	if s.ptr == nil {
		return ""
	}
	cloned: string
	if s.len > 0 {
		bytes := (cast([^]u8)s.ptr)[:int(s.len)]
		// QuickJS encodes lone surrogates as WTF-8; replace invalid UTF-8 with U+FFFD
		// here (invalid bytes become U+FFFD, a lossy conversion).
		text, ok := clone_lossy_utf8(bytes, allocator)
		if ok {
			cloned = text
		}
	}
	onaz_qjs_str_free(eng.ctx, s.ptr)
	return cloned
}

// Copies bytes, replacing each invalid UTF-8 byte with U+FFFD (lossy, like Rust).
clone_lossy_utf8 :: proc(bytes: []u8, allocator: mem.Allocator) -> (string, bool) {
	builder := strings.builder_make(allocator)
	for i := 0; i < len(bytes); {
		r, size := utf8.decode_rune(bytes[i:])
		if r == utf8.RUNE_ERROR && size <= 1 {
			strings.write_rune(&builder, '\uFFFD')
			i += 1
		} else {
			strings.write_bytes(&builder, bytes[i:i + size])
			i += size
		}
	}
	return strings.to_string(builder), true
}

clear_last_errors :: proc(eng: ^Engine) {
	free_owned_string(eng.last_message, eng.allocator)
	free_owned_string(eng.last_stack, eng.allocator)
	eng.last_message = ""
	eng.last_stack = ""
}

clone_string :: proc(s: string, allocator: mem.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	cloned, err := strings.clone(s, allocator)
	return cloned, err == nil
}

// Frees a string owned through the allocator parameters of this package. Empty is a
// no-op; every non-empty string freed here was allocated with that same allocator.
free_owned_string :: proc(s: string, allocator: mem.Allocator) {
	if len(s) > 0 {
		delete(transmute([]u8)s, allocator)
	}
}

nonneg :: proc(v: i64) -> uint {
	if v <= 0 {
		return 0
	}
	return uint(v)
}
