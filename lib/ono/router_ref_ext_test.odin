package ono

import "core:strings"

// This file holds the plain reference matcher for the routing features that router_ref_test.odin does
// not know: rules, the middle `*`, optional parameters, a trailing slash that is ignored, custom
// methods and `all`. It does not share code with the router. It expands every definition into the
// shapes the router registers (the optional variants and the slash aliases), lists the shapes that fit
// the path, puts them in the documented order and picks the first one that answers the method.
//
// The order, segment by segment: static, rules (the rule that was added first at that place first),
// plain `:param`, middle `*`, trailing `*`. A shape that ends before a trailing `*` comes first. Shapes
// that are equal share one place: the exact method wins there, then `all`. A real definition wins over
// a variant or alias of another one, and an earlier definition wins over a later one.

@(private)
Ext_Kind :: enum {
	Static,
	Rule,
	Plain,
	Star, // A middle `*`: one non-empty segment, no value.
	Wild, // A trailing `*`.
}

@(private)
Ext_Seg :: struct {
	kind: Ext_Kind,
	text: string, // Static text, or the name of a value.
	rule: int, // Index in EXT_RULES.
}

@(private)
Ext_Def :: struct {
	method:   string,
	all:      bool,
	pattern:  string,
	segs:     []Ext_Seg,
	optional: int, // Optional parameters at the end of segs.
}

// Ext_Shape is one pattern that the router registers for a definition.
@(private)
Ext_Shape :: struct {
	def:       int,
	segs:      []Ext_Seg,
	synthetic: bool, // A variant without optional parameters, or a slash alias.
}

@(private)
Ext_Rule :: struct {
	src:  string,
	fits: proc(s: string) -> bool,
}

@(private)
ext_all_of :: proc(s: string, ok: proc(c: u8) -> bool) -> bool {
	for c in transmute([]u8)s {
		if !ok(c) {
			return false
		}
	}
	return true
}

@(private)
ext_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private)
ext_word_char :: proc(c: u8) -> bool {
	return ext_digit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
}

@(private)
EXT_RULES := [?]Ext_Rule{
	{`[0-9]+`, proc(s: string) -> bool {return len(s) > 0 && ext_all_of(s, ext_digit)}},
	{`\d{2,3}`, proc(s: string) -> bool {return len(s) >= 2 && len(s) <= 3 && ext_all_of(s, ext_digit)}},
	{`(a|b|ab)`, proc(s: string) -> bool {return s == "a" || s == "b" || s == "ab"}},
	{`[a-c]+`, proc(s: string) -> bool {return len(s) > 0 && ext_all_of(s, proc(c: u8) -> bool {return c >= 'a' && c <= 'c'})}},
	{`ab?c`, proc(s: string) -> bool {return s == "ac" || s == "abc"}},
	{`x\w*`, proc(s: string) -> bool {return len(s) > 0 && s[0] == 'x' && ext_all_of(s[1:], ext_word_char)}},
	{`users?`, proc(s: string) -> bool {return s == "user" || s == "users"}},
}

@(private)
ext_seg_same :: proc(a, b: Ext_Seg) -> bool {
	if a.kind != b.kind {
		return false
	}
	#partial switch a.kind {
	case .Static:
		return a.text == b.text
	case .Rule:
		return a.rule == b.rule
	}
	return true
}

@(private)
ext_segs_same :: proc(a, b: []Ext_Seg) -> bool {
	if len(a) != len(b) {
		return false
	}
	for seg, i in a {
		if !ext_seg_same(seg, b[i]) {
			return false
		}
	}
	return true
}

// ext_alias returns the segments with the trailing slash toggled, or false when there is no alias.
@(private)
ext_alias :: proc(segs: []Ext_Seg, allocator := context.allocator) -> ([]Ext_Seg, bool) {
	if len(segs) == 0 || segs[len(segs) - 1].kind == .Wild {
		return nil, false
	}
	last := segs[len(segs) - 1]
	if last.kind == .Static && last.text == "" {
		return segs[:len(segs) - 1], true
	}
	out := make([]Ext_Seg, len(segs) + 1, allocator)
	copy(out, segs)
	out[len(segs)] = Ext_Seg{kind = .Static}
	return out, true
}

// ext_shapes lists the shapes in the order the router adds them.
@(private)
ext_shapes :: proc(defs: []Ext_Def, ignore_slash: bool, allocator := context.allocator) -> []Ext_Shape {
	shapes := make([dynamic]Ext_Shape, allocator)
	for def, i in defs {
		for kept in 0 ..= def.optional {
			shown := def.segs[:len(def.segs) - (def.optional - kept)]
			append(&shapes, Ext_Shape{def = i, segs = shown, synthetic = kept < def.optional})
			if alias, ok := ext_alias(shown, allocator); ok && ignore_slash {
				append(&shapes, Ext_Shape{def = i, segs = alias, synthetic = true})
			}
		}
	}
	return shapes[:]
}

// ext_birth returns the first shape that has the same segments as shape s before i and the same segment i.
@(private)
ext_birth :: proc(shapes: []Ext_Shape, s, i: int) -> int {
	for t, k in shapes {
		if len(t.segs) > i && ext_segs_same(t.segs[:i], shapes[s].segs[:i]) && ext_seg_same(t.segs[i], shapes[s].segs[i]) {
			return k
		}
	}
	return s
}

// Ext_Fit is a shape that fits the path. A trailing `*` that matches nothing, with no slash before
// that nothing, is stored at the place of the shape without it, as a variant: n is then one less.
@(private)
Ext_Fit :: struct {
	shape:     int,
	n:         int, // Segments that count for the place.
	synthetic: bool,
}

@(private)
ext_fit_segs :: proc(shapes: []Ext_Shape, f: Ext_Fit) -> []Ext_Seg {
	return shapes[f.shape].segs[:f.n]
}

@(private)
ext_before :: proc(shapes: []Ext_Shape, a, b: Ext_Fit) -> bool {
	sa, sb := ext_fit_segs(shapes, a), ext_fit_segs(shapes, b)
	for i in 0 ..< min(len(sa), len(sb)) {
		if sa[i].kind != sb[i].kind {
			return sa[i].kind < sb[i].kind
		}
		if sa[i].kind == .Rule && sa[i].rule != sb[i].rule {
			return ext_birth(shapes, a.shape, i) < ext_birth(shapes, b.shape, i)
		}
	}
	if len(sa) != len(sb) {
		return len(sa) < len(sb)
	}
	if a.synthetic != b.synthetic {
		return !a.synthetic
	}
	return a.shape < b.shape
}

// ext_fits tells whether the shape fits the path, and what its values are.
@(private)
ext_fits :: proc(segs: []Ext_Seg, path: string, out: ^Ref_Result, allocator := context.allocator) -> bool {
	path_segs: []string
	if len(path) > 1 {
		path_segs, _ = strings.split(path[1:], "/", allocator)
	}
	out.count = 0
	offset := 1
	for seg, i in segs {
		if seg.kind == .Wild {
			value := path[offset:] if i < len(path_segs) else ""
			out.params[out.count] = Ref_Param{seg.text, value}
			out.count += 1
			return true
		}
		if i >= len(path_segs) {
			return false
		}
		text := path_segs[i]
		switch seg.kind {
		case .Static:
			if text != seg.text {
				return false
			}
		case .Rule:
			if len(text) == 0 || !EXT_RULES[seg.rule].fits(text) {
				return false
			}
			out.params[out.count] = Ref_Param{seg.text, text}
			out.count += 1
		case .Plain:
			if len(text) == 0 {
				return false
			}
			out.params[out.count] = Ref_Param{seg.text, text}
			out.count += 1
		case .Star:
			if len(text) == 0 {
				return false
			}
		case .Wild:
		}
		offset += len(text) + 1
	}
	return len(segs) == len(path_segs)
}

// ext_pick returns the shape of the first place whose routes answer the method, or -1. With allow_all
// a place without the method answers with its `all` route.
@(private)
ext_pick :: proc(defs: []Ext_Def, shapes: []Ext_Shape, fit: []Ext_Fit, method: string, allow_all: bool) -> int {
	for at := 0; at < len(fit); {
		end := at + 1
		for end < len(fit) && ext_segs_same(ext_fit_segs(shapes, fit[at]), ext_fit_segs(shapes, fit[end])) {
			end += 1
		}
		for k in at ..< end {
			if d := defs[shapes[fit[k].shape].def]; !d.all && d.method == method {
				return fit[k].shape
			}
		}
		if allow_all {
			for k in at ..< end {
				if defs[shapes[fit[k].shape].def].all {
					return fit[k].shape
				}
			}
		}
		at = end
	}
	return -1
}

// ext_match answers one request from the definitions alone. customs are the custom method names in the
// order the router numbered them.
@(private)
ext_match :: proc(defs: []Ext_Def, shapes: []Ext_Shape, customs: []string, method, path: string, allocator := context.allocator) -> Ref_Result {
	res := Ref_Result{status = .Not_Found, route = -1}
	if len(path) == 0 || path[0] != '/' {
		return res
	}
	fit := make([dynamic]Ext_Fit, allocator)
	scratch: Ref_Result
	nsegs := strings.count(path[1:], "/") + 1 if len(path) > 1 else 0
	for shape, i in shapes {
		if ext_fits(shape.segs, path, &scratch, allocator) {
			f := Ext_Fit{shape = i, n = len(shape.segs), synthetic = shape.synthetic}
			if f.n > 0 && shape.segs[f.n - 1].kind == .Wild && nsegs == f.n - 1 {
				f.n -= 1
				f.synthetic = true
			}
			append(&fit, f)
		}
	}
	for k in 1 ..< len(fit) { // Insertion sort by the documented order.
		for j := k; j > 0 && ext_before(shapes, fit[j], fit[j - 1]); j -= 1 {
			fit[j], fit[j - 1] = fit[j - 1], fit[j]
		}
	}
	best := -1
	if method == "HEAD" {
		best = ext_pick(defs, shapes, fit[:], "HEAD", false)
		if best < 0 {
			best = ext_pick(defs, shapes, fit[:], "GET", true)
		}
	} else {
		best = ext_pick(defs, shapes, fit[:], method, true)
	}
	if best >= 0 {
		_ = ext_fits(shapes[best].segs, path, &res, allocator)
		res.status = .Found
		res.route = shapes[best].def
		return res
	}
	if len(fit) == 0 {
		return res
	}
	res.status = .Method_Not_Allowed
	has := make(map[string]bool, allocator)
	for f in fit {
		d := defs[shapes[f.shape].def]
		if !d.all {
			has[d.method] = true
		}
	}
	if has["GET"] {
		has["HEAD"] = true
	}
	sb := strings.builder_make(allocator)
	for m in Router_Method {
		ext_allow_add(&sb, router_method_name(m), has)
	}
	for name in customs {
		ext_allow_add(&sb, name, has)
	}
	res.allow = strings.to_string(sb)
	return res
}

@(private)
ext_allow_add :: proc(sb: ^strings.Builder, name: string, has: map[string]bool) {
	if has[name] {
		if strings.builder_len(sb^) > 0 {
			strings.write_string(sb, ", ")
		}
		strings.write_string(sb, name)
	}
}
