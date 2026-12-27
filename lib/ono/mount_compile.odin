package ono

import "core:mem"
import "core:strings"
import vmem "core:mem/virtual"

// The compile-time half of mount: copy the inner routes into the outer router, make the
// bridges of their chains, and add the mount fallbacks. The request path never enters here.

// mount_flatten compiles the inner app and adds all its routes, with the prefix, to root.
@(private)
mount_flatten :: proc(root: ^App($S), m: ^Mount_Record(S), sub: ^App($T), alloc: mem.Allocator) -> bool {
	app_compile(sub)
	if len(app_error(sub)) > 0 {
		app_note(root, "mount", m.prefix, app_error(sub))
		return false
	}
	root._body_limits = root._body_limits || sub._body_limits
	root._uploads = root._uploads || sub._uploads
	for &sr, si in sub.routes {
		if si >= len(sub.router.defs) {
			app_note(root, "mount", m.prefix, "the inner routes do not match its router")
			return false
		}
		bit, label, bok := mount_map_bit(&root.router, &sub.router, sub.router.defs[si].bit)
		if !bok {
			app_note(root, "mount", m.prefix, "the method cannot be added to the outer router")
			return false
		}
		full, fok := mount_join_pattern(m.prefix, sr.pattern, root.allocator)
		if !fok {
			app_note(root, "mount", m.prefix, "out of memory")
			return false
		}
		data, derr := new(Mount_Route_Data, alloc)
		if derr != nil {
			delete(full, root.allocator)
			app_note(root, "mount", m.prefix, "out of memory")
			return false
		}
		data^ = Mount_Route_Data{
			sub = m.sub,
			route_index = si,
			prefix = m.prefix,
			skip_segs = m.skip_segs,
			inner_plan = sub.routes[si]._body_plan,
			body_resolve = m.body_resolve,
		}
		if !mount_route_add(root, m, full, full, bit, label, sr.name, m.route_run, data, sr._upload) {
			delete(full, root.allocator)
			return false
		}
		// The inner route "/" also answers the prefix without its slash.
		if sr.pattern == "/" && m.prefix != "/" {
			if !mount_route_add(root, m, m.prefix, full, bit, label, sr.name, m.route_run, data, sr._upload) {
				delete(full, root.allocator)
				return false
			}
		}
		delete(full, root.allocator)
	}
	return true
}

// mount_map_bit maps a method bit of the inner router to a bit of the outer router.
@(private)
mount_map_bit :: proc(outer, inner: ^Router, bit: u8) -> (u8, string, bool) {
	if bit == u8(ALL_BIT) {
		return bit, "ALL", true
	}
	if int(bit) < FIRST_CUSTOM_BIT {
		return bit, router_method_name(Router_Method(bit)), true
	}
	index := int(bit) - FIRST_CUSTOM_BIT
	if index < 0 || index >= len(inner.customs) {
		return 0, "", false
	}
	name := inner.customs[index]
	mapped, err := router_method_bit(outer, name)
	if err != .None {
		return 0, name, false
	}
	return mapped, name, true
}

// mount_join_pattern joins a mount prefix and a route pattern into one owned string.
@(private)
mount_join_pattern :: proc(prefix, pattern: string, alloc: mem.Allocator) -> (string, bool) {
	b := strings.builder_make(alloc)
	joined, was_joined := join_group_pattern(prefix, pattern, &b)
	text := strings.to_string(b) if was_joined else joined
	copy_text, err := strings.clone(text, alloc)
	if was_joined {
		strings.builder_destroy(&b)
	}
	if err != nil {
		return "", false
	}
	return copy_text, true
}

// mount_route_add adds one mounted route to the outer router and route list.
@(private)
mount_route_add :: proc(
	root: ^App($S),
	m: ^Mount_Record(S),
	def_pattern, record_pattern: string,
	bit: u8,
	label: string,
	name: string,
	run: proc(c: ^Ctx(S), data: rawptr) -> Res,
	data: rawptr,
	upload: bool,
) -> bool {
	pattern_copy, perr := strings.clone(record_pattern, root.allocator)
	if perr != nil {
		app_note_pattern(root, "mount", label, def_pattern, .Out_Of_Memory)
		return false
	}
	ids := make([dynamic]int, 0, max(len(m.mw_ids), 1), root.allocator)
	if len(m.mw_ids) > 0 {
		if _, aerr := append(&ids, ..m.mw_ids[:]); aerr != nil {
			delete(ids)
			delete(pattern_copy, root.allocator)
			app_note_pattern(root, "mount", label, def_pattern, .Out_Of_Memory)
			return false
		}
	}
	if rerr := reserve(&root.routes, len(root.routes) + 1); rerr != nil {
		delete(ids)
		delete(pattern_copy, root.allocator)
		app_note_pattern(root, "mount", label, def_pattern, .Out_Of_Memory)
		return false
	}
	if _, aerr := router_add_bit(&root.router, bit, def_pattern); aerr != .None {
		app_note_pattern(root, "mount", label, def_pattern, aerr)
		delete(ids)
		delete(pattern_copy, root.allocator)
		return false
	}
	record := Route_Record(S){
		name           = name,
		run            = run,
		run_data       = data,
		group_id       = m.group_id,
		group_mw_count = m.group_mw_count,
		mw_ids         = ids,
		label          = Route_Pattern{pattern = pattern_copy, series = -1},
		_upload        = upload,
		_mount         = true,
	}
	if _, aerr := append(&root.routes, record); aerr != nil {
		if n := len(root.router.defs); n > 0 {
			def := root.router.defs[n - 1]
			delete(def.pattern, router_allocator(&root.router))
			delete(def.param_names)
			resize(&root.router.defs, n - 1)
		}
		delete(ids)
		delete(pattern_copy, root.allocator)
		app_note_pattern(root, "mount", label, def_pattern, .Out_Of_Memory)
		return false
	}
	root.compiled = false
	return true
}

// mounts_prepare removes the routes of the last compile and compiles every mounted app again.
@(private)
mounts_prepare :: proc(root: ^App($S)) -> bool {
	if len(root.mounts) == 0 {
		return true
	}
	mount_routes_prune(root)
	ok := true
	for &m in root.mounts {
		if m.arena_ready {
			vmem.arena_destroy(&m.arena)
			m.arena_ready = false
		}
		if err := vmem.arena_init_growing(&m.arena, MOUNT_ARENA_BLOCK); err != nil {
			app_note(root, "mount", m.prefix, "out of memory")
			ok = false
			continue
		}
		m.arena_ready = true
		if m.compile == nil {
			app_note(root, "mount", m.prefix, "the mount is not prepared")
			ok = false
			continue
		}
		alloc := vmem.arena_allocator(&m.arena)
		if !m.compile(root, &m, alloc) {
			ok = false
		}
	}
	return ok
}

// mount_routes_prune removes the routes that app_compile made for mounts, in both lists.
@(private)
mount_routes_prune :: proc(root: ^App($S)) {
	defs := &root.router.defs
	ralloc := router_allocator(&root.router)
	w := 0
	for i in 0 ..< len(root.routes) {
		r := root.routes[i]
		if r._mount {
			if r.chain != nil {
				delete(r.chain, root.allocator)
			}
			delete(r.mw_ids)
			if len(r.pattern) > 0 {
				delete(r.pattern, root.allocator)
			}
			if i < len(defs^) {
				d := defs[i]
				if len(d.pattern) > 0 {
					delete(d.pattern, ralloc)
				}
				delete(d.param_names)
			}
			continue
		}
		if w != i {
			root.routes[w] = r
			if i < len(defs^) {
				defs[w] = defs[i]
			}
		}
		w += 1
	}
	resize(&root.routes, w)
	if w < len(defs^) {
		resize(defs, w)
	}
}

// mount_fallbacks_compile adds a 404 and 405 fallback group for each mount, after the groups.
@(private)
mount_fallbacks_compile :: proc(root: ^App($S)) -> bool {
	if len(root.mounts) == 0 {
		return true
	}
	old := root.fallbacks
	list, err := make([]Fallback_Group(S), len(old) + len(root.mounts), root.allocator)
	if err != nil {
		app_note(root, "mount", "fallbacks", "out of memory")
		return false
	}
	copy(list, old)
	filled := len(old)
	ok := true
	for &m in root.mounts {
		fg, fok := mount_fallback_make(root, &m)
		if !fok {
			ok = false
			break
		}
		list[filled] = fg
		filled += 1
	}
	if !ok {
		for i in len(old) ..< filled {
			delete(list[i].segs, root.allocator)
			delete(list[i].not_found_chain, root.allocator)
			delete(list[i].method_not_allowed_chain, root.allocator)
		}
		delete(list, root.allocator)
		return false
	}
	if old != nil {
		delete(old, root.allocator)
	}
	root.fallbacks = list
	return true
}

// mount_fallback_make builds the 404 and 405 chains of one mount.
@(private)
mount_fallback_make :: proc(root: ^App($S), m: ^Mount_Record(S)) -> (Fallback_Group(S), bool) {
	if !m.arena_ready {
		app_note(root, "mount", m.prefix, "the mount is not prepared")
		return {}, false
	}
	alloc := vmem.arena_allocator(&m.arena)
	segs, sok := prefix_segments(root, m.prefix, root.allocator)
	if !sok {
		app_note(root, "mount", m.prefix, "the prefix cannot be matched")
		return {}, false
	}
	group_ids: []int
	if m.group_id >= 0 && m.group_id < len(root.groups) {
		ids := root.groups[m.group_id].mw_ids[:]
		group_ids = ids[:clamp(m.group_mw_count, 0, len(ids))]
	}
	nf, err1 := new(Mount_Fallback_Data, alloc)
	na, err2 := new(Mount_Fallback_Data, alloc)
	if err1 != nil || err2 != nil {
		app_note(root, "mount", m.prefix, "out of memory")
		delete(segs, root.allocator)
		return {}, false
	}
	nf^ = Mount_Fallback_Data{sub = m.sub, prefix = m.prefix, skip_segs = m.skip_segs}
	na^ = Mount_Fallback_Data{sub = m.sub, prefix = m.prefix, skip_segs = m.skip_segs, method_not_allowed = true}
	not_found := mount_chain_with(root, group_ids, m.mw_ids[:], m.fallback_run, nf)
	not_allowed := mount_chain_with(root, group_ids, m.mw_ids[:], m.fallback_run, na)
	if not_found == nil || not_allowed == nil {
		app_note(root, "mount", m.prefix, "out of memory")
		delete(segs, root.allocator)
		if not_found != nil {
			delete(not_found, root.allocator)
		}
		if not_allowed != nil {
			delete(not_allowed, root.allocator)
		}
		return {}, false
	}
	return Fallback_Group(S){
		segs                     = segs,
		not_found_chain          = not_found,
		method_not_allowed_chain = not_allowed,
		not_found_body           = body_chain_plan(not_found),
		method_not_allowed_body  = body_chain_plan(not_allowed),
		body_resolve             = m.body_fallback_resolve,
		body_sub                 = m.sub,
		body_skip_segs           = m.skip_segs,
	}, true
}

// mount_chain_with joins the outer global middleware, a group and a mount's middleware before run.
@(private)
mount_chain_with :: proc(
	root: ^App($S),
	group_ids, mw_ids: []int,
	run: proc(c: ^Ctx(S), data: rawptr) -> Res,
	data: rawptr,
) -> []Chain_Entry(S) {
	total := chain_room(root, root.global_ids[:]) + chain_room(root, group_ids) + chain_room(root, mw_ids) + 1
	chain, err := make([]Chain_Entry(S), total, root.allocator)
	if err != nil {
		return nil
	}
	pos := 0
	chain_put(root, chain, &pos, root.global_ids[:])
	chain_put(root, chain, &pos, group_ids)
	chain_put(root, chain, &pos, mw_ids)
	chain[pos] = Chain_Entry(S){run = run, data = data}
	pos += 1
	return chain[:pos]
}
