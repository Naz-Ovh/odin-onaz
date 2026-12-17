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

Router_Edge :: struct {
	segment: string,
	child:   int,
}

Router_Node :: struct {
	static_children: [dynamic]Router_Edge,
	param_child:     int,
	wildcard_child:  int,
	routes:          [dynamic]int,
}

// Router is a flat segment trie compiled read-only before serving. Matching
// reads only the node, edge, route and definition slices and allocates nothing.
Router :: struct {
	allocator: mem.Allocator,
	defs:      [dynamic]Router_Def,
	nodes:     [dynamic]Router_Node,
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

// router_destroy releases every compiled node, edge, definition and pattern.
router_destroy :: proc(r: ^Router) {
	if r == nil {
		return
	}
	alloc := router_allocator(r)
	for &def in r.defs {
		delete(def.pattern, alloc)
		delete(def.param_names)
	}
	for &node in r.nodes {
		delete(node.static_children)
		delete(node.routes)
	}
	delete(r.defs)
	delete(r.nodes)
	r^ = {}
}

@(private)
router_new_node :: proc(r: ^Router) -> int {
	node := Router_Node{
		static_children = make([dynamic]Router_Edge, 0, 2, r.allocator),
		param_child = -1,
		wildcard_child = -1,
		routes = make([dynamic]int, 0, 1, r.allocator),
	}
	idx := len(r.nodes)
	append(&r.nodes, node)
	return idx
}

// advance_segment returns the next slash-delimited segment and the state for
// the following segment. A trailing slash yields one final empty segment.
@(private)
advance_segment :: proc(path: string, start: int) -> (seg: string, next: int, has_next: bool) {
	i := start
	for i < len(path) && path[i] != '/' {
		i += 1
	}
	seg = path[start:i]
	if i < len(path) {
		return seg, i + 1, true
	}
	return seg, len(path), false
}

@(private)
string_starts_star :: proc(s: string) -> bool {
	return len(s) > 0 && s[0] == '*'
}

@(private)
validate_pattern :: proc(pattern: string) -> (param_count: int, ok: bool) {
	if len(pattern) == 0 || pattern[0] != '/' {
		return 0, false
	}
	if len(pattern) == 1 {
		return 0, true
	}
	start := 1
	has := true
	for has {
		seg, next, nh := advance_segment(pattern, start)
		start = next
		has = nh
		if len(seg) == 0 {
			continue
		}
		if seg[0] == ':' {
			if len(seg) == 1 {
				return 0, false
			}
			param_count += 1
			if param_count > MAX_PARAMS {
				return 0, false
			}
		} else if string_starts_star(seg) {
			param_count += 1
			if param_count > MAX_PARAMS || nh {
				return 0, false
			}
		}
	}
	return param_count, true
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
	if len(r.nodes) == 0 {
		_ = router_new_node(r)
	}
	pat_copy, perr := strings.clone(pattern, alloc)
	if perr != nil {
		return -1, false
	}
	param_names := make([dynamic]string, 0, max(param_count, 1), alloc)
	node_idx := 0
	if len(pat_copy) > 1 {
		start := 1
		has := true
		for has {
			seg, next, nh := advance_segment(pat_copy, start)
			start = next
			has = nh
			if len(seg) > 0 && seg[0] == ':' {
				append(&param_names, seg[1:])
				child := r.nodes[node_idx].param_child
				if child < 0 {
					child = router_new_node(r)
					r.nodes[node_idx].param_child = child
				}
				node_idx = child
			} else if string_starts_star(seg) {
				if len(seg) > 1 {
					append(&param_names, seg[1:])
				} else {
					append(&param_names, "*")
				}
				child := r.nodes[node_idx].wildcard_child
				if child < 0 {
					child = router_new_node(r)
					r.nodes[node_idx].wildcard_child = child
				}
				node_idx = child
			} else {
				child := -1
				for edge in r.nodes[node_idx].static_children {
					if edge.segment == seg {
						child = edge.child
						break
					}
				}
				if child < 0 {
					child = router_new_node(r)
					append(&r.nodes[node_idx].static_children, Router_Edge{segment = seg, child = child})
				}
				node_idx = child
			}
		}
	}
	def_idx := len(r.defs)
	append(&r.defs, Router_Def{method = method, pattern = pat_copy, param_names = param_names})
	append(&r.nodes[node_idx].routes, def_idx)
	r.compiled = false
	return def_idx, true
}

// router_compile sorts static child edges for deterministic read-only use.
router_compile :: proc(r: ^Router) {
	if r == nil {
		return
	}
	for i in 0 ..< len(r.nodes) {
		edges := r.nodes[i].static_children[:]
		for j in 1 ..< len(edges) {
			k := j
			for k > 0 && edges[k].segment < edges[k - 1].segment {
				edges[k], edges[k - 1] = edges[k - 1], edges[k]
				k -= 1
			}
		}
	}
	r.compiled = true
}

router_method_from_string :: proc(method: string) -> (Router_Method, bool) {
	switch method {
	case "GET":
		return .Get, true
	case "HEAD":
		return .Head, true
	case "POST":
		return .Post, true
	case "PUT":
		return .Put, true
	case "PATCH":
		return .Patch, true
	case "DELETE":
		return .Delete, true
	case "OPTIONS":
		return .Options, true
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
method_bit :: proc(m: Router_Method) -> u16 {
	return u16(1) << u16(m)
}

@(private)
methods_mask_for :: proc(m: Router_Method) -> u16 {
	mask := method_bit(m)
	if m == .Get {
		mask |= method_bit(.Head)
	}
	return mask
}

@(private)
Router_Search :: struct {
	r:             ^Router,
	path:          string,
	target_method: Router_Method,
	target_valid:  bool,
	values:        [MAX_PARAMS]string,
	allowed_mask:  u16,
	path_exists:   bool,
	found:         bool,
	found_def:     int,
	found_count:   int,
}

@(private)
search_match_terminal :: proc(sc: ^Router_Search, node_idx: int, count: int) -> bool {
	node := &sc.r.nodes[node_idx]
	if len(node.routes) == 0 {
		return false
	}
	sc.path_exists = true
	for def_idx in node.routes {
		def := &sc.r.defs[def_idx]
		sc.allowed_mask |= methods_mask_for(def.method)
		if sc.target_valid && def.method == sc.target_method && !sc.found {
			sc.found = true
			sc.found_def = def_idx
			sc.found_count = count
			return true
		}
	}
	return false
}

@(private)
search_node :: proc(sc: ^Router_Search, node_idx: int, start: int, has_seg: bool, count: int) -> bool {
	node := &sc.r.nodes[node_idx]
	if !has_seg {
		if search_match_terminal(sc, node_idx, count) {
			return true
		}
		if node.wildcard_child >= 0 && count < MAX_PARAMS {
			sc.values[count] = ""
			if search_match_terminal(sc, node.wildcard_child, count + 1) {
				return true
			}
		}
		return false
	}
	seg, next, next_has := advance_segment(sc.path, start)
	for edge in node.static_children {
		if edge.segment == seg {
			if search_node(sc, edge.child, next, next_has, count) {
				return true
			}
		}
	}
	if node.param_child >= 0 && len(seg) > 0 && count < MAX_PARAMS {
		sc.values[count] = seg
		if search_node(sc, node.param_child, next, next_has, count + 1) {
			return true
		}
	}
	if node.wildcard_child >= 0 && count < MAX_PARAMS {
		sc.values[count] = sc.path[start:]
		if search_match_terminal(sc, node.wildcard_child, count + 1) {
			return true
		}
	}
	return false
}

@(private)
build_allow :: proc(mask: u16, out: []u8) -> string {
	used := 0
	for i in 0 ..< 7 {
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

// router_match resolves method + path without allocating. Parameters are
// written into params and keys come from the matched route definition.
router_match :: proc (
	r: ^Router,
	method: string,
	path: string,
	params: ^[MAX_PARAMS]Param,
	allow_buf: []u8,
) -> Router_Result {
	if r == nil || len(path) == 0 || path[0] != '/' {
		return Router_Result{status = .Not_Found, route_index = -1}
	}
	if params != nil {
		params^ = [MAX_PARAMS]Param{}
	}
	if len(r.nodes) == 0 {
		return Router_Result{status = .Not_Found, route_index = -1}
	}
	target, valid := router_method_from_string(method)
	sc := Router_Search{
		r = r,
		path = path,
		target_method = target,
		target_valid = valid,
		values = {},
		allowed_mask = 0,
		path_exists = false,
		found = false,
		found_def = -1,
		found_count = 0,
	}
	has_seg := len(path) > 1
	_ = search_node(&sc, 0, 1, has_seg, 0)
	if !sc.found && valid && method == "HEAD" {
		sc.target_method = .Get
		sc.target_valid = true
		_ = search_node(&sc, 0, 1, has_seg, 0)
	}
	if sc.found {
		def := &r.defs[sc.found_def]
		n := sc.found_count
		if n > MAX_PARAMS {
			n = MAX_PARAMS
		}
		if params != nil {
			for i in 0 ..< n {
				key := "*"
				if i < len(def.param_names) {
					key = def.param_names[i]
				}
				params[i] = Param{key = key, value = sc.values[i]}
			}
		}
		return Router_Result{
			status = .Found,
			route_index = sc.found_def,
			param_count = n,
			allow = "",
		}
	}
	if sc.path_exists {
		return Router_Result{
			status = .Method_Not_Allowed,
			route_index = -1,
			param_count = 0,
			allow = build_allow(sc.allowed_mask, allow_buf),
		}
	}
	return Router_Result{status = .Not_Found, route_index = -1}
}
