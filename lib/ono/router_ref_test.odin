package ono

import "core:strings"

// This file holds a plain reference matcher for the router tests. It does not share code with the
// router. It lists every pattern that fits the path, puts them in the documented order (at each
// segment: static, then `:param`, then `*`; a route that ends before a `*` comes first; equal
// shapes by registration) and takes the first one with the wanted method.

@(private)
Ref_Kind :: enum {
	Static,
	Param,
	Wild,
}

@(private)
Ref_Seg :: struct {
	kind: Ref_Kind,
	text: string, // Static text, or the parameter name.
}

@(private)
Ref_Def :: struct {
	method:  Router_Method,
	pattern: string,
	segs:    []Ref_Seg,
}

@(private)
Ref_Param :: struct {
	key:   string,
	value: string,
}

@(private)
Ref_Result :: struct {
	status: Router_Status,
	route:  int,
	params: [MAX_PARAMS]Ref_Param,
	count:  int,
	allow:  string,
}

// ref_pattern_segs splits a valid pattern at its slashes. "/" has no segments.
@(private)
ref_pattern_segs :: proc(pattern: string, allocator := context.allocator) -> []Ref_Seg {
	if len(pattern) <= 1 {
		return nil
	}
	parts, _ := strings.split(pattern[1:], "/", allocator)
	segs := make([]Ref_Seg, len(parts), allocator)
	for part, i in parts {
		switch {
		case len(part) > 0 && part[0] == ':':
			segs[i] = Ref_Seg{kind = .Param, text = part[1:]}
		case len(part) > 0 && part[0] == '*':
			segs[i] = Ref_Seg{kind = .Wild, text = part[1:] if len(part) > 1 else "*"}
		case:
			segs[i] = Ref_Seg{kind = .Static, text = part}
		}
	}
	return segs
}

// ref_fits tells whether the pattern fits the path, and what its parameters are.
@(private)
ref_fits :: proc(segs: []Ref_Seg, path: string, out: ^Ref_Result, allocator := context.allocator) -> bool {
	path_segs: []string
	if len(path) > 1 {
		path_segs, _ = strings.split(path[1:], "/", allocator)
	}
	out.count = 0
	offset := 1 // Where path segment i starts in path.
	for seg, i in segs {
		switch seg.kind {
		case .Wild:
			value := path[offset:] if i < len(path_segs) else ""
			out.params[out.count] = Ref_Param{seg.text, value}
			out.count += 1
			return true
		case .Param:
			if i >= len(path_segs) || len(path_segs[i]) == 0 {
				return false
			}
			out.params[out.count] = Ref_Param{seg.text, path_segs[i]}
			out.count += 1
		case .Static:
			if i >= len(path_segs) || path_segs[i] != seg.text {
				return false
			}
		}
		offset += len(path_segs[i]) + 1
	}
	return len(segs) == len(path_segs)
}

// ref_before tells whether pattern a is tried before pattern b, for patterns that fit one path.
@(private)
ref_before :: proc(a, b: []Ref_Seg, a_index, b_index: int) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		if a[i].kind != b[i].kind {
			return a[i].kind < b[i].kind
		}
	}
	if len(a) != len(b) {
		return len(a) < len(b)
	}
	return a_index < b_index
}

@(private)
ref_method :: proc(name: string) -> (Router_Method, bool) {
	for m in Router_Method {
		if router_method_name(m) == name {
			return m, true
		}
	}
	return .Get, false
}

// ref_find returns the first fitting route of the method, in the documented order.
@(private)
ref_find :: proc(defs: []Ref_Def, fit: []int, method: Router_Method, out: ^Ref_Result, path: string, allocator := context.allocator) -> bool {
	best := -1
	for i in fit {
		if defs[i].method != method {
			continue
		}
		if best < 0 || ref_before(defs[i].segs, defs[best].segs, i, best) {
			best = i
		}
	}
	if best < 0 {
		return false
	}
	_ = ref_fits(defs[best].segs, path, out, allocator)
	out.status = .Found
	out.route = best
	return true
}

// ref_match answers one request from the definitions alone.
@(private)
ref_match :: proc(defs: []Ref_Def, method, path: string, allocator := context.allocator) -> Ref_Result {
	res := Ref_Result{status = .Not_Found, route = -1}
	if len(path) == 0 || path[0] != '/' {
		return res
	}
	fit := make([dynamic]int, allocator)
	scratch: Ref_Result
	mask: u16
	for def, i in defs {
		if ref_fits(def.segs, path, &scratch, allocator) {
			append(&fit, i)
			mask |= u16(1) << u16(def.method)
			if def.method == .Get {
				mask |= u16(1) << u16(Router_Method.Head)
			}
		}
	}
	m, known := ref_method(method)
	if known && ref_find(defs, fit[:], m, &res, path, allocator) {
		return res
	}
	if known && m == .Head && ref_find(defs, fit[:], .Get, &res, path, allocator) {
		return res
	}
	if len(fit) > 0 {
		res.status = .Method_Not_Allowed
		sb := strings.builder_make(allocator)
		for bit in Router_Method {
			if mask & (u16(1) << u16(bit)) != 0 {
				if strings.builder_len(sb) > 0 {
					strings.write_string(&sb, ", ")
				}
				strings.write_string(&sb, router_method_name(bit))
			}
		}
		res.allow = strings.to_string(sb)
	}
	return res
}
