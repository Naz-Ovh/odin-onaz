package ono

import "core:mem"
import "core:strings"

Router_Method :: enum u8 {
	Get = 0,
	Head = 1,
	Post = 2,
	Put = 3,
	Patch = 4,
	Delete = 5,
	Options = 6,
}

Router_Status :: enum {
	Found,
	Not_Found,
	Method_Not_Allowed,
}

Router_Result :: struct {
	status:      Router_Status,
	route_index: int,
	param_count: int,
	allow:       string,
}

Router_Def :: struct {
	method:      Router_Method,
	pattern:     string,
	param_names: [dynamic]string,
}

// Router keeps the registered definitions. router_compile turns them into flat read-only
// tables (see docs/feature/ono-router.md); router_match only reads those tables.
Router :: struct {
	allocator: mem.Allocator,
	defs:      [dynamic]Router_Def,
	tables:    Router_Tables,
	compiled:  bool,
}

@(private)
router_allocator :: proc(r: ^Router) -> mem.Allocator {
	if r != nil && r.allocator.procedure != nil {
		return r.allocator
	}
	return context.allocator
}

// router_init prepares an empty router using allocator for setup storage.
router_init :: proc(r: ^Router, allocator := context.allocator) {
	if r == nil {
		return
	}
	r^ = Router{allocator = allocator}
}

// router_destroy releases every compiled table, definition and pattern.
router_destroy :: proc(r: ^Router) {
	if r == nil {
		return
	}
	alloc := router_allocator(r)
	tables_release(r)
	for &def in r.defs {
		delete(def.pattern, alloc)
		delete(def.param_names)
	}
	delete(r.defs)
	r^ = {}
}

// router_add registers method + pattern and returns its definition index.
// Static segments, :param segments and a trailing * wildcard are supported.
router_add :: proc(r: ^Router, method: Router_Method, pattern: string) -> (int, bool) {
	if r == nil {
		return -1, false
	}
	param_count, pok := validate_pattern(pattern)
	if !pok {
		return -1, false
	}
	if r.allocator.procedure == nil {
		r.allocator = context.allocator
	}
	alloc := r.allocator
	pat_copy, perr := strings.clone(pattern, alloc)
	if perr != nil {
		return -1, false
	}
	param_names, nerr := make([dynamic]string, 0, max(param_count, 1), alloc)
	if nerr != nil {
		delete(pat_copy, alloc)
		return -1, false
	}
	start := 1
	has := len(pat_copy) > 1
	for has {
		seg, next, nh := advance_segment(pat_copy, start)
		start = next
		has = nh
		name := ""
		if len(seg) > 0 && seg[0] == ':' {
			name = seg[1:]
		} else if string_starts_star(seg) {
			name = seg[1:] if len(seg) > 1 else "*"
		} else {
			continue
		}
		if _, err := append(&param_names, name); err != nil {
			delete(pat_copy, alloc)
			delete(param_names)
			return -1, false
		}
	}
	def_idx := len(r.defs)
	_, aerr := append(&r.defs, Router_Def{method = method, pattern = pat_copy, param_names = param_names})
	if aerr != nil {
		delete(pat_copy, alloc)
		delete(param_names)
		return -1, false
	}
	r.compiled = false
	return def_idx, true
}

// router_compile builds the lookup tables. It must run after the last router_add and before
// router_match; a router that is not compiled finds nothing. If memory runs out, r.compiled stays false.
router_compile :: proc(r: ^Router) {
	if r == nil {
		return
	}
	tables_release(r)
	r.compiled = compile_tables(r) == nil
	if !r.compiled {
		tables_release(r)
	}
}

// router_method_from_string maps a method name to its enum, or returns false.
router_method_from_string :: proc(method: string) -> (Router_Method, bool) {
	switch len(method) {
	case 3:
		if method[0] == 'G' && method[1] == 'E' && method[2] == 'T' {
			return .Get, true
		}
		if method[0] == 'P' && method[1] == 'U' && method[2] == 'T' {
			return .Put, true
		}
	case 4:
		if method[0] == 'P' && method[1] == 'O' && method[2] == 'S' && method[3] == 'T' {
			return .Post, true
		}
		if method[0] == 'H' && method[1] == 'E' && method[2] == 'A' && method[3] == 'D' {
			return .Head, true
		}
	case 5:
		if method == "PATCH" {
			return .Patch, true
		}
	case 6:
		if method == "DELETE" {
			return .Delete, true
		}
	case 7:
		if method == "OPTIONS" {
			return .Options, true
		}
	}
	return .Get, false
}

@(private)
router_method_name :: proc(m: Router_Method) -> string {
	switch m {
	case .Get:
		return "GET"
	case .Head:
		return "HEAD"
	case .Post:
		return "POST"
	case .Put:
		return "PUT"
	case .Patch:
		return "PATCH"
	case .Delete:
		return "DELETE"
	case .Options:
		return "OPTIONS"
	}
	return ""
}

@(private)
build_allow :: proc(mask: u16, out: []u8) -> string {
	used := 0
	for i in 0 ..< len(Router_Method) {
		if mask & (u16(1) << u16(i)) == 0 {
			continue
		}
		name := router_method_name(Router_Method(i))
		add := len(name)
		if used > 0 {
			add += 2
		}
		if add > len(out) - used {
			return transmute(string)out[:used]
		}
		if used > 0 {
			out[used] = ','
			out[used + 1] = ' '
			used += 2
		}
		copy(out[used:used + len(name)], name)
		used += len(name)
	}
	return transmute(string)out[:used]
}

// router_lookup finds the route for path and the wanted method bit: a whole-path route first,
// then the tree. Methods of every route that fits the path but not the method go to seen.
@(private)
router_lookup :: #force_inline proc(t: ^Router_Tables, path: string, want: u16, vals: ^[MAX_PARAMS]Param, seen: ^u16) -> (entry: u32, count: int) {
	if t.static_n > 0 {
		if leaf := static_find(t, path); leaf != ROUTER_NONE {
			if e := leaf_find(t, leaf, want, seen); e != ROUTER_NONE {
				return e, 0
			}
		}
	}
	if len(t.nodes) > 0 {
		return tree_search(t, path, want, vals, seen)
	}
	return ROUTER_NONE, 0
}

// router_match resolves method + path without allocating. Parameters are
// written into params and keys come from the matched route definition.
// Only the first param_count entries of params are written.
router_match :: proc (
	r: ^Router,
	method: string,
	path: string,
	params: ^[MAX_PARAMS]Param,
	allow_buf: []u8,
) -> Router_Result {
	if r == nil || !r.compiled || len(path) == 0 || path[0] != '/' {
		return Router_Result{status = .Not_Found, route_index = -1}
	}
	t := &r.tables
	want := u16(0)
	if m, known := router_method_from_string(method); known {
		want = u16(1) << u16(m)
	}
	head := want == BIT_HEAD
	if head && t.methods & BIT_HEAD == 0 {
		// No route has the HEAD method, so the search for it would find nothing and the GET search decides.
		want = BIT_GET
		head = false
	}
	scratch: [MAX_PARAMS]Param = ---
	vals := params if params != nil else &scratch
	seen: u16
	entry, count := router_lookup(t, path, want, vals, &seen)
	if entry == ROUTER_NONE && head {
		entry, count = router_lookup(t, path, BIT_GET, vals, &seen)
	}
	if entry != ROUTER_NONE {
		return router_found(t, entry, count, vals)
	}
	if seen != 0 {
		if seen & BIT_GET != 0 {
			seen |= BIT_HEAD
		}
		return Router_Result{status = .Method_Not_Allowed, route_index = -1, allow = build_allow(seen, allow_buf)}
	}
	return Router_Result{status = .Not_Found, route_index = -1}
}

// router_found adds the names to the values the search wrote, and returns the result for entry.
// A route that ends in `*` has one more parameter than the search took when the `*` matched nothing.
// Bounds checks stay on. tables_check proved route < len(routes), keys + n <= len(keys) and n <= MAX_PARAMS.
@(private)
router_found :: #force_inline proc "contextless" (t: ^Router_Tables, entry: u32, count: int, vals: ^[MAX_PARAMS]Param) -> Router_Result {
	route := int(entry & ENTRY_MASK)
	n := int(entry >> ENTRY_BITS)
	if n > 0 {
		if count < n {
			vals[count].value = ""
		}
		keys := t.keys[t.routes[route].keys:]
		for i in 0 ..< n {
			vals[i].key = keys[i]
		}
	}
	return Router_Result{status = .Found, route_index = route, param_count = n}
}
