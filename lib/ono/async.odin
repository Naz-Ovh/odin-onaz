package ono

import "base:runtime"
import "onaz:net/loop"
import task "onaz:task/async"

// DEFAULT_MAX_ASYNC is the number of async handlers in flight per loop when App_Options leaves it 0.
DEFAULT_MAX_ASYNC :: 100_000

// Async_Middleware is what async() returns: a middleware value whose handler runs as a light task.
// Memory: it is copied into the app at registration. See: async, get_async
Async_Middleware :: struct($State: typeid) {
	handler: proc(c: ^Ctx(State)) -> Res, // The handler. Nil makes async() return nil.
}

// async wraps handler as a middleware that runs it as a light task instead of on the loop.
// Fails: a nil handler returns nil. A full async limit answers 503 with Retry-After: 1.
// Memory: the handler gets a copied Ctx in its own arena; context.temp_allocator is the task's own.
// Thread: a task worker; the handler may move threads at each wait. Poll cancelled() in waits.
// Use: ono.use(&app, ono.async(slow_handler)). See: get_async, blocking, task.sleep
async :: proc(handler: proc(c: ^Ctx($S)) -> Res) -> Middleware(S) {
	if handler == nil {
		return nil
	}
	return Async_Middleware(S){handler = handler}
}

// async_run_mw runs the handler of an async(handler) middleware as a light task.
@(private)
async_run_mw :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Blocking_Data(S))(data)
	return detached_dispatch(c, d.handler, true)
}

// async_route_run runs the handler of a get_async route as a light task.
@(private)
async_route_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	route := (^Route_Record(S))(data)
	return detached_dispatch(c, route.handler, true)
}

// async_run_slot is the light-task entry point of one async handler; the shared detached core
// runs it and queues the result for the loop. No lock is held over the handler run.
@(private)
async_run_slot :: proc(data: rawptr) {
	detached_run_slot(cast(^Late_Slot)data)
}

// async_limit returns the async handlers-in-flight limit of one loop from the app options.
@(private)
async_limit :: proc(options: ^App_Options) -> int {
	if options != nil && options.max_async > 0 {
		return options.max_async
	}
	return DEFAULT_MAX_ASYNC
}

// async_options_check records a wrong async limit setting for app_error.
@(private)
async_options_check :: proc(root: ^App($S)) {
	if root.options.max_async < 0 {
		app_note(root, "App_Options", "max_async", "must not be negative")
	}
}

// async_runtime_start starts the global task runtime once, for an app that has async routes.
// Its workers have their own threads, because the loops never wait in the task runtime.
// If the program already started the runtime, start is a no-op and the runtime stays the
// program's: ono never stops it. The default allocator keeps runtime memory process-lived.
@(private)
async_runtime_start :: proc() -> bool {
	saved := context
	context.allocator = runtime.default_allocator()
	ok := task.start(task.Options{own_threads = true})
	context = saved
	return ok
}

// async_runtime_start_for starts the task runtime when root has an async route or middleware.
// An app without one pays nothing: no thread is started and no memory is taken.
@(private)
async_runtime_start_for :: proc(root: ^App($S)) -> loop.Error {
	if root == nil || !app_has_async(root) {
		return .None
	}
	if !async_runtime_start() {
		return .Allocation
	}
	if !task.runs_alone() {
		app_note(root, "route", "async", "the task runtime of the program has one worker, the thread that started it; use more workers or own_threads")
		return .Invalid
	}
	return .None
}

// app_has_async tells whether root, or a mounted app under it, has an async handler anywhere.
@(private)
app_has_async :: proc(a: ^App($S)) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	for route in root.routes {
		if route.run_mode == .Async {
			return true
		}
	}
	for &host in root.hosts {
		for route in host.routes {
			if route.run_mode == .Async {
				return true
			}
		}
	}
	for item in root.mw_items {
		if entries_have_async(item.entries) {
			return true
		}
	}
	for &m in root.mounts {
		if m.has_async != nil && m.has_async(m.sub_addr) {
			return true
		}
	}
	return false
}

// entries_have_async tells whether a chain list holds an async entry, also inside some parts.
@(private)
entries_have_async :: proc(entries: []Chain_Entry($S)) -> bool {
	for entry in entries {
		async_mw: proc(c: ^Ctx(S), data: rawptr) -> Res = async_run_mw
		if entry.run == async_mw {
			return true
		}
		some: proc(c: ^Ctx(S), data: rawptr) -> Res = some_run
		if entry.run == some && entry.data != nil {
			for alt in (^Some_Data(S))(entry.data).alts {
				if entries_have_async(alt) {
					return true
				}
			}
		}
	}
	return false
}
