package server

import "core:mem"
import "core:strings"

Route_Result :: enum {
	Found,
	Not_Found,
	Method_Not_Allowed,
}

Route :: struct {
	method:   string,
	pattern:  string,
	prefix:   string,
	wildcard: bool,
	handler:  Handler,
}

// Router matches an exact method and path first, then a trailing /*
// wildcard. Exact path matches win over wildcard matches across routes.
Router :: struct {
	routes:    [dynamic]Route,
	allocator: mem.Allocator,
}

@(private)
router_allocator :: proc (r: ^Router) -> mem.Allocator {
	if r != nil && r.allocator.procedure != nil {
		return r.allocator
	}
	return context.allocator
}

// router_init prepares a router. A zero Router is also valid and starts
// using context.allocator on the first add.
router_init :: proc (r: ^Router, allocator := context.allocator) {
	if r == nil {
		return
	}
	r^ = Router{allocator = allocator}
}

// router_destroy releases owned route method and pattern strings.
router_destroy :: proc (r: ^Router) {
	if r == nil {
		return
	}
	alloc := router_allocator(r)
	for route in r.routes {
		delete(route.method, alloc)
		delete(route.pattern, alloc)
	}
	delete(r.routes)
	r^ = {}
}

@(private)
pattern_valid :: proc (pattern: string) -> (wildcard: bool, prefix: string, ok: bool) {
	if len(pattern) == 0 {
		return false, "", false
	}
	if len(pattern) >= 2 && pattern[len(pattern) - 2] == '/' && pattern[len(pattern) - 1] == '*' {
		return true, pattern[:len(pattern) - 2], true
	}
	if pattern[0] == '/' {
		return false, "", true
	}
	return false, "", false
}

// router_add registers a route. method is the exact HTTP method (case
// sensitive); pattern is an exact path or a path ending in /*
// (for example "/files/*"). Returns false for an invalid pattern, empty
// method, nil handler, or allocation failure.
@(require_results)
router_add :: proc (r: ^Router, method: string, pattern: string, handler: Handler) -> bool {
	if r == nil || len(method) == 0 || handler.on_request == nil {
		return false
	}
	wildcard, prefix, pok := pattern_valid(pattern)
	if !pok {
		return false
	}
	alloc := router_allocator(r)
	if r.allocator.procedure == nil {
		r.allocator = alloc
	}
	if r.routes == nil {
		r.routes = make([dynamic]Route, 0, 8, alloc)
	}
	method_copy, merr := strings.clone(method, alloc)
	if merr != nil {
		return false
	}
	pattern_copy, perr := strings.clone(pattern, alloc)
	if perr != nil {
		delete(method_copy, alloc)
		return false
	}
	route := Route{
		method = method_copy,
		pattern = pattern_copy,
		wildcard = wildcard,
		handler = handler,
	}
	if wildcard {
		route.prefix = pattern_copy[:len(prefix)]
	}
	if _, aerr := append(&r.routes, route); aerr != nil {
		delete(method_copy, alloc)
		delete(pattern_copy, alloc)
		return false
	}
	return true
}

@(private)
route_path_matches :: proc "contextless" (route: ^Route, path: string) -> bool {
	if !route.wildcard {
		return path == route.pattern
	}
	base := route.prefix
	if len(base) == 0 {
		return len(path) > 0 && path[0] == '/'
	}
	if len(path) < len(base) || path[:len(base)] != base {
		return false
	}
	return len(path) == len(base) || path[len(base)] == '/'
}

@(private)
find_route :: proc "contextless" (r: ^Router, method: string, path: string, wildcard: bool) -> (Handler, bool) {
	for &route in r.routes {
		if route.wildcard != wildcard {
			continue
		}
		if route.method == method && route_path_matches(&route, path) {
			return route.handler, true
		}
	}
	return {}, false
}

@(private)
allow_add :: proc "contextless" (out: []u8, used: ^int, method: string) -> bool {
	if len(method) == 0 {
		return true
	}
	for i := 0; i < used^; {
		j := i
		for j < used^ && out[j] != ',' {
			j += 1
		}
		if j - i == len(method) && string(out[i:j]) == method {
			return true
		}
		i = j + 1
	}
	add := len(method)
	if used^ > 0 {
		add += 2
	}
	if add > len(out) - used^ {
		return false
	}
	if used^ > 0 {
		out[used^] = ','
		out[used^ + 1] = ' '
		used^ += 2
	}
	copy(out[used^:used^ + len(method)], method)
	used^ += len(method)
	return true
}

// route_match resolves method and path against the router. Exact methods
// are tried before a HEAD-to-GET fallback, then wildcard routes; the
// resulting allow view (when method is not allowed) slices into allow_buf.
@(require_results)
route_match :: proc (r: ^Router, method: string, path: string, allow_buf: []u8) -> (handler: Handler, result: Route_Result, allow: string) {
	if r == nil {
		return {}, .Not_Found, ""
	}
	if h, ok := find_route(r, method, path, false); ok {
		return h, .Found, ""
	}
	if method == "HEAD" {
		if h, ok := find_route(r, "GET", path, false); ok {
			return h, .Found, ""
		}
	}
	if h, ok := find_route(r, method, path, true); ok {
		return h, .Found, ""
	}
	if method == "HEAD" {
		if h, ok := find_route(r, "GET", path, true); ok {
			return h, .Found, ""
		}
	}
	used := 0
	path_exists := false
	for &route in r.routes {
		if !route_path_matches(&route, path) {
			continue
		}
		path_exists = true
		_ = allow_add(allow_buf, &used, route.method)
		if route.method == "GET" {
			_ = allow_add(allow_buf, &used, "HEAD")
		}
	}
	if path_exists {
		return {}, .Method_Not_Allowed, string(allow_buf[:used])
	}
	return {}, .Not_Found, ""
}
