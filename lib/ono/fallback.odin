package ono

import "core:mem"

// A 404 or 405 under the prefix of a group that has middleware runs the global and the group
// middleware first, so that logging, CORS preflight and login also cover paths with no route.
// app_compile makes one Fallback_Group for each group with middleware. A request that no route
// answers looks for the group whose prefix covers its path, and the longest prefix wins. A prefix
// is matched by whole segments: `/api` covers `/api` and `/api/x`, not `/apix`. A `:name` segment of
// a prefix takes any one segment, and a rule must match it. The routes that match pay nothing.

// Prefix_Kind tells how one segment of a group prefix matches.
@(private)
Prefix_Kind :: enum u8 {
	Static, // The segment is the text.
	Any, // Any non-empty segment: `:name` and a middle `*`.
	Rule, // A non-empty segment that the rule matches.
}

// Prefix_Seg is one segment of a group prefix. The text belongs to the prefix of the group.
@(private)
Prefix_Seg :: struct {
	kind: Prefix_Kind,
	text: string,
	rule: int, // Index in Router.rules.
}

// group_check_prefix notes a prefix that has a bad segment or rule, and compiles its rules, so
// that app_compile finds them. The routes under the prefix would be refused as well.
@(private)
group_check_prefix :: proc(root: ^App($S), prefix: string) {
	start := 1 if len(prefix) > 0 && prefix[0] == '/' else 0
	for has := len(prefix) > start; has; {
		text, next, more := advance_segment(prefix, start)
		start, has = next, more
		seg, perr := parse_segment(text, more)
		if perr == .None && len(seg.rule) > 0 {
			_, perr = router_rule_intern(&root.router, seg.rule)
		}
		if perr != .None {
			app_note(root, "group", prefix, pattern_error_text(perr))
			return
		}
	}
}

// prefix_segments splits the prefix of a group. Empty segments are left out, and a trailing `*` ends it.
@(private)
prefix_segments :: proc(root: ^App($S), prefix: string, allocator: mem.Allocator) -> (segs: []Prefix_Seg, ok: bool) {
	list := make([dynamic]Prefix_Seg, 0, 4, allocator)
	start := 1 if len(prefix) > 0 && prefix[0] == '/' else 0
	for has := len(prefix) > start; has; {
		text, next, more := advance_segment(prefix, start)
		start, has = next, more
		seg, _ := parse_segment(text, more)
		item := Prefix_Seg{kind = .Static, text = text, rule = -1}
		switch seg.kind {
		case .Static:
			if len(text) == 0 {
				continue
			}
		case .Param:
			item.kind = .Any
			if len(seg.rule) > 0 {
				item.kind = .Rule
				if item.rule = rule_index(root.router.rules[:], seg.rule); item.rule < 0 {
					delete(list)
					return nil, false
				}
			}
		case .Star:
			item.kind = .Any
		case .Wild:
			has = false
			continue
		}
		if _, err := append(&list, item); err != nil {
			delete(list)
			return nil, false
		}
	}
	return list[:], true
}

// prefix_matches tells whether the path starts with the segments of a group prefix.
@(private)
prefix_matches :: proc(root: ^App($S), segs: []Prefix_Seg, path: string) -> bool {
	if len(path) == 0 || path[0] != '/' {
		return false
	}
	pos := 1
	for seg in segs {
		if pos > len(path) {
			return false
		}
		text, next, more := advance_segment(path, pos)
		pos = next
		switch seg.kind {
		case .Static:
			if text != seg.text {
				return false
			}
		case .Any:
			if len(text) == 0 {
				return false
			}
		case .Rule:
			if len(text) == 0 || !rule_matches(&root.router.rules[seg.rule].dfa, text) {
				return false
			}
		}
		if !more {
			pos = len(path) + 1 // The path is used up: the next segment of the prefix finds nothing.
		}
	}
	return true
}

// fallbacks_compile makes the chains of every group that has middleware, for a 404 and for a 405.
@(private)
fallbacks_compile :: proc(root: ^App($S), not_found, method_not_allowed: proc(c: ^Ctx(S)) -> Res) -> bool {
	list := make([dynamic]Fallback_Group(S), 0, 4, root.allocator)
	ok := true
	for &g in root.groups {
		if len(g.mw_ids) == 0 {
			continue
		}
		segs, sok := prefix_segments(root, g.prefix, root.allocator)
		nf := compile_fallback_chain(root, g.mw_ids[:], not_found)
		na := compile_fallback_chain(root, g.mw_ids[:], method_not_allowed)
		fg := Fallback_Group(S){
			segs = segs,
			host = g.host,
			not_found_chain = nf,
			method_not_allowed_chain = na,
			not_found_body = body_chain_plan(nf),
			method_not_allowed_body = body_chain_plan(na),
		}
		ok = ok && sok && fg.not_found_chain != nil && fg.method_not_allowed_chain != nil
		if _, err := append(&list, fg); err != nil {
			delete(segs, root.allocator)
			delete(fg.not_found_chain, root.allocator)
			delete(fg.method_not_allowed_chain, root.allocator)
			ok = false
		}
	}
	if len(list) == 0 {
		delete(list)
		root.fallbacks = nil
	} else {
		root.fallbacks = list[:]
	}
	return ok
}

// fallback_group returns the group for a 404 (or a 405) under the longest prefix that covers path.
@(private)
fallback_group :: proc(root: ^App($S), path: string, host: int, method_not_allowed: bool) -> ^Fallback_Group(S) {
	best, depth := -1, -1
	for &fg, i in root.fallbacks {
		// A group made later wins over an earlier one of the same depth.
		if (fg.host != 0 && fg.host != host) || len(fg.segs) < depth {
			continue
		}
		if prefix_matches(root, fg.segs, path) {
			best, depth = i, len(fg.segs)
		}
	}
	if best < 0 {
		return nil
	}
	return &root.fallbacks[best]
}

// fallback_chain returns the chain for a 404 (or a 405) under the longest group prefix that covers
// path, or nil when none does. host is the host view of the request, or 0.
@(private)
fallback_chain :: proc(root: ^App($S), path: string, host: int, method_not_allowed: bool) -> []Chain_Entry(S) {
	fg := fallback_group(root, path, host, method_not_allowed)
	if fg == nil {
		return nil
	}
	return fg.method_not_allowed_chain if method_not_allowed else fg.not_found_chain
}
