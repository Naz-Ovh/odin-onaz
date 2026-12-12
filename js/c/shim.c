/*
 * Thin C layer between Odin and QuickJS (quickjs-ng), adapted from crates/fdm-js/src/shim.c.
 *
 * QuickJS passes JSValue by value and its layout depends on the target (a 16-byte struct on
 * 64-bit, a NaN-boxed uint64_t on 32-bit) and many helpers are static inline. Odin therefore
 * never sees a JSValue: this file exposes a handful of functions with plain C types only
 * (pointers, sizes, ints), declared by hand in src/ffi.rs (Odin: ffi_linux.odin).
 *
 * Every string handed back to Odin comes from JS_ToCStringLen and must be released with
 * fdm_qjs_str_free. Every JSValue created here is freed here: JS_FreeRuntime asserts that
 * nothing leaked.
 */
#include <string.h>

#include "quickjs.h"

typedef struct FdmQjsStr {
    const char *ptr;
    size_t len;
} FdmQjsStr;

/* Return codes shared with ffi_linux.odin. */
#define FDM_OK 0
#define FDM_THROWN 1        /* exception: msg/stack filled when they could be converted */
#define FDM_OUT_OF_MEMORY 2 /* allocation failed (QuickJS throws null or "out of memory") */
#define FDM_NOT_FUNCTION 3  /* fdm_qjs_call: the global is missing or not callable */

JSRuntime *fdm_qjs_runtime_new(size_t memory_limit, size_t max_stack,
                              JSInterruptHandler *on_interrupt, void *opaque)
{
    JSRuntime *rt = JS_NewRuntime();
    if (!rt)
        return NULL;
    JS_SetMemoryLimit(rt, memory_limit);
    JS_SetMaxStackSize(rt, max_stack);
    JS_SetInterruptHandler(rt, on_interrupt, opaque);
    return rt;
}

/* Standard ECMAScript globals only. quickjs-libc (std/os modules, print, setTimeout)
   is not compiled in, so a script has no way to reach files, sockets or processes. */
JSContext *fdm_qjs_context_new(JSRuntime *rt)
{
    return JS_NewContext(rt);
}

void fdm_qjs_free(JSRuntime *rt, JSContext *ctx)
{
    if (ctx)
        JS_FreeContext(ctx);
    if (rt)
        JS_FreeRuntime(rt);
}

void fdm_qjs_update_stack_top(JSRuntime *rt)
{
    JS_UpdateStackTop(rt);
}

void fdm_qjs_str_free(JSContext *ctx, const char *ptr)
{
    if (ptr)
        JS_FreeCString(ctx, ptr);
}

/* Converts v to a string (String(v)) and frees v. Returns 0, or -1 when it threw. */
static int take_string(JSContext *ctx, JSValue v, FdmQjsStr *out)
{
    size_t len = 0;
    const char *s = JS_ToCStringLen(ctx, &len, v);
    JS_FreeValue(ctx, v);
    if (!s)
        return -1;
    out->ptr = s;
    out->len = len;
    return 0;
}

static int is_oom(JSContext *ctx, JSValueConst e)
{
    if (JS_IsNull(e))
        return 1;
    if (!JS_IsError(e))
        return 0;
    JSValue m = JS_GetPropertyStr(ctx, e, "message");
    const char *s = JS_ToCString(ctx, m);
    JS_FreeValue(ctx, m);
    int r = s && strcmp(s, "out of memory") == 0;
    JS_FreeCString(ctx, s);
    if (!s)
        JS_FreeValue(ctx, JS_GetException(ctx));
    return r;
}

/* Takes the pending exception: message = String(e), stack = e.stack (Error objects). */
static int take_exception(JSContext *ctx, FdmQjsStr *msg, FdmQjsStr *stack)
{
    JSValue e = JS_GetException(ctx);
    if (is_oom(ctx, e)) {
        JS_FreeValue(ctx, e);
        return FDM_OUT_OF_MEMORY;
    }
    if (JS_IsError(e)) {
        JSValue st = JS_GetPropertyStr(ctx, e, "stack");
        if (JS_IsString(st)) {
            if (take_string(ctx, st, stack) < 0)
                JS_FreeValue(ctx, JS_GetException(ctx));
        } else {
            JS_FreeValue(ctx, st);
        }
    }
    if (take_string(ctx, e, msg) < 0) /* e.g. a throw of an object whose toString throws */
        JS_FreeValue(ctx, JS_GetException(ctx));
    return FDM_THROWN;
}

static int finish(JSContext *ctx, JSValue r, FdmQjsStr *out, FdmQjsStr *msg, FdmQjsStr *stack)
{
    if (JS_IsException(r))
        return take_exception(ctx, msg, stack);
    if (take_string(ctx, r, out) < 0)
        return take_exception(ctx, msg, stack);
    return FDM_OK;
}

/* Evaluates global (non-module) script code. src[len] must be '\0' (JS_Eval's contract). */
int fdm_qjs_eval(JSContext *ctx, const char *src, size_t len, const char *filename,
                FdmQjsStr *out, FdmQjsStr *msg, FdmQjsStr *stack)
{
    JSValue r = JS_Eval(ctx, src, len, filename, JS_EVAL_TYPE_GLOBAL);
    return finish(ctx, r, out, msg, stack);
}

/* Calls the global function `name`[name_len] with string arguments, this = globalThis. */
int fdm_qjs_call(JSContext *ctx, const char *name, size_t name_len,
                const FdmQjsStr *args, size_t argc,
                FdmQjsStr *out, FdmQjsStr *msg, FdmQjsStr *stack)
{
    JSValue global = JS_GetGlobalObject(ctx);
    JSAtom atom = JS_NewAtomLen(ctx, name, name_len);
    if (atom == JS_ATOM_NULL) {
        JS_FreeValue(ctx, global);
        return take_exception(ctx, msg, stack);
    }
    JSValue fn = JS_GetProperty(ctx, global, atom);
    JS_FreeAtom(ctx, atom);
    if (JS_IsException(fn)) {
        JS_FreeValue(ctx, global);
        return take_exception(ctx, msg, stack);
    }
    if (!JS_IsFunction(ctx, fn)) {
        JS_FreeValue(ctx, fn);
        JS_FreeValue(ctx, global);
        return FDM_NOT_FUNCTION;
    }

    JSValue *argv = NULL;
    size_t made = 0;
    JSValue r;
    if (argc > 0) {
        argv = js_malloc(ctx, sizeof(JSValue) * argc);
        if (!argv) {
            r = JS_EXCEPTION;
            goto done;
        }
        for (; made < argc; made++) {
            argv[made] = JS_NewStringLen(ctx, args[made].ptr, args[made].len);
            if (JS_IsException(argv[made])) {
                r = JS_EXCEPTION;
                goto done;
            }
        }
    }
    r = JS_Call(ctx, fn, global, (int)argc, argv);

done:
    for (size_t i = 0; i < made; i++)
        JS_FreeValue(ctx, argv[i]);
    js_free(ctx, argv);
    JS_FreeValue(ctx, fn);
    JS_FreeValue(ctx, global);
    return finish(ctx, r, out, msg, stack);
}

/* Sets globalThis[name] = the string value[name/value_len]. JS_SetProperty consumes the
   value JSValue. Returns FDM_OK, FDM_THROWN (msg/stack filled) or FDM_OUT_OF_MEMORY. */
int fdm_qjs_set_global_string(JSContext *ctx, const char *name, size_t name_len,
                              const char *value, size_t value_len,
                              FdmQjsStr *msg, FdmQjsStr *stack)
{
    JSValue global = JS_GetGlobalObject(ctx);
    JSAtom atom = JS_NewAtomLen(ctx, name, name_len);
    if (atom == JS_ATOM_NULL) {
        JS_FreeValue(ctx, global);
        return take_exception(ctx, msg, stack);
    }
    JSValue v = JS_NewStringLen(ctx, value, value_len);
    if (JS_IsException(v)) {
        JS_FreeAtom(ctx, atom);
        JS_FreeValue(ctx, global);
        return take_exception(ctx, msg, stack);
    }
    int r = JS_SetProperty(ctx, global, atom, v);
    JS_FreeAtom(ctx, atom);
    JS_FreeValue(ctx, global);
    if (r < 0)
        return take_exception(ctx, msg, stack);
    return FDM_OK;
}

/* Drains pending jobs (promise reactions) until none remain. The interrupt handler
   still applies, so a job that loops forever ends with FDM_THROWN and a timeout stop. */
int fdm_qjs_run_jobs(JSContext *ctx, FdmQjsStr *msg, FdmQjsStr *stack)
{
    JSRuntime *rt = JS_GetRuntime(ctx);
    JSContext *job_ctx = ctx;
    for (;;) {
        int r = JS_ExecutePendingJob(rt, &job_ctx);
        if (r < 0)
            return take_exception(job_ctx ? job_ctx : ctx, msg, stack);
        if (r == 0)
            return FDM_OK;
        if (job_ctx)
            ctx = job_ctx;
    }
}

/* ---- memory and precompiled code (fdm-youtube: small heap, player bytecode cache) ---- */

void fdm_qjs_run_gc(JSRuntime *rt)
{
    JS_RunGC(rt);
}

void fdm_qjs_set_memory_limit(JSRuntime *rt, size_t limit)
{
    JS_SetMemoryLimit(rt, limit);
}

/* out[0] = bytes allocated (malloc_size), out[1] = allocation count,
   out[2] = bytes in use by objects (memory_used_size), out[3] = function bytecode bytes,
   out[4] = function source + debug bytes (js_func_size - code size), out[5] = string bytes. */
void fdm_qjs_memory_usage(JSRuntime *rt, int64_t out[6])
{
    JSMemoryUsage u;
    JS_ComputeMemoryUsage(rt, &u);
    out[0] = u.malloc_size;
    out[1] = u.malloc_count;
    out[2] = u.memory_used_size;
    out[3] = u.js_func_code_size;
    out[4] = u.js_func_size - u.js_func_code_size;
    out[5] = u.str_size;
}

/* Compiles global script code without running it and serialises the bytecode.
   strip != 0 leaves out function source text and debug info (line tables).
   The buffer comes from js_malloc and must be released with fdm_qjs_buf_free. */
int fdm_qjs_compile(JSContext *ctx, const char *src, size_t len, const char *filename,
                   int strip, uint8_t **buf, size_t *buf_len, FdmQjsStr *msg, FdmQjsStr *stack)
{
    JSValue f = JS_Eval(ctx, src, len, filename,
                        JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(f))
        return take_exception(ctx, msg, stack);
    int flags = JS_WRITE_OBJ_BYTECODE;
    if (strip)
        flags |= JS_WRITE_OBJ_STRIP_SOURCE | JS_WRITE_OBJ_STRIP_DEBUG;
    size_t size = 0;
    uint8_t *out = JS_WriteObject(ctx, &size, f, flags);
    JS_FreeValue(ctx, f);
    if (!out)
        return take_exception(ctx, msg, stack);
    *buf = out;
    *buf_len = size;
    return FDM_OK;
}

void fdm_qjs_buf_free(JSContext *ctx, uint8_t *buf)
{
    if (buf)
        js_free(ctx, buf);
}

/* Runs bytecode written by fdm_qjs_compile (trusted input only: QuickJS does not
   validate bytecode against a hostile producer). */
int fdm_qjs_eval_bytecode(JSContext *ctx, const uint8_t *buf, size_t len,
                         FdmQjsStr *out, FdmQjsStr *msg, FdmQjsStr *stack)
{
    JSValue f = JS_ReadObject(ctx, buf, len, JS_READ_OBJ_BYTECODE);
    if (JS_IsException(f))
        return take_exception(ctx, msg, stack);
    JSValue r = JS_EvalFunction(ctx, f);
    return finish(ctx, r, out, msg, stack);
}
