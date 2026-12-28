package ono

import "core:mem"
import "core:sync"
import "onaz:net/loop"

// chain_room counts the entries that the middleware with these ids add to a chain.
@(private)
chain_room :: proc(root: ^App($S), ids: []int) -> int {
	total := 0
	for id in ids {
		total += len(root.mw_items[id].entries)
	}
	return total
}

// chain_put copies the entries of the middleware with these ids into chain at pos.
@(private)
chain_put :: proc(root: ^App($S), chain: []Chain_Entry(S), pos: ^int, ids: []int) {
	for id in ids {
		entries := root.mw_items[id].entries
		copy(chain[pos^:], entries)
		pos^ += len(entries)
	}
}

@(private)
compile_chain :: proc(
	root: ^App($S),
	group_id: int,
	route: ^Route_Record(S),
) -> bool {
	group_ids: []int
	if group_id >= 0 && group_id < len(root.groups) {
		ids := root.groups[group_id].mw_ids[:]
		group_ids = ids[:clamp(route.group_mw_count, 0, len(ids))]
	}
	total := chain_room(root, root.global_ids[:]) + chain_room(root, group_ids) + chain_room(root, route.mw_ids[:]) + 1
	chain, err := make([]Chain_Entry(S), total, root.allocator)
	if err != nil {
		return false
	}
	pos := 0
	chain_put(root, chain, &pos, root.global_ids[:])
	chain_put(root, chain, &pos, group_ids)
	chain_put(root, chain, &pos, route.mw_ids[:])
	if route.run != nil {
		chain[pos] = Chain_Entry(S){run = route.run, data = route.run_data}
	} else if route.run_mode == .Blocking {
		chain[pos] = Chain_Entry(S){run = blocking_route_run, data = rawptr(route)}
	} else if route.run_mode == .Async {
		chain[pos] = Chain_Entry(S){run = async_route_run, data = rawptr(route)}
	} else {
		chain[pos] = Chain_Entry(S){plain = route.handler}
	}
	pos += 1
	route.chain = chain[:pos]
	route._chain_plan = body_chain_plan(route.chain)
	inner: Body_Limit_Plan
	if route._mount && route.run_data != nil {
		inner = (^Mount_Route_Data)(route.run_data).inner_plan
	}
	route._body_plan = body_plan_combine(route._chain_plan, inner)
	return true
}

// compile_fallback_chain joins the global middleware, the middleware of a group (if any) and the
// handler that answers a path with no route.
@(private)
compile_fallback_chain :: proc(
	root: ^App($S),
	group_ids: []int,
	terminal: proc(c: ^Ctx(S)) -> Res,
) -> []Chain_Entry(S) {
	total := chain_room(root, root.global_ids[:]) + chain_room(root, group_ids) + 1
	chain, err := make([]Chain_Entry(S), total, root.allocator)
	if err != nil {
		return nil
	}
	pos := 0
	chain_put(root, chain, &pos, root.global_ids[:])
	chain_put(root, chain, &pos, group_ids)
	chain[pos] = Chain_Entry(S){plain = terminal}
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

// app_compile flattens global, group and per-route middleware into one contiguous slice per route
// and builds the fallback chains.
app_compile :: proc(a: ^App($S)) {
	root := app_root(a)
	if root == nil {
		return
	}
	sync.mutex_lock(&root._compile_lock)
	defer sync.mutex_unlock(&root._compile_lock)
	app_compile_locked(root)
}

// app_compile_and_start compiles an app and counts one started user while it holds the compile lock.
@(private)
app_compile_and_start :: proc(root: ^App($S)) -> loop.Error {
	if root == nil {
		return .Invalid
	}
	sync.mutex_lock(&root._compile_lock)
	defer sync.mutex_unlock(&root._compile_lock)
	app_compile_locked(root)
	if err := app_compile_error(root); err != .None {
		return err
	}
	mount_mark_started(root, 1)
	return .None
}

// app_compile_locked does the compile of app_compile while the compile lock is held.
@(private)
app_compile_locked :: proc(root: ^App($S)) {
	if sync.atomic_load(&root._started) > 0 && root.compiled {
		return // Another server runs this app now and reads the compiled data.
	}
	chains_destroy(root, root.allocator)
	ok := mounts_prepare(root)
	ok = routes_compile(root, &root.routes) && ok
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
	root._not_found_body = body_chain_plan(root.not_found_chain)
	root._method_not_allowed_body = body_chain_plan(root.method_not_allowed_chain)
	ok = ok && root.not_found_chain != nil && root.method_not_allowed_chain != nil
	ok = fallbacks_compile(root, not_found, method_not_allowed) && ok
	ok = mount_fallbacks_compile(root) && ok
	ok = blocking_chains_check(root) && ok
	root.router.ignore_slash = root.options.trailing_slash == .Ignore
	router_compile(&root.router)
	for &host in root.hosts {
		host.router.ignore_slash = root.router.ignore_slash
		router_compile(&host.router)
	}
	ok = url_rules_compile(root) && ok
	ok = loop_parts_compile(root) && ok
	ok = ws_compile(root) && ok
	ok = openapi_compile(root) && ok
	app_flags_compute(root)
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

// app_flags_compute snapshots the feature tests of the request path into
// the one flag word _flags, so a request tests bits, not separate fields
// scattered over the app. Registration is closed once an app runs, so the
// snapshot cannot go stale while serving.
@(private)
app_flags_compute :: proc(root: ^App($S)) {
	flags: u32 = 0
	if root._url_rules_active {
		flags |= APP_FLAG_URL_RULES
	}
	if len(root.hosts) > 0 {
		flags |= APP_FLAG_HOSTS
	}
	if root._body_limits {
		flags |= APP_FLAG_BODY_LIMITS
	}
	if root._uploads {
		flags |= APP_FLAG_UPLOADS
	}
	if root.error_handler != nil {
		flags |= APP_FLAG_ERROR_HANDLER
	}
	root._flags = flags
}
