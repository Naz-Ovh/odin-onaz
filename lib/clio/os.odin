#+build !freestanding
#+build !js
// Optional process-environment adapter for Env_Lookup_Proc.
package clio

import "base:runtime"
import "core:os"

// Os_Env_Context owns values allocated by os_env_lookup until destroyed.
Os_Env_Context :: struct {
	allocator: runtime.Allocator,
	values:    [dynamic]string,
}

// os_env_context_init prepares a context for os_env_lookup.
os_env_context_init :: proc(ctx: ^Os_Env_Context, allocator := context.allocator) {
	ctx.allocator = allocator
	ctx.values = make([dynamic]string, 0, 8, allocator)
}

// os_env_context_destroy frees every value returned by os_env_lookup.
os_env_context_destroy :: proc(ctx: ^Os_Env_Context) {
	if ctx == nil {
		return
	}
	if ctx.allocator.procedure != nil {
		for v in ctx.values {
			delete(v, ctx.allocator)
		}
		if ctx.values != nil {
			delete(ctx.values)
		}
	}
	ctx^ = {}
}

// os_env_lookup adapts os.lookup_env to Env_Lookup_Proc.
os_env_lookup :: proc(user_data: rawptr, key: string) -> (value: string, ok: bool) {
	if user_data == nil {
		return "", false
	}
	ctx := cast(^Os_Env_Context)user_data
	if ctx.allocator.procedure == nil {
		return "", false
	}
	v, found := os.lookup_env(key, ctx.allocator)
	if !found {
		return "", false
	}
	_, aerr := append(&ctx.values, v)
	if aerr != nil {
		delete(v, ctx.allocator)
		return "", false
	}
	return v, true
}
