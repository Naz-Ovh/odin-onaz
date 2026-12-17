/*
 * Thin C layer between Odin and QuickJS (quickjs-ng).
 *
 * QuickJS passes JSValue by value and its layout depends on the target (a 16-byte struct on
 * 64-bit, a NaN-boxed uint64_t on 32-bit) and many helpers are static inline. Odin therefore
 * never sees a JSValue: this file exposes a handful of functions with plain C types only
 * (pointers, sizes, ints), declared by hand in ffi_linux.odin.
 *
 * Every string handed back to Odin comes from JS_ToCStringLen and must be released with
 * onaz_qjs_str_free. Every JSValue created here is freed here: JS_FreeRuntime asserts that
 * nothing leaked.
 */
#include <string.h>

#include "quickjs.h"

/* ------------------------------------------------------------------ */
/* Typed-value handles (D3). Odin never sees a JSValue, so values that */
/* outlive one shim call are owned here as a duplicated JSValue in a   */
/* per-context handle table, and Odin holds only the table index.      */
/* JS_SetContextOpaque(ctx) holds the table pointer; it is created in  */
/* onaz_qjs_context_new and freed in onaz_qjs_free. JS_FreeRuntime     */
/* asserts on leaks, and freeing the table with live values drops them */
/* through JS_FreeValue, so nobody can leak a refcount past destroy.   */
/* ------------------------------------------------------------------ */

typedef struct HandleEntry {
    JSValue v;
    int live;
    uint32_t next_free; /* valid only while freed: next free index + 1, 0 at end */
} HandleEntry;

typedef struct HandleTable {
    JSContext *ctx;
    HandleEntry *entries;
    size_t len; /* high-water mark */
    size_t cap;
    size_t free_head; /* index of first freed slot + 1, 0 when none */
} HandleTable;

static HandleTable *get_table(JSContext *ctx)
{
    return (HandleTable *)JS_GetContextOpaque(ctx);
}

static void table_free(JSContext *ctx, HandleTable *t)
{
    if (!t)
        return;
    for (size_t i = 0; i < t->len; i++) {
        if (t->entries[i].live)
            JS_FreeValue(ctx, t->entries[i].v);
    }
    js_free(ctx, t->entries);
    js_free(ctx, t);
}

static HandleTable *table_new(JSContext *ctx)
{
    HandleTable *t = (HandleTable *)js_mallocz(ctx, sizeof(HandleTable));
    if (!t)
        return NULL;
    t->ctx = ctx;
    t->cap = 16;
    t->entries = (HandleEntry *)js_mallocz(ctx, sizeof(HandleEntry) * t->cap);
    if (!t->entries) {
        js_free(ctx, t);
        return NULL;
    }
    JS_SetContextOpaque(ctx, t);
    return t;
}

/* Stores v (taking ownership) and returns its handle, or 0 on failure with v freed. */
static uint32_t table_put(JSContext *ctx, JSValue v)
{
    HandleTable *t = get_table(ctx);
    if (!t || !t->entries) {
        JS_FreeValue(ctx, v);
        return 0;
    }
    if (t->free_head > 0) {
        size_t i = t->free_head - 1;
        t->free_head = (size_t)t->entries[i].next_free;
        t->entries[i].v = v;
        t->entries[i].live = 1;
        t->entries[i].next_free = 0;
        return (uint32_t)(i + 1);
    }
    if (t->len >= t->cap) {
        size_t ncap = t->cap * 2;
        HandleEntry *ne = (HandleEntry *)js_realloc(ctx, t->entries,
                                                    sizeof(HandleEntry) * ncap);
        if (!ne) {
            JS_FreeValue(ctx, v);
            return 0;
        }
        memset(ne + t->cap, 0, sizeof(HandleEntry) * (ncap - t->cap));
        t->entries = ne;
        t->cap = ncap;
    }
    size_t i = t->len++;
    t->entries[i].v = v;
    t->entries[i].live = 1;
    return (uint32_t)(i + 1);
}

static JSValue table_get(JSContext *ctx, uint32_t h)
{
    HandleTable *t = get_table(ctx);
    if (!t || h == 0 || (size_t)h - 1 >= t->len || !t->entries[h - 1].live)
        return JS_UNDEFINED;
    return JS_DupValue(ctx, t->entries[h - 1].v);
}

/* Kind codes shared with value.odin: 0 undefined, 1 null, 2 bool, 3 number,
   4 string, 5 object, 6 function, 7 array, 8 exception, 9 other. */
static int kind_of(JSContext *ctx, JSValueConst v)
{
    if (JS_IsException(v))
        return 8;
    if (JS_IsUndefined(v))
        return 0;
    if (JS_IsNull(v))
        return 1;
    if (JS_IsBool(v))
        return 2;
    if (JS_IsNumber(v))
        return 3;
    if (JS_IsString(v))
        return 4;
    if (JS_IsArray(v))
        return 7;
    if (JS_IsFunction(ctx, v))
        return 6;
    if (JS_IsObject(v))
        return 5;
    return 9;
}

typedef struct OnazQjsStr {
    const char *ptr;
    size_t len;
} OnazQjsStr;

/* Return codes shared with ffi_linux.odin. */
#define ONAZ_OK 0
#define ONAZ_THROWN 1        /* exception: msg/stack filled when they could be converted */
#define ONAZ_OUT_OF_MEMORY 2 /* allocation failed (QuickJS throws null or "out of memory") */
#define ONAZ_NOT_FUNCTION 3  /* onaz_qjs_call: the global is missing or not callable */

JSRuntime *onaz_qjs_runtime_new(size_t memory_limit, size_t max_stack,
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
JSContext *onaz_qjs_context_new(JSRuntime *rt)
{
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx)
        return NULL;
    if (!table_new(ctx)) {
        JS_FreeContext(ctx);
        return NULL;
    }
    return ctx;
}

void onaz_qjs_free(JSRuntime *rt, JSContext *ctx)
{
    if (ctx) {
        table_free(ctx, get_table(ctx));
        JS_FreeContext(ctx);
    }
    if (rt)
        JS_FreeRuntime(rt);
}

void onaz_qjs_update_stack_top(JSRuntime *rt)
{
    JS_UpdateStackTop(rt);
}

void onaz_qjs_str_free(JSContext *ctx, const char *ptr)
{
    if (ptr)
        JS_FreeCString(ctx, ptr);
}

/* Converts v to a string (String(v)) and frees v. Returns 0, or -1 when it threw. */
static int take_string(JSContext *ctx, JSValue v, OnazQjsStr *out)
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
static int take_exception(JSContext *ctx, OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue e = JS_GetException(ctx);
    if (is_oom(ctx, e)) {
        JS_FreeValue(ctx, e);
        return ONAZ_OUT_OF_MEMORY;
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
    return ONAZ_THROWN;
}

static int finish(JSContext *ctx, JSValue r, OnazQjsStr *out, OnazQjsStr *msg, OnazQjsStr *stack)
{
    if (JS_IsException(r))
        return take_exception(ctx, msg, stack);
    if (take_string(ctx, r, out) < 0)
        return take_exception(ctx, msg, stack);
    return ONAZ_OK;
}

/* Evaluates global (non-module) script code. src[len] must be '\0' (JS_Eval's contract). */
int onaz_qjs_eval(JSContext *ctx, const char *src, size_t len, const char *filename,
                OnazQjsStr *out, OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue r = JS_Eval(ctx, src, len, filename, JS_EVAL_TYPE_GLOBAL);
    return finish(ctx, r, out, msg, stack);
}

/* Calls the global function `name`[name_len] with string arguments, this = globalThis. */
int onaz_qjs_call(JSContext *ctx, const char *name, size_t name_len,
                const OnazQjsStr *args, size_t argc,
                OnazQjsStr *out, OnazQjsStr *msg, OnazQjsStr *stack)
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
        return ONAZ_NOT_FUNCTION;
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
   value JSValue. Returns ONAZ_OK, ONAZ_THROWN (msg/stack filled) or ONAZ_OUT_OF_MEMORY. */
int onaz_qjs_set_global_string(JSContext *ctx, const char *name, size_t name_len,
                              const char *value, size_t value_len,
                              OnazQjsStr *msg, OnazQjsStr *stack)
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
    return ONAZ_OK;
}

/* Drains pending jobs (promise reactions) until none remain. The interrupt handler
   still applies, so a job that loops forever ends with ONAZ_THROWN and a timeout stop. */
int onaz_qjs_run_jobs(JSContext *ctx, OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSRuntime *rt = JS_GetRuntime(ctx);
    JSContext *job_ctx = ctx;
    for (;;) {
        int r = JS_ExecutePendingJob(rt, &job_ctx);
        if (r < 0)
            return take_exception(job_ctx ? job_ctx : ctx, msg, stack);
        if (r == 0)
            return ONAZ_OK;
        if (job_ctx)
            ctx = job_ctx;
    }
}

/* ---- memory and precompiled code (small heap, bytecode cache) ---- */

void onaz_qjs_run_gc(JSRuntime *rt)
{
    JS_RunGC(rt);
}

void onaz_qjs_set_memory_limit(JSRuntime *rt, size_t limit)
{
    JS_SetMemoryLimit(rt, limit);
}

/* out[0] = bytes allocated (malloc_size), out[1] = allocation count,
   out[2] = bytes in use by objects (memory_used_size), out[3] = function bytecode bytes,
   out[4] = function source + debug bytes (js_func_size - code size), out[5] = string bytes. */
void onaz_qjs_memory_usage(JSRuntime *rt, int64_t out[6])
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
   The buffer comes from js_malloc and must be released with onaz_qjs_buf_free. */
int onaz_qjs_compile(JSContext *ctx, const char *src, size_t len, const char *filename,
                   int strip, uint8_t **buf, size_t *buf_len, OnazQjsStr *msg, OnazQjsStr *stack)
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
    return ONAZ_OK;
}

void onaz_qjs_buf_free(JSContext *ctx, uint8_t *buf)
{
    if (buf)
        js_free(ctx, buf);
}

/* Runs bytecode written by onaz_qjs_compile (trusted input only: QuickJS does not
   validate bytecode against a hostile producer). */
int onaz_qjs_eval_bytecode(JSContext *ctx, const uint8_t *buf, size_t len,
                         OnazQjsStr *out, OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue f = JS_ReadObject(ctx, buf, len, JS_READ_OBJ_BYTECODE);
    if (JS_IsException(f))
        return take_exception(ctx, msg, stack);
    JSValue r = JS_EvalFunction(ctx, f);
    return finish(ctx, r, out, msg, stack);
}

/* ------------------------------------------------------------------ */
/* Typed values and host callbacks (D3). Every JSValue stays in C;     */
/* Odin sees handles (uint32 table indices, 0 = invalid) and plain     */
/* scalars/strings. table_get returns a DupValue the caller must free; */
/* every entry point below frees what it fetched before returning, so  */
/* the only live reference is the table's. A freed/out-of-range handle */
/* reads as undefined rather than crashing.                            */
/* ------------------------------------------------------------------ */

/* The Odin host proc (callback.odin). It receives already-converted typed
   values (handles for objects) and a packed result (see onaz_qjs_ret_*).
   opaque is the per-function Host_Fn record the Odin side allocated. */
typedef int (*OnazHostDispatch)(JSContext *ctx, void *opaque, int argc,
                                JSValueConst *argv, JSValue *pret);

/* Generic trampoline: a C closure whose opaque is the dispatch fn pointer
   packed with the Host_Fn record pointer in magic/opaque slots. We use two
   closures-worth of state in one opaque struct allocated by... no: opaque
   must outlive the function, so Odin allocates a small record {fn, data}
   and passes it as opaque; the trampoline reads dispatch from the record's
   first field via a cast the Odin side guarantees. Simpler and safe: the
   record is {OnazHostDispatch dispatch; void *host;} allocated by Odin with
   plain malloc semantics (Odin's allocator). No C allocation, no finalizer
   needed because Odin frees the record (engine_destroy frees records whose
   functions are still installed; JS_FreeRuntime then drops the closures). */
typedef struct HostRecord {
    OnazHostDispatch dispatch;
    void *host;
} HostRecord;

static JSValue host_trampoline(JSContext *ctx, JSValueConst this_val, int argc,
                               JSValueConst *argv, int magic, void *opaque)
{
    (void)this_val;
    (void)magic;
    HostRecord *rec = (HostRecord *)opaque;
    JSValue ret = JS_UNDEFINED;
    int rc = rec->dispatch(ctx, rec->host, argc, argv, &ret);
    if (rc != 0)
        return JS_EXCEPTION;
    return ret;
}

/* Registers fn as globalThis[name]. fn is the Odin dispatch proc; host is the
   Host_Fn record pointer. name is NUL-terminated copy owned here briefly. */
int onaz_qjs_set_global_function(JSContext *ctx, const char *name, size_t name_len,
                                 OnazHostDispatch fn, void *host, int length,
                                 OnazQjsStr *msg, OnazQjsStr *stack)
{
    HostRecord *rec = (HostRecord *)js_malloc(ctx, sizeof(HostRecord));
    if (!rec)
        return take_exception(ctx, msg, stack);
    rec->dispatch = fn;
    rec->host = host;
    char *cname = (char *)js_malloc(ctx, name_len + 1);
    if (!cname) {
        js_free(ctx, rec);
        return take_exception(ctx, msg, stack);
    }
    memcpy(cname, name, name_len);
    cname[name_len] = '\0';
    /* JS_NewCClosure copies the name into an atom, so cname can go after. */
    JSValue f = JS_NewCClosure(ctx, host_trampoline, cname, NULL, length, 0, rec);
    js_free(ctx, cname);
    if (JS_IsException(f)) {
        js_free(ctx, rec);
        return take_exception(ctx, msg, stack);
    }
    JSValue global = JS_GetGlobalObject(ctx);
    JSAtom atom = JS_NewAtomLen(ctx, name, name_len);
    if (atom == JS_ATOM_NULL) {
        JS_FreeValue(ctx, f);
        js_free(ctx, rec);
        JS_FreeValue(ctx, global);
        return take_exception(ctx, msg, stack);
    }
    int r = JS_SetProperty(ctx, global, atom, f); /* consumes f */
    JS_FreeAtom(ctx, atom);
    JS_FreeValue(ctx, global);
    if (r < 0) {
        js_free(ctx, rec);
        return take_exception(ctx, msg, stack);
    }
    return ONAZ_OK;
}

/* ---- host result builders (called from Odin dispatch) ---- */
/* Each writes a fresh JSValue into *pret (caller owns it; the trampoline
   returns it to QuickJS). Return 0 on success, nonzero on failure; on
   failure *pret is left JS_UNDEFINED. The dispatch proc in Odin uses these
   so no JSValue ever crosses into Odin. */

int onaz_qjs_ret_undefined(JSValue *pret) { *pret = JS_UNDEFINED; return 0; }
int onaz_qjs_ret_null(JSValue *pret) { *pret = JS_NULL; return 0; }
int onaz_qjs_ret_bool(JSContext *ctx, int v, JSValue *pret)
{
    (void)ctx; *pret = JS_NewBool(ctx, v != 0); return 0;
}
int onaz_qjs_ret_number(JSContext *ctx, double v, JSValue *pret)
{
    (void)ctx; *pret = JS_NewFloat64(ctx, v); return 0;
}
int onaz_qjs_ret_string(JSContext *ctx, const char *s, size_t len, JSValue *pret)
{
    *pret = JS_NewStringLen(ctx, s, len);
    return JS_IsException(*pret) ? 1 : 0;
}
int onaz_qjs_ret_handle(JSContext *ctx, uint32_t h, JSValue *pret)
{
    *pret = table_get(ctx, h);
    return JS_IsException(*pret) ? 1 : 0;
}
int onaz_qjs_ret_throw(JSContext *ctx, const char *s, size_t len, JSValue *pret)
{
    JSValue e = JS_NewStringLen(ctx, s, len);
    if (JS_IsException(e)) { *pret = JS_UNDEFINED; return 1; }
    *pret = JS_Throw(ctx, e); /* JS_Throw consumes e and returns JS_EXCEPTION */
    return 0;
}
int onaz_qjs_ret_throw_type(JSContext *ctx, const char *s, size_t len, JSValue *pret)
{
    /* JS_ThrowTypeError needs a NUL-terminated fmt; copy. */
    char *buf = (char *)js_malloc(ctx, len + 1);
    if (!buf) { *pret = JS_UNDEFINED; return 1; }
    memcpy(buf, s, len); buf[len] = '\0';
    *pret = JS_ThrowTypeError(ctx, "%s", buf);
    js_free(ctx, buf);
    return 0;
}

/* ---- handle lifecycle ---- */

uint32_t onaz_qjs_handle_new_undefined(JSContext *ctx) { return table_put(ctx, JS_UNDEFINED); }
uint32_t onaz_qjs_handle_new_null(JSContext *ctx) { return table_put(ctx, JS_NULL); }
uint32_t onaz_qjs_handle_new_bool(JSContext *ctx, int v) { return table_put(ctx, JS_NewBool(ctx, v != 0)); }
uint32_t onaz_qjs_handle_new_number(JSContext *ctx, double v) { return table_put(ctx, JS_NewFloat64(ctx, v)); }
uint32_t onaz_qjs_handle_new_string(JSContext *ctx, const char *s, size_t len)
{
    return table_put(ctx, JS_NewStringLen(ctx, s, len));
}
uint32_t onaz_qjs_handle_new_object(JSContext *ctx) { return table_put(ctx, JS_NewObject(ctx)); }
uint32_t onaz_qjs_handle_new_array(JSContext *ctx) { return table_put(ctx, JS_NewArray(ctx)); }

void onaz_qjs_handle_free(JSContext *ctx, uint32_t h)
{
    HandleTable *t = get_table(ctx);
    if (!t || h == 0 || (size_t)h - 1 >= t->len)
        return;
    HandleEntry *e = &t->entries[h - 1];
    if (!e->live)
        return;
    JS_FreeValue(ctx, e->v);
    e->live = 0;
    e->next_free = (uint32_t)t->free_head;
    t->free_head = h;
}

int onaz_qjs_handle_kind(JSContext *ctx, uint32_t h)
{
    JSValue v = table_get(ctx, h);
    int k = kind_of(ctx, v);
    JS_FreeValue(ctx, v);
    return k;
}

/* ---- scalar reads on a handle ---- */

int onaz_qjs_handle_to_bool(JSContext *ctx, uint32_t h, int *out)
{
    JSValue v = table_get(ctx, h);
    int r = JS_ToBool(ctx, v);
    JS_FreeValue(ctx, v);
    if (r < 0)
        return 1;
    *out = r;
    return 0;
}

int onaz_qjs_handle_to_number(JSContext *ctx, uint32_t h, double *out)
{
    JSValue v = table_get(ctx, h);
    int r = JS_ToFloat64(ctx, out, v);
    JS_FreeValue(ctx, v);
    return r < 0 ? 1 : 0;
}

/* Writes the UTF-8 bytes of String(v) into out and returns the usual codes
   (msg/stack filled on throw). The caller frees v's dup here. */
int onaz_qjs_handle_to_string(JSContext *ctx, uint32_t h, OnazQjsStr *out,
                              OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue v = table_get(ctx, h);
    if (take_string(ctx, v, out) < 0)
        return take_exception(ctx, msg, stack);
    return ONAZ_OK;
}

/* Reads an already-string value directly (no coercion). Returns -1 when the
   value is not a string; out is untouched then. */
int onaz_qjs_handle_as_string(JSContext *ctx, uint32_t h, OnazQjsStr *out)
{
    JSValue v = table_get(ctx, h);
    if (!JS_IsString(v)) {
        JS_FreeValue(ctx, v);
        return -1;
    }
    size_t len = 0;
    const char *s = JS_ToCStringLen(ctx, &len, v);
    JS_FreeValue(ctx, v);
    if (!s)
        return -1;
    out->ptr = s;
    out->len = len;
    return 0;
}

/* Reads a number value directly. Returns 1 when not a number. */
int onaz_qjs_handle_as_number(JSContext *ctx, uint32_t h, double *out)
{
    JSValue v = table_get(ctx, h);
    int isnum = JS_IsNumber(v);
    if (isnum) {
        double d = 0;
        int r = JS_ToFloat64(ctx, &d, v);
        *out = d;
        JS_FreeValue(ctx, v);
        return r < 0 ? 1 : 0;
    }
    JS_FreeValue(ctx, v);
    return 1;
}

/* Length of an array (or array-like) handle. Returns 1 on failure. */
int onaz_qjs_handle_length(JSContext *ctx, uint32_t h, int64_t *out)
{
    JSValue v = table_get(ctx, h);
    int r = JS_GetLength(ctx, v, out);
    JS_FreeValue(ctx, v);
    return r < 0 ? 1 : 0;
}

/*---- property access ----*/

/* Gets obj[prop] as a new handle. Handles exception via msg/stack. */
int onaz_qjs_handle_get_prop(JSContext *ctx, uint32_t h, const char *prop,
                             size_t prop_len, uint32_t *out,
                             OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue obj = table_get(ctx, h);
    char *cprop = (char *)js_malloc(ctx, prop_len + 1);
    if (!cprop) {
        JS_FreeValue(ctx, obj);
        return take_exception(ctx, msg, stack);
    }
    memcpy(cprop, prop, prop_len);
    cprop[prop_len] = '\0';
    JSValue v = JS_GetPropertyStr(ctx, obj, cprop);
    js_free(ctx, cprop);
    JS_FreeValue(ctx, obj);
    if (JS_IsException(v))
        return take_exception(ctx, msg, stack);
    *out = table_put(ctx, v);
    return *out ? ONAZ_OK : take_exception(ctx, msg, stack);
}

int onaz_qjs_handle_get_index(JSContext *ctx, uint32_t h, uint32_t idx,
                              uint32_t *out, OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue obj = table_get(ctx, h);
    JSValue v = JS_GetPropertyUint32(ctx, obj, idx);
    JS_FreeValue(ctx, obj);
    if (JS_IsException(v))
        return take_exception(ctx, msg, stack);
    *out = table_put(ctx, v);
    return *out ? ONAZ_OK : take_exception(ctx, msg, stack);
}

int onaz_qjs_handle_set_prop(JSContext *ctx, uint32_t h, const char *prop,
                             size_t prop_len, uint32_t value,
                             OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue obj = table_get(ctx, h);
    JSValue val = table_get(ctx, value);
    char *cprop = (char *)js_malloc(ctx, prop_len + 1);
    if (!cprop) {
        JS_FreeValue(ctx, obj);
        JS_FreeValue(ctx, val);
        return take_exception(ctx, msg, stack);
    }
    memcpy(cprop, prop, prop_len);
    cprop[prop_len] = '\0';
    int r = JS_SetPropertyStr(ctx, obj, cprop, val); /* consumes val */
    js_free(ctx, cprop);
    JS_FreeValue(ctx, obj);
    if (r < 0)
        return take_exception(ctx, msg, stack);
    return ONAZ_OK;
}

int onaz_qjs_handle_set_index(JSContext *ctx, uint32_t h, uint32_t idx,
                              uint32_t value, OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue obj = table_get(ctx, h);
    JSValue val = table_get(ctx, value);
    int r = JS_SetPropertyUint32(ctx, obj, idx, val); /* consumes val */
    JS_FreeValue(ctx, obj);
    if (r < 0)
        return take_exception(ctx, msg, stack);
    return ONAZ_OK;
}

/* Sets globalThis[name] = handle value. */
int onaz_qjs_set_global_handle(JSContext *ctx, const char *name, size_t name_len,
                              uint32_t value, OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue global = JS_GetGlobalObject(ctx);
    JSAtom atom = JS_NewAtomLen(ctx, name, name_len);
    if (atom == JS_ATOM_NULL) {
        JS_FreeValue(ctx, global);
        return take_exception(ctx, msg, stack);
    }
    JSValue val = table_get(ctx, value);
    int r = JS_SetProperty(ctx, global, atom, val); /* consumes val */
    JS_FreeAtom(ctx, atom);
    JS_FreeValue(ctx, global);
    if (r < 0)
        return take_exception(ctx, msg, stack);
    return ONAZ_OK;
}

/* Stores an argv value as a handle (used by dispatch to hand args to Odin). */
uint32_t onaz_qjs_handle_from_arg(JSContext *ctx, int idx, JSValueConst *argv, int argc)
{
    if (idx < 0 || idx >= argc)
        return table_put(ctx, JS_UNDEFINED);
    return table_put(ctx, JS_DupValue(ctx, argv[idx]));
}

/* Evaluates source and stores the completion value as a handle instead of
   stringifying it. Same error contract as onaz_qjs_eval. */
int onaz_qjs_eval_handle(JSContext *ctx, const char *src, size_t len,
                         const char *filename, uint32_t *out,
                         OnazQjsStr *msg, OnazQjsStr *stack)
{
    JSValue r = JS_Eval(ctx, src, len, filename, JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(r))
        return take_exception(ctx, msg, stack);
    *out = table_put(ctx, r);
    return *out ? ONAZ_OK : take_exception(ctx, msg, stack);
}
