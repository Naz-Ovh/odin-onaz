package ono

import "base:intrinsics"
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

// Router_Def is one registered route. param_names has one name for each value a full match takes,
// and "" for a middle `*`. The last `optional` parameters may be missing from a match.
Router_Def :: struct {
	bit:         u8, // The method: see router_method.odin.
	pattern:     string,
	param_names: [dynamic]string,
	optional:    u8,
}

// Router keeps the registered definitions. router_compile turns them into flat read-only
// tables (see docs/feature/ono-router.md); router_match only reads those tables.
Router :: struct {
	allocator:    mem.Allocator,
	defs:         [dynamic]Router_Def,
	tables:       Router_Tables, // The lookups read this and compiled; the fields after them are for setup.
	compiled:     bool,
	ignore_slash: bool, // A trailing slash is ignored: a route also answers the path with the slash toggled.
	compile_err:  mem.Allocator_Error, // Why the last router_compile left the router not compiled.
	customs:      [dynamic]string, // Method names besides the standard ones, in the order of their bits.
	rules:        [dynamic]Router_Rule_Def, // Every rule of a pattern, compiled when the pattern was added.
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

// router_destroy releases every compiled table, definition, rule and pattern.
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
	for name in r.customs {
		delete(name, alloc)
	}
	delete(r.customs)
	for &rule in r.rules {
		delete(rule.src, alloc)
		delete(rule.dfa.trans, alloc)
	}
	delete(r.rules)
	r^ = {}
}

// router_rule_intern returns the index of the rule with this source, compiling it when it is new.
@(private)
router_rule_intern :: proc(r: ^Router, src: string) -> (index: int, err: Pattern_Error) {
	index = -1 // What or_return leaves in the first result.
	if i := rule_index(r.rules[:], src); i >= 0 {
		return i, .None
	}
	alloc := router_allocator(r)
	dfa := rule_compile(src, alloc) or_return
	src_copy, cerr := strings.clone(src, alloc)
	if cerr != nil {
		delete(dfa.trans, alloc)
		return -1, .Out_Of_Memory
	}
	if _, aerr := append(&r.rules, Router_Rule_Def{src = src_copy, dfa = dfa}); aerr != nil {
		delete(dfa.trans, alloc)
		delete(src_copy, alloc)
		return -1, .Out_Of_Memory
	}
	return len(r.rules) - 1, .None
}

// router_add registers method + pattern and returns its definition index.
// Static segments, :param segments (with a rule or a `?`), `*` segments and a trailing * wildcard
// are supported.
router_add :: proc(r: ^Router, method: Router_Method, pattern: string) -> (int, bool) {
	index, err := router_add_bit(r, u8(method), pattern)
	return index, err == .None
}

// router_add_bit registers a route for the method with this bit number (see router_method.odin).
// It returns the definition index, or -1 and the reason the pattern was refused.
@(private)
router_add_bit :: proc(r: ^Router, bit: u8, pattern: string) -> (index: int, err: Pattern_Error) {
	index = -1 // What or_return leaves in the first result.
	if r == nil {
		return -1, .Out_Of_Memory
	}
	info := validate_pattern(pattern) or_return
	if r.allocator.procedure == nil {
		r.allocator = context.allocator
	}
	alloc := r.allocator
	pat_copy, perr := strings.clone(pattern, alloc)
	if perr != nil {
		return -1, .Out_Of_Memory
	}
	param_names, nerr := make([dynamic]string, 0, max(info.slots, 1), alloc)
	if nerr != nil {
		delete(pat_copy, alloc)
		return -1, .Out_Of_Memory
	}
	fail :: proc(pat_copy: string, names: [dynamic]string, alloc: mem.Allocator, err: Pattern_Error) -> (int, Pattern_Error) {
		delete(pat_copy, alloc)
		delete(names)
		return -1, err
	}
	start := 1
	has := len(pat_copy) > 1
	for has {
		text, next, more := advance_segment(pat_copy, start)
		start = next
		has = more
		seg, _ := parse_segment(text, more)
		name := seg.name
		switch seg.kind {
		case .Static:
			continue
		case .Param:
			if len(seg.rule) > 0 {
				if _, rerr := router_rule_intern(r, seg.rule); rerr != .None {
					return fail(pat_copy, param_names, alloc, rerr)
				}
			}
		case .Star:
			name = ""
		case .Wild:
		}
		if _, aerr := append(&param_names, name); aerr != nil {
			return fail(pat_copy, param_names, alloc, .Out_Of_Memory)
		}
	}
	def_idx := len(r.defs)
	def := Router_Def{bit = bit, pattern = pat_copy, param_names = param_names, optional = u8(info.optional)}
	if _, aerr := append(&r.defs, def); aerr != nil {
		return fail(pat_copy, param_names, alloc, .Out_Of_Memory)
	}
	r.compiled = false
	return def_idx, .None
}

// router_compile builds the lookup tables. It must run after the last router_add and before
// router_match; a router that is not compiled finds nothing. If memory runs out, r.compiled stays
// false and r.compile_err tells why.
router_compile :: proc(r: ^Router) {
	if r == nil {
		return
	}
	tables_release(r)
	r.compile_err = compile_tables(r)
	r.compiled = r.compile_err == nil
	if !r.compiled {
		tables_release(r)
	}
}

// router_method_from_string maps a method name to its enum, or returns false.
router_method_from_string :: proc "contextless" (method: string) -> (Router_Method, bool) {
	mask := method_mask(method)
	if mask == 0 {
		return .Get, false
	}
	return Router_Method(intrinsics.count_trailing_zeros(mask)), true
}

@(private)
router_method_name :: proc "contextless" (m: Router_Method) -> string {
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

// router_lookup finds the route for path and the wanted method bit: a whole-path route first,
// then the tree. Methods of every route that fits the path but not the method go to seen.
@(private)
router_lookup :: #force_inline proc(t: ^Router_Tables, path: string, want: u32, vals: ^[MAX_PARAMS]Param, seen: ^u32) -> (entry: u32, count: int) {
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
	want := method_mask(method)
	if want == 0 && len(t.customs) > 0 {
		want = custom_method_bit(t, method)
	}
	head := want == BIT_HEAD
	if head && t.methods & BIT_HEAD == 0 {
		// No route has the HEAD method, so the search for it would find nothing and the GET search decides.
		want = BIT_GET
		head = false
	}
	scratch: [MAX_PARAMS]Param = ---
	vals := params if params != nil else &scratch
	seen: u32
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
		return Router_Result{status = .Method_Not_Allowed, route_index = -1, allow = build_allow(t, seen, allow_buf)}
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
		first := t.routes[route].keys
		if first >= ROUTE_DROPS {
			return router_found_drops(t, route, n, vals)
		}
		keys := t.keys[first:]
		for i in 0 ..< n {
			vals[i].key = keys[i]
		}
	}
	return Router_Result{status = .Found, route_index = route, param_count = n}
}

// router_found_drops is router_found for a route with a middle `*`: its value was taken like the
// others, and now it is left out, so the names that follow move up.
@(private)
router_found_drops :: #force_no_inline proc "contextless" (t: ^Router_Tables, route, n: int, vals: ^[MAX_PARAMS]Param) -> Router_Result {
	keys := t.keys[t.routes[route].keys & ~ROUTE_DROPS:]
	kept := 0
	for i in 0 ..< n {
		if len(keys[i]) > 0 {
			vals[kept] = Param{key = keys[i], value = vals[i].value}
			kept += 1
		}
	}
	return Router_Result{status = .Found, route_index = route, param_count = kept}
}
