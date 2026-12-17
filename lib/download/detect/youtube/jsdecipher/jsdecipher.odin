// Ready-made Js_Eval_Hook for the YouTube solver, built on
// onaz:js (QuickJS-ng).
//
// This subpackage exists so apps that do not want QuickJS never
// link it: import onaz:download/detect/youtube alone and the
// solver stays hook-only; import this package to get a working
// decipherer:
//
//     solver, ok := jsdecipher.solver_create()
//     defer jsdecipher.solver_destroy(solver)
//     options.solver = jsdecipher.make_context(solver)
//
// One Solver owns one QuickJS engine (one runtime + context, as
// in onaz:js). It is driven from one thread at a time but may
// move between threads between solves. Every eval re-applies the
// configured memory and wall-clock limits before running, so a
// hostile player script stops by timeout or out-of-memory and
// the hook simply reports failure to the solver. Zero fields in
// the js.Config take the onaz:js defaults (128 MiB heap, 512 KiB
// stack, 2 s per eval); a negative timeout_ms disables the
// wall-clock limit.
package jsdecipher

import "base:runtime"
import js "onaz:js"
import youtube "onaz:download/detect/youtube"

// Solver owns one QuickJS engine plus the limits applied to
// every eval. The zero value holds no engine and never solves;
// create one with solver_create.
Solver :: struct {
	engine:       ^js.Engine,
	allocator:    runtime.Allocator,
	memory_limit: uint,
	timeout_ms:   i64,
}

// solver_create builds a Solver on a fresh engine with the given
// limits. false when the engine cannot start (no QuickJS archive
// on this platform, or allocation failure).
@(require_results)
solver_create :: proc(config: js.Config = {}, allocator := context.allocator) -> (solver: ^Solver, ok: bool) {
	eng, err := js.engine_create(config, allocator)
	if err != .None || eng == nil {
		return nil, false
	}
	created := new(Solver, allocator)
	if created == nil {
		js.engine_destroy(eng)
		return nil, false
	}
	memory_limit := config.memory_limit
	if memory_limit == 0 {
		memory_limit = js.DEFAULT_MEMORY_LIMIT
	}
	timeout_ms := config.timeout_ms
	if timeout_ms == 0 {
		timeout_ms = js.DEFAULT_TIMEOUT_MS
	}
	created.engine = eng
	created.allocator = allocator
	created.memory_limit = memory_limit
	created.timeout_ms = timeout_ms
	return created, true
}

// solver_destroy frees the engine and the Solver. Nil-safe, and
// safe on a zero Solver that was never created.
solver_destroy :: proc(solver: ^Solver) {
	if solver == nil || solver.engine == nil {
		return
	}
	js.engine_destroy(solver.engine)
	solver.engine = nil
	free(solver, solver.allocator)
}

// make_context wraps a Solver as the youtube Solver_Context the
// resolver consumes. A nil Solver wraps to the empty context
// (no solver), so resolve simply cannot decipher.
make_context :: proc(solver: ^Solver) -> youtube.Solver_Context {
	if solver == nil {
		return {}
	}
	return youtube.Solver_Context{ctx = rawptr(solver), eval = js_eval_hook}
}

// js_eval_hook is the ready Js_Eval_Hook: it evaluates script on
// the Solver's engine under the configured limits and returns
// the string result allocated with allocator (the caller owns
// it, exactly like every other Js_Eval_Hook). Any engine error -
// exception, timeout, out-of-memory - returns ("", false) and
// the partial result is freed here, never leaked.
js_eval_hook :: proc(ctx: rawptr, script: string, allocator: runtime.Allocator) -> (result: string, ok: bool) {
	solver := cast(^Solver)ctx
	if solver == nil || solver.engine == nil {
		return "", false
	}
	// Limits on every eval, re-applied in case anything lowered
	// them on the shared engine since the last run.
	js.engine_set_memory_limit(solver.engine, solver.memory_limit)
	js.engine_set_timeout_ms(solver.engine, solver.timeout_ms)
	out, err := js.engine_eval_string(solver.engine, script, allocator)
	if err != .None {
		if len(out) > 0 {
			delete(transmute([]u8)out, allocator)
		}
		return "", false
	}
	return out, true
}
