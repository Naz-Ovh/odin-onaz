package ono

import "core:mem"
import "onaz:net/loop"

@(private)
compile_chain :: proc(
	root: ^App($S),
	group_id: int,
	route: ^Route_Record(S),
) -> bool {
	group_ok := group_id >= 0 && group_id < len(root.groups)
	group_count := 0
	if group_ok {
		group_count = clamp(route.group_mw_count, 0, len(root.groups[group_id].mws))
	}
	total := len(root.global_mws) + group_count + len(route.mws) + 1
	chain, err := make([]proc(c: ^Ctx(S)) -> Res, total, root.allocator)
	if err != nil {
		return false
	}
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
	return true
}

// compile_fallback_chain joins the global middleware, the middleware of a group (if any) and the
// handler that answers a path with no route.
@(private)
compile_fallback_chain :: proc(
	root: ^App($S),
	group_mws: []proc(c: ^Ctx(S)) -> Res,
	terminal: proc(c: ^Ctx(S)) -> Res,
) -> []proc(c: ^Ctx(S)) -> Res {
	total := len(root.global_mws) + len(group_mws) + 1
	chain, err := make([]proc(c: ^Ctx(S)) -> Res, total, root.allocator)
	if err != nil {
		return nil
	}
	pos := 0
	for mw in root.global_mws {
		chain[pos] = mw
		pos += 1
	}
	for mw in group_mws {
		chain[pos] = mw
		pos += 1
	}
	chain[pos] = terminal
	pos += 1
	return chain[:pos]
}

// chains_destroy frees the chains that app_compile made for the 404 and 405 answers.
@(private)
chains_destroy :: proc(a: ^App($S), alloc: mem.Allocator) {
	if a.not_found_chain != nil {
		delete(a.not_found_chain, alloc)
		a.not_found_chain = nil
	}
	if a.method_not_allowed_chain != nil {
		delete(a.method_not_allowed_chain, alloc)
		a.method_not_allowed_chain = nil
	}
	for &fg in a.fallbacks {
		delete(fg.segs, alloc)
		delete(fg.not_found_chain, alloc)
		delete(fg.method_not_allowed_chain, alloc)
	}
	delete(a.fallbacks, alloc)
	a.fallbacks = nil
}

// routes_compile makes the middleware chain of every route of routes again.
@(private)
routes_compile :: proc(root: ^App($S), routes: ^[dynamic]Route_Record(S)) -> bool {
	ok := true
	for &route in routes {
		if route.chain != nil {
			delete(route.chain, root.allocator)
			route.chain = nil
		}
		ok = compile_chain(root, route.group_id, &route) && ok
	}
	return ok
}

// app_compile flattens global, group and per-route middleware into one
// contiguous slice per route and builds the fallback chains.
app_compile :: proc(a: ^App($S)) {
	root := app_root(a)
	if root == nil {
		return
	}
	chains_destroy(root, root.allocator)
	ok := routes_compile(root, &root.routes)
	for &host in root.hosts {
		ok = routes_compile(root, &host.routes) && ok
	}
	not_found: proc(c: ^Ctx(S)) -> Res
	if root.not_found_handler != nil {
		not_found = root.not_found_handler
	} else {
		not_found = proc(c: ^Ctx(S)) -> Res {
			return text(404, "Not Found\n")
		}
	}
	method_not_allowed := proc(c: ^Ctx(S)) -> Res {
		if len(c._allow) > 0 {
			_ = header(c, "Allow", c._allow)
		}
		return text(405, "Method Not Allowed\n")
	}
	root.not_found_chain = compile_fallback_chain(root, nil, not_found)
	root.method_not_allowed_chain = compile_fallback_chain(root, nil, method_not_allowed)
	ok = ok && root.not_found_chain != nil && root.method_not_allowed_chain != nil
	ok = fallbacks_compile(root, not_found, method_not_allowed) && ok
	root.router.ignore_slash = root.options.trailing_slash == .Ignore
	router_compile(&root.router)
	for &host in root.hosts {
		host.router.ignore_slash = root.router.ignore_slash
		router_compile(&host.router)
	}
	ok = openapi_compile(root) && ok
	root.compile_failed = !ok
	root.compiled = true
}

// app_compile_error tells what stops a compiled app from running: a problem of the registration
// (app_error) is .Invalid, and a router or a chain that ran out of memory is .Allocation.
@(private)
app_compile_error :: proc(root: ^App($S)) -> loop.Error {
	if root._error_len > 0 {
		return .Invalid
	}
	failed := root.compile_failed || !root.router.compiled
	for &host in root.hosts {
		failed = failed || !host.router.compiled
	}
	if !failed {
		return .None
	}
	too_large := root.router.compile_err == .Invalid_Argument
	for &host in root.hosts {
		too_large = too_large || host.router.compile_err == .Invalid_Argument
	}
	if too_large {
		app_note(root, "routes", "all", "the patterns are too large for the router")
		return .Invalid
	}
	return .Allocation
}
