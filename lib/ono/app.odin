package ono

import "core:strings"

@(private)
app_root :: proc(a: ^App($S)) -> ^App(S) {
	if a == nil {
		return nil
	}
	if a._root != nil {
		return a._root
	}
	return a
}

// app_init creates an App owning state, its router and its setup allocations.
app_init :: proc($State: typeid, state: State, opts := App_Options{}, allocator := context.allocator) -> App(State) {
	a: App(State)
	a.allocator = allocator
	a.options = opts
	a.state = state
	a._group_id = -1
	router_init(&a.router, allocator)
	a.routes = make([dynamic]Route_Record(State), 0, 8, allocator)
	a.groups = make([dynamic]Group_Record(State), 0, 4, allocator)
	a.static_mounts = make([dynamic]Static_Mount, 0, 2, allocator)
	a.global_mws = make([dynamic]proc(c: ^Ctx(State)) -> Res, 0, 4, allocator)
	return a
}

// app_destroy releases every route, group, compiled chain and router entry.
app_destroy :: proc(a: ^App($State)) {
	if a == nil {
		return
	}
	if a._root != nil {
		a^ = {}
		return
	}
	alloc := a.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	for &route in a.routes {
		if route.chain != nil {
			delete(route.chain, alloc)
			route.chain = nil
		}
		delete(route.mws)
	}
	delete(a.routes)
	for &group in a.groups {
		delete(group.mws)
		if len(group.prefix) > 0 {
			delete(group.prefix, alloc)
		}
	}
	delete(a.groups)
	for &mount in a.static_mounts {
		if len(mount.prefix) > 0 {
			delete(mount.prefix, alloc)
		}
		if len(mount.root_dir) > 0 {
			delete(mount.root_dir, alloc)
		}
	}
	delete(a.static_mounts)
	delete(a.global_mws)
	if a.not_found_chain != nil {
		delete(a.not_found_chain, alloc)
	}
	if a.method_not_allowed_chain != nil {
		delete(a.method_not_allowed_chain, alloc)
	}
	router_destroy(&a.router)
	a^ = {}
}

// use appends global middleware on root apps or group-scoped middleware on group views.
use :: proc(a: ^App($S), mws: ..proc(c: ^Ctx(S)) -> Res) {
	root := app_root(a)
	if root == nil {
		return
	}
	if a._root != nil && a._group_id >= 0 {
		if a._group_id < len(root.groups) {
			record := &root.groups[a._group_id]
			for mw in mws {
				if mw != nil {
					append(&record.mws, mw)
				}
			}
			root.compiled = false
		}
		return
	}
	for mw in mws {
		if mw != nil {
			append(&root.global_mws, mw)
		}
	}
	root.compiled = false
}

// on_error installs the handler called when a handler returns an Http_Error.
on_error :: proc(a: ^App($S), fn: proc(c: ^Ctx(S), err: Http_Error) -> Res) {
	root := app_root(a)
	if root == nil {
		return
	}
	root.error_handler = fn
}

// on_not_found installs the handler called when no route matches the path.
on_not_found :: proc(a: ^App($S), fn: proc(c: ^Ctx(S)) -> Res) {
	root := app_root(a)
	if root == nil {
		return
	}
	root.not_found_handler = fn
	root.compiled = false
}

// group creates a prefixed route group view. Odin lacks generic type aliases,
// so the view has type App(State) with _root pointing at the owning App.
group :: proc(a: ^App($S), prefix: string, mws: ..proc(c: ^Ctx(S)) -> Res) -> App(S) {
	root := app_root(a)
	if root == nil {
		return {}
	}
	parent_id := -1
	base_prefix := prefix
	prefix_builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 {
		parent_id = a._group_id
		if len(a.prefix) > 0 && a.prefix != "/" {
			prefix_builder = strings.builder_make(root.allocator)
			base_prefix, joined = join_group_pattern(a.prefix, prefix, &prefix_builder)
		}
	}
	prefix_copy, perr := strings.clone(base_prefix, root.allocator)
	if joined {
		strings.builder_destroy(&prefix_builder)
	}
	if perr != nil {
		prefix_copy = ""
	}
	parent_count := 0
	if parent_id >= 0 && parent_id < len(root.groups) {
		parent_count = len(root.groups[parent_id].mws)
	}
	record := Group_Record(S){
		prefix = prefix_copy,
		mws = make([dynamic]proc(c: ^Ctx(S)) -> Res, 0, max(parent_count + len(mws), 1), root.allocator),
	}
	if parent_id >= 0 && parent_id < len(root.groups) {
		for mw in root.groups[parent_id].mws {
			if mw != nil {
				append(&record.mws, mw)
			}
		}
	}
	for mw in mws {
		if mw != nil {
			append(&record.mws, mw)
		}
	}
	id := len(root.groups)
	append(&root.groups, record)
	view: App(S)
	view.allocator = root.allocator
	view._root = root
	view.prefix = prefix_copy
	view._group_id = id
	return view
}

// group_use appends middleware to a group for routes compiled after the call.
group_use :: proc(g: ^App($S), mws: ..proc(c: ^Ctx(S)) -> Res) {
	use(g, ..mws)
}

// route_void creates a route group view and invokes setup with it.
route_void :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S))) {
	if a == nil || setup == nil {
		return
	}
	r := group(a, prefix)
	setup(&r)
}

// route_arg creates a route group view and invokes setup with it and data.
route_arg :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S), data: $D), data: D) {
	if a == nil || setup == nil {
		return
	}
	r := group(a, prefix)
	setup(&r, data)
}

// route_ret creates a route group view and returns setup's result.
route_ret :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S)) -> $R) -> R {
	if a == nil || setup == nil {
		return {}
	}
	r := group(a, prefix)
	return setup(&r)
}

// route_arg_ret creates a route group view and passes data and setup's result through.
route_arg_ret :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S), data: $D) -> $R, data: D) -> R {
	if a == nil || setup == nil {
		return {}
	}
	r := group(a, prefix)
	return setup(&r, data)
}

// route is a modular route group wrapper around group().
route :: proc{
	route_void,
	route_arg,
	route_ret,
	route_arg_ret,
}

@(private)
join_group_pattern :: proc(prefix, pattern: string, builder: ^strings.Builder) -> (string, bool) {
	if len(prefix) == 0 || prefix == "/" {
		if prefix == "/" && (len(pattern) == 0 || pattern[0] != '/') {
			strings.write_byte(builder, '/')
			strings.write_string(builder, pattern)
			return strings.to_string(builder^), true
		}
		return pattern, false
	}
	strings.write_string(builder, prefix)
	if len(pattern) == 0 {
		return strings.to_string(builder^), true
	}
	if prefix[len(prefix) - 1] == '/' {
		if pattern[0] == '/' {
			strings.write_string(builder, pattern[1:])
		} else {
			strings.write_string(builder, pattern)
		}
	} else {
		if pattern[0] == '/' {
			strings.write_string(builder, pattern)
		} else {
			strings.write_byte(builder, '/')
			strings.write_string(builder, pattern)
		}
	}
	return strings.to_string(builder^), true
}

@(private)
route_register :: proc (
	a: ^App($S),
	meth: Router_Method,
	pattern: string,
	handler: proc(c: ^Ctx(S)) -> Res,
	mws: []proc(c: ^Ctx(S)) -> Res,
) {
	root := app_root(a)
	if root == nil || handler == nil {
		return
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
	_, added := router_add(&root.router, meth, final_pattern)
	if joined {
		strings.builder_destroy(&builder)
	}
	if !added {
		return
	}
	group_mw_count := 0
	if group_id >= 0 && group_id < len(root.groups) {
		group_mw_count = len(root.groups[group_id].mws)
	}
	record := Route_Record(S){
		handler = handler,
		group_id = group_id,
		group_mw_count = group_mw_count,
		mws = make([dynamic]proc(c: ^Ctx(S)) -> Res, 0, max(len(mws), 1), root.allocator),
		chain = nil,
	}
	for mw in mws {
		if mw != nil {
			append(&record.mws, mw)
		}
	}
	append(&root.routes, record)
	root.compiled = false
}

get :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..proc(c: ^Ctx(S)) -> Res) {
	route_register(a, .Get, pattern, handler, mws)
}

post :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..proc(c: ^Ctx(S)) -> Res) {
	route_register(a, .Post, pattern, handler, mws)
}

put :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..proc(c: ^Ctx(S)) -> Res) {
	route_register(a, .Put, pattern, handler, mws)
}

patch :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..proc(c: ^Ctx(S)) -> Res) {
	route_register(a, .Patch, pattern, handler, mws)
}

del :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..proc(c: ^Ctx(S)) -> Res) {
	route_register(a, .Delete, pattern, handler, mws)
}

head :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..proc(c: ^Ctx(S)) -> Res) {
	route_register(a, .Head, pattern, handler, mws)
}

options :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S)) -> Res, mws: ..proc(c: ^Ctx(S)) -> Res) {
	route_register(a, .Options, pattern, handler, mws)
}

@(private)
compile_chain :: proc(
	root: ^App($S),
	group_id: int,
	route: ^Route_Record(S),
) {
	group_ok := group_id >= 0 && group_id < len(root.groups)
	group_count := 0
	if group_ok {
		group_count = clamp(route.group_mw_count, 0, len(root.groups[group_id].mws))
	}
	total := len(root.global_mws) + group_count + len(route.mws) + 1
	chain := make([]proc(c: ^Ctx(S)) -> Res, total, root.allocator)
	pos := 0
	for mw in root.global_mws {
		chain[pos] = mw
		pos += 1
	}
	if group_ok {
		for mw in root.groups[group_id].mws[:group_count] {
			chain[pos] = mw
			pos += 1
		}
	}
	for mw in route.mws {
		chain[pos] = mw
		pos += 1
	}
	chain[pos] = route.handler
	pos += 1
	route.chain = chain[:pos]
}

@(private)
compile_fallback_chain :: proc(
	root: ^App($S),
	terminal: proc(c: ^Ctx(S)) -> Res,
) -> []proc(c: ^Ctx(S)) -> Res {
	total := len(root.global_mws) + 1
	chain := make([]proc(c: ^Ctx(S)) -> Res, total, root.allocator)
	pos := 0
	for mw in root.global_mws {
		chain[pos] = mw
		pos += 1
	}
	chain[pos] = terminal
	pos += 1
	return chain[:pos]
}

// app_compile flattens global, group and per-route middleware into one
// contiguous slice per route and builds the fallback chains.
app_compile :: proc(a: ^App($S)) {
	root := app_root(a)
	if root == nil {
		return
	}
	for &route in root.routes {
		if route.chain != nil {
			delete(route.chain, root.allocator)
			route.chain = nil
		}
	}
	if root.not_found_chain != nil {
		delete(root.not_found_chain, root.allocator)
		root.not_found_chain = nil
	}
	if root.method_not_allowed_chain != nil {
		delete(root.method_not_allowed_chain, root.allocator)
		root.method_not_allowed_chain = nil
	}
	for &route in root.routes {
		compile_chain(root, route.group_id, &route)
	}
	not_found: proc(c: ^Ctx(S)) -> Res
	if root.not_found_handler != nil {
		not_found = root.not_found_handler
	} else {
		not_found = proc(c: ^Ctx(S)) -> Res {
			return text(404, "Not Found\n")
		}
	}
	root.not_found_chain = compile_fallback_chain(root, not_found)
	method_not_allowed := proc(c: ^Ctx(S)) -> Res {
		if len(c._allow) > 0 {
			_ = header(c, "Allow", c._allow)
		}
		return text(405, "Method Not Allowed\n")
	}
	root.method_not_allowed_chain = compile_fallback_chain(root, method_not_allowed)
	router_compile(&root.router)
	root.compiled = true
}
