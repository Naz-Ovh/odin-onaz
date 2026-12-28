package ono

import "core:fmt"
import "core:mem"
import "core:strings"
import "onaz:ono/middleware"

// app_error returns the first problem found while registering routes, groups, hosts or
// middleware settings, in plain words, or "" when all is well. start returns .Invalid while
// there is one, and a refused call returns its false or bad view.
// Memory: points into the app buffer; valid until app_destroy. See: start, listen
app_error :: proc(a: ^App($S)) -> string {
	root := app_root(a)
	if root == nil {
		return ""
	}
	return string(root._error_buf[:root._error_len])
}

// app_error_note keeps the first registration problem of an app built by another package, like app_note.
app_error_note :: proc(a: ^App($S), what, subject, reason: string) {
	root := app_root(a)
	if root != nil {
		app_note(root, what, subject, reason)
	}
}

// app_note keeps the first registration problem: "<what> <subject>: <reason>". It needs no allocation.
@(private)
app_note :: proc(root: ^App($S), what, subject, reason: string) {
	if root._error_len == 0 {
		root._error_len = len(fmt.bprintf(root._error_buf[:], "%s %q: %s", what, subject, reason))
	}
}

// app_note_pattern keeps the problem of a pattern or method under its label (for example "GET /a/:").
@(private)
app_note_pattern :: proc(root: ^App($S), what, label, pattern: string, err: Pattern_Error) {
	buf: [160]u8
	app_note(root, what, fmt.bprintf(buf[:], "%s %s", label, pattern), pattern_error_text(err))
}

@(private)
routes_destroy :: proc(routes: ^[dynamic]Route_Record($S), alloc: mem.Allocator) {
	for &route in routes {
		if route.chain != nil {
			delete(route.chain, alloc)
			route.chain = nil
		}
		delete(route.mw_ids)
		delete(route.pattern, alloc)
	}
	delete(routes^)
}

@(private)
named_find :: proc(root: ^App($S), name: string) -> int {
	for named, i in root.named {
		if named.name == name {
			return i
		}
	}
	return -1
}

// name_add keeps the pattern of a named route. It returns false when the name is taken or memory runs out.
@(private)
name_add :: proc(root: ^App($S), name, pattern: string) -> bool {
	name_copy, nerr := strings.clone(name, root.allocator)
	if nerr != nil {
		return false
	}
	pattern_copy, perr := strings.clone(pattern, root.allocator)
	if perr != nil {
		delete(name_copy, root.allocator)
		return false
	}
	if _, aerr := append(&root.named, Named_Route{name = name_copy, pattern = pattern_copy}); aerr != nil {
		delete(name_copy, root.allocator)
		delete(pattern_copy, root.allocator)
		return false
	}
	return true
}

// route_target picks the router and the routes that a view adds to, and how many values the host adds.
@(private)
route_target :: proc(root: ^App($S), a: ^App(S)) -> (router: ^Router, routes: ^[dynamic]Route_Record(S), captures: int) {
	if a._host > 0 && a._host <= len(root.hosts) {
		host := &root.hosts[a._host - 1]
		return &host.router, &host.routes, host_captures(host.labels)
	}
	return &root.router, &root.routes, 0
}

// route_add registers a route for one method (or for all of them) and returns whether it was kept.
// A refused route is noted for app_error. A route name has to be new. run and run_data replace
// handler for a route whose work needs prepared data, such as ws.
@(private)
route_add :: proc (
	a: ^App($S),
	method: string,
	any_method: bool,
	pattern: string,
	handler: proc(c: ^Ctx(S)) -> Res,
	mws: []Middleware(S),
	name: string,
	mode := Route_Run_Mode.Plain,
	run: proc(c: ^Ctx(S), data: rawptr) -> Res = nil,
	run_data: rawptr = nil,
) -> bool {
	root := app_root(a)
	if root == nil || a._bad {
		return false
	}
	if !app_writable(root, "route", pattern) {
		return false
	}
	label := "ALL" if any_method else method
	if handler == nil && run == nil {
		app_note(root, "route", pattern, "the handler is nil")
		return false
	}
	group_id := -1
	final_pattern := pattern
	builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 {
		group_id = a._group_id
		builder = strings.builder_make(root.allocator)
		final_pattern, joined = join_group_pattern(a.prefix, pattern, &builder)
	}
	defer if joined {
		strings.builder_destroy(&builder)
	}
	router, routes, captures := route_target(root, a)
	info, perr := validate_pattern(final_pattern)
	if perr == .None && info.slots + captures > MAX_PARAMS {
		perr = .Too_Many_Params
	}
	if perr != .None {
		app_note_pattern(root, "route", label, final_pattern, perr)
		return false
	}
	if len(name) > 0 && named_find(root, name) >= 0 {
		app_note(root, "route name", name, "this name is used twice")
		return false
	}
	bit := u8(ALL_BIT)
	if !any_method {
		berr: Pattern_Error
		if bit, berr = router_method_bit(router, method); berr != .None {
			app_note_pattern(root, "route", label, final_pattern, berr)
			return false
		}
	}
	if rerr := reserve(routes, len(routes) + 1); rerr != nil {
		app_note_pattern(root, "route", label, final_pattern, .Out_Of_Memory)
		return false
	}
	if _, aerr := router_add_bit(router, bit, final_pattern); aerr != .None {
		app_note_pattern(root, "route", label, final_pattern, aerr)
		return false
	}
	if len(name) > 0 && !name_add(root, name, final_pattern) {
		app_note_pattern(root, "route", label, final_pattern, .Out_Of_Memory)
	}
	record_name := ""
	if len(name) > 0 {
		if found := named_find(root, name); found >= 0 {
			record_name = root.named[found].name
		}
	}
	group_mw_count := 0
	if group_id >= 0 && group_id < len(root.groups) {
		group_mw_count = len(root.groups[group_id].mw_ids)
	}
	record := Route_Record(S){
		handler = handler,
		run_mode = mode,
		run = run,
		run_data = run_data,
		name = record_name,
		group_id = group_id,
		group_mw_count = group_mw_count,
		mw_ids = make([dynamic]int, 0, max(len(mws), 1), root.allocator),
		chain = nil,
	}
	pattern_copy, cerr := strings.clone(final_pattern, root.allocator)
	if cerr != nil {
		app_note_pattern(root, "route", label, final_pattern, .Out_Of_Memory)
	}
	record.label = Route_Pattern{pattern = pattern_copy, series = -1}
	mw_register_all(root, &record.mw_ids, mws)
	group_ids: []int
	if group_id >= 0 && group_id < len(root.groups) {
		ids := root.groups[group_id].mw_ids[:]
		group_ids = ids[:clamp(group_mw_count, 0, len(ids))]
	}
	_ = blocking_ids_check(root, root.global_ids[:], group_ids, record.mw_ids[:])
	append(routes, record)
	root.compiled = false
	return true
}

// proxy_absent is the handler behind a route whose proxy was skipped. The proxy answers otherwise.
@(private)
proxy_absent :: proc(c: ^Ctx($S)) -> Res {
	_ = c
	return text(404, "Not Found\n")
}

// proxy_route_add registers a route whose last step is the proxy config.
@(private)
proxy_route_add :: proc(
	a: ^App($S),
	method: string,
	any_method: bool,
	pattern: string,
	cfg: middleware.Proxy,
	mws: []Middleware(S),
	name: string,
) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	list, err := make([]Middleware(S), len(mws) + 1, root.allocator)
	if err != nil {
		app_note(root, "route", pattern, "out of memory")
		return false
	}
	copy(list, mws)
	list[len(mws)] = cfg
	ok := route_add(a, method, any_method, pattern, proxy_absent, list, name)
	delete(list, root.allocator)
	return ok
}

// all registers a route for every method, also methods no other route names, such as PURGE. On one path the exact
// method route wins over it. The handler form takes a handler; the proxy form takes a middleware.Proxy last.
// Fails: a bad pattern, nil handler, a name used twice, or a call after start is noted for app_error.
// Memory: pattern and name are copied into the app; settings structs are copied at once. See: on, get
all :: proc{all_route, all_proxy}

@(private)
all_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "", true, pattern, handler, mws, name)
}

@(private)
all_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "", true, pattern, cfg, mws, name)
}

// on registers a route for each method of methods on each pattern of patterns. A method is any
// HTTP token, such as "GET" or "PURGE". The handler form takes a handler; the proxy form takes
// a middleware.Proxy as its last step. Only the first route gets the name.
// Fails: empty methods or patterns, and each refused route, are noted for app_error.
// Memory: patterns and name are copied into the app. See: all, get, app_error
on :: proc{on_route, on_proxy}

@(private)
on_route :: proc(a: ^App($S), methods: []string, patterns: []string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	if root := app_root(a); root != nil && (len(methods) == 0 || len(patterns) == 0) {
		app_note(root, "route", "on", "it needs at least one method and one pattern")
		return
	}
	first := name
	for method in methods {
		for pattern in patterns {
			_ = route_add(a, method, false, pattern, handler, mws, first)
			first = ""
		}
	}
}

@(private)
on_proxy :: proc(a: ^App($S), methods: []string, patterns: []string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	if root := app_root(a); root != nil && (len(methods) == 0 || len(patterns) == 0) {
		app_note(root, "route", "on", "it needs at least one method and one pattern")
		return
	}
	first := name
	for method in methods {
		for pattern in patterns {
			_ = proxy_route_add(a, method, false, pattern, cfg, mws, first)
			first = ""
		}
	}
}

// get registers a GET route. The handler form takes a handler; the proxy form takes a
// middleware.Proxy as its last step. Extra middleware run before the handler, in order.
// Fails: a bad pattern, nil handler, a name used twice, or a call after start is noted for
// app_error and not registered. Settings structs are copied at once.
// Memory: pattern and name are copied into the app. See: post, on, all, group
get :: proc{get_route, get_proxy}

// post registers a POST route, as get does for GET.
post :: proc{post_route, post_proxy}

// put registers a PUT route, as get does for GET.
put :: proc{put_route, put_proxy}

// patch registers a PATCH route, as get does for GET.
patch :: proc{patch_route, patch_proxy}

// del registers a DELETE route, as get does for GET.
del :: proc{del_route, del_proxy}

// head registers a HEAD route, as get does for GET.
head :: proc{head_route, head_proxy}

// options registers an OPTIONS route, as get does for GET. A plain OPTIONS reaches it;
// a preflight is answered by Cors when that middleware runs first.
options :: proc{options_route, options_proxy}

@(private)
get_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "GET", false, pattern, handler, mws, name)
}

@(private)
get_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "GET", false, pattern, cfg, mws, name)
}

@(private)
post_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "POST", false, pattern, handler, mws, name)
}

@(private)
post_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "POST", false, pattern, cfg, mws, name)
}

@(private)
put_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "PUT", false, pattern, handler, mws, name)
}

@(private)
put_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "PUT", false, pattern, cfg, mws, name)
}

@(private)
patch_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "PATCH", false, pattern, handler, mws, name)
}

@(private)
patch_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "PATCH", false, pattern, cfg, mws, name)
}

@(private)
del_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "DELETE", false, pattern, handler, mws, name)
}

@(private)
del_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "DELETE", false, pattern, cfg, mws, name)
}

@(private)
head_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "HEAD", false, pattern, handler, mws, name)
}

@(private)
head_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "HEAD", false, pattern, cfg, mws, name)
}

@(private)
options_route :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "OPTIONS", false, pattern, handler, mws, name)
}

@(private)
options_proxy :: proc(a: ^App($S), pattern: string, cfg: middleware.Proxy, mws: ..Middleware(S), name := "") {
	_ = proxy_route_add(a, "OPTIONS", false, pattern, cfg, mws, name)
}

// get_blocking registers a GET route whose handler runs on a blocking thread. Arguments as get.
// Fails: as get. The loop answers 503 when no blocking slot is free, with Retry-After: 1.
// Thread: the handler runs on a pool thread. Read the request first, then work on copies.
// See: blocking, post_blocking, cancelled
get_blocking :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "GET", false, pattern, handler, mws, name, mode = .Blocking)
}

// post_blocking registers a POST route whose handler runs on a blocking thread, as get_blocking.
// Fails: as get. A full pool answers 503 with Retry-After: 1. See: get_blocking, blocking
post_blocking :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "POST", false, pattern, handler, mws, name, mode = .Blocking)
}

// put_blocking registers a PUT route whose handler runs on a blocking thread, as get_blocking.
// Fails: as get. A full pool answers 503 with Retry-After: 1. See: get_blocking, blocking
put_blocking :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "PUT", false, pattern, handler, mws, name, mode = .Blocking)
}

// patch_blocking registers a PATCH route whose handler runs on a blocking thread, as get_blocking.
// Fails: as get. A full pool answers 503 with Retry-After: 1. See: get_blocking, blocking
patch_blocking :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "PATCH", false, pattern, handler, mws, name, mode = .Blocking)
}

// delete_blocking registers a DELETE route whose handler runs on a blocking thread, as get_blocking.
// Fails: as get. A full pool answers 503 with Retry-After: 1. See: get_blocking, blocking, del_blocking
delete_blocking :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "DELETE", false, pattern, handler, mws, name, mode = .Blocking)
}

// del_blocking is delete_blocking with the name of del. See: delete_blocking, get_blocking
del_blocking :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "DELETE", false, pattern, handler, mws, name, mode = .Blocking)
}

// on_blocking registers handler for each method on each pattern on a blocking thread, as on.
// Fails: empty methods or patterns, and each refused route, are noted for app_error.
// See: on, get_blocking
on_blocking :: proc(a: ^App($S), methods: []string, patterns: []string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	if root := app_root(a); root != nil && (len(methods) == 0 || len(patterns) == 0) {
		app_note(root, "route", "on_blocking", "it needs at least one method and one pattern")
		return
	}
	first := name
	for method in methods {
		for pattern in patterns {
			_ = route_add(a, method, false, pattern, handler, mws, first, mode = .Blocking)
			first = ""
		}
	}
}

// get_async registers a GET route whose handler runs as a light task. Arguments as get.
// Fails: as get. The loop answers 503 when the async limit is full, with Retry-After: 1.
// Thread: the handler runs on a task worker and may move threads at each wait. See: async, post_async, cancelled
get_async :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "GET", false, pattern, handler, mws, name, mode = .Async)
}

// post_async registers a POST route whose handler runs as a light task, as get_async.
// Fails: as get. A full async limit answers 503 with Retry-After: 1. See: get_async, async
post_async :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "POST", false, pattern, handler, mws, name, mode = .Async)
}

// put_async registers a PUT route whose handler runs as a light task, as get_async.
// Fails: as get. A full async limit answers 503 with Retry-After: 1. See: get_async, async
put_async :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "PUT", false, pattern, handler, mws, name, mode = .Async)
}

// patch_async registers a PATCH route whose handler runs as a light task, as get_async.
// Fails: as get. A full async limit answers 503 with Retry-After: 1. See: get_async, async
patch_async :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "PATCH", false, pattern, handler, mws, name, mode = .Async)
}

// delete_async registers a DELETE route whose handler runs as a light task, as get_async.
// Fails: as get. A full async limit answers 503 with Retry-After: 1. See: get_async, async, del_async
delete_async :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "DELETE", false, pattern, handler, mws, name, mode = .Async)
}

// del_async is delete_async with the name of del. See: delete_async, get_async
del_async :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	_ = route_add(a, "DELETE", false, pattern, handler, mws, name, mode = .Async)
}

// on_async registers handler for each method on each pattern as a light task, as on.
// Fails: empty methods or patterns, and each refused route, are noted for app_error.
// See: on, get_async
on_async :: proc(a: ^App($S), methods: []string, patterns: []string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..Middleware(S), name := "") {
	if root := app_root(a); root != nil && (len(methods) == 0 || len(patterns) == 0) {
		app_note(root, "route", "on_async", "it needs at least one method and one pattern")
		return
	}
	first := name
	for method in methods {
		for pattern in patterns {
			_ = route_add(a, method, false, pattern, handler, mws, first, mode = .Async)
			first = ""
		}
	}
}
