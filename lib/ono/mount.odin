package ono

import ono_request "onaz:ono/request"
import "core:mem"
import "core:strings"
import "core:sync"
import vmem "core:mem/virtual"

// A mount puts one app under a prefix of another app. Its routes join the outer router at compile
// time, so a request does one lookup and the same request crosses the state type boundary.
// The caller owns the inner app: keep it alive while the outer app exists, destroy the outer app
// first, and never change the inner app while the outer app runs.

// Mount_Record is one mount of another app: its prefix, its middleware and the callbacks that
// keep the type of the inner state. It lives in the outer app until app_destroy.
Mount_Record :: struct($State: typeid) {
	prefix:         string,
	skip_segs:      int,
	sub:            rawptr, // ^App(T) of the inner app.
	sub_addr:       rawptr, // The same pointer, for cycle checks.
	group_id:       int,
	group_mw_count: int,
	mw_ids:         [dynamic]int,
	route_run:      proc(c: ^Ctx(State), data: rawptr) -> Res,
	fallback_run:   proc(c: ^Ctx(State), data: rawptr) -> Res,
	compile:        proc(root: ^App(State), m: ^Mount_Record(State), alloc: mem.Allocator) -> bool,
	reaches:        proc(sub_raw, target: rawptr) -> bool,
	mark_started:   proc(sub_raw: rawptr, change: int),
	has_async:      proc(sub_raw: rawptr) -> bool,
	loop_tree:      proc(sub_raw: rawptr) -> []Loop_Part_Entry,
	ws_state:       proc(sub_raw: rawptr) -> rawptr,
	label_parts:    proc(sub_raw: rawptr, patterns: []string) -> string,
	route_meta:     proc(sub_raw: rawptr, route_index: int) -> Route_Meta,
	purge_all:      proc(sub_raw: rawptr, prefix: string),
	body_resolve:   proc(sub_raw: rawptr, route_index: int, r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value,
	body_fallback_resolve: proc(sub_raw: rawptr, method_not_allowed: bool, r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value,
	arena:          vmem.Arena, // The bridge data of this mount; freed at the next compile and app_destroy.
	arena_ready:    bool,
}

// Mount_Route_Data is the prepared data of one mounted route. The inner app and route index are
// enough to read its compiled chain; the prefix strips the path and fills url_for.
@(private)
Mount_Route_Data :: struct {
	sub:          rawptr,
	route_index:  int,
	prefix:       string,
	skip_segs:    int,
	inner_plan:   Body_Limit_Plan,
	body_resolve: proc(sub_raw: rawptr, route_index: int, r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value,
}

// Mount_Fallback_Data is the prepared data of a mounted 404 or 405 answer.
@(private)
Mount_Fallback_Data :: struct {
	sub:                rawptr,
	prefix:             string,
	skip_segs:          int,
	method_not_allowed: bool,
}

@(private)
MOUNT_ARENA_BLOCK :: 64 * 1024

// full_path returns the path as the client sent it, with any mount prefix. Inside a mounted app,
// path is the inner path and full_path keeps the prefix.
// Memory: points into the request head; valid until the request ends.
// See: route_pattern, path
full_path :: ono_request.full_path

// mount puts sub under prefix in a. Middleware order: outer app, then these mws, then the inner app, then the route.
// The inner app keeps its state, handlers and 404/405 answers.
// Fails: false for a nil app, a host view, a started inner app, a bad prefix, a second mount at the place, itself, a cycle.
// Memory: the caller owns sub. Keep it alive while a exists; destroy a before sub. Reason: app_error.
// Use: if !ono.mount(&app, "/blog", &blog) { return }. See: app_error, group
mount :: proc(a: ^App($S), prefix: string, sub: ^App($T), mws: ..Middleware(S)) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	if !app_writable(root, "mount", prefix) {
		return false
	}
	if a._host > 0 {
		app_note(root, "mount", prefix, "a mount needs an app or a group, not a host view")
		return false
	}
	sub_root := app_root(sub)
	if sub_root == nil {
		app_note(root, "mount", prefix, "the inner app is nil")
		return false
	}
	if sync.atomic_load(&sub_root._started) > 0 {
		app_note(root, "mount", prefix, "the inner app is already started")
		return false
	}
	prefix_copy, pok := mount_make_prefix(root, a, prefix)
	if !pok {
		return false
	}
	segs, cok := mount_prefix_check(root, prefix_copy)
	if !cok {
		delete(prefix_copy, root.allocator)
		return false
	}
	for &old in root.mounts {
		if old.prefix == prefix_copy {
			app_note(root, "mount", prefix_copy, "this place already has a mount")
			delete(prefix_copy, root.allocator)
			return false
		}
	}
	if rawptr(sub_root) == rawptr(root) {
		app_note(root, "mount", prefix_copy, "an app cannot be mounted into itself")
		delete(prefix_copy, root.allocator)
		return false
	}
	if mount_reaches_target(sub_root, rawptr(root)) {
		app_note(root, "mount", prefix_copy, "this mount makes a cycle")
		delete(prefix_copy, root.allocator)
		return false
	}
	if msg := app_error(sub_root); len(msg) > 0 {
		app_note(root, "mount", prefix_copy, msg)
		delete(prefix_copy, root.allocator)
		return false
	}
	m := Mount_Record(S){
		prefix    = prefix_copy,
		skip_segs = segs,
		sub       = rawptr(sub_root),
		sub_addr  = rawptr(sub_root),
		group_id  = -1,
	}
	if a._root != nil && a._group_id >= 0 {
		m.group_id = a._group_id
		if a._group_id < len(root.groups) {
			m.group_mw_count = len(root.groups[a._group_id].mw_ids)
		}
	}
	m.mw_ids = make([dynamic]int, 0, max(len(mws), 1), root.allocator)
	mw_register_all(root, &m.mw_ids, mws)
	m.route_run = proc(c: ^Ctx(S), data: rawptr) -> Res {
		d := (^Mount_Route_Data)(data)
		return mount_route_enter(c, d, (^App(T))(d.sub))
	}
	m.fallback_run = proc(c: ^Ctx(S), data: rawptr) -> Res {
		d := (^Mount_Fallback_Data)(data)
		return mount_fallback_enter(c, d, (^App(T))(d.sub))
	}
	m.compile = proc(root: ^App(S), m: ^Mount_Record(S), alloc: mem.Allocator) -> bool {
		return mount_flatten(root, m, (^App(T))(m.sub), alloc)
	}
	m.reaches = proc(sub_raw, target: rawptr) -> bool {
		s := (^App(T))(sub_raw)
		for &inner in s.mounts {
			if inner.sub_addr == target {
				return true
			}
			if inner.reaches != nil && inner.reaches(inner.sub_addr, target) {
				return true
			}
		}
		return false
	}
	m.mark_started = proc(sub_raw: rawptr, change: int) {
		mount_mark_started((^App(T))(sub_raw), change)
	}
	m.has_async = proc(sub_raw: rawptr) -> bool {
		return app_has_async((^App(T))(sub_raw))
	}
	m.loop_tree = proc(sub_raw: rawptr) -> []Loop_Part_Entry {
		return (^App(T))(sub_raw)._loop_tree[:]
	}
	m.ws_state = proc(sub_raw: rawptr) -> rawptr {
		return rawptr((^App(T))(sub_raw)._ws)
	}
	m.label_parts = proc(sub_raw: rawptr, patterns: []string) -> string {
		return loop_parts_label((^App(T))(sub_raw), patterns)
	}
	m.route_meta = proc(sub_raw: rawptr, route_index: int) -> Route_Meta {
		return route_meta_of((^App(T))(sub_raw), route_index)
	}
	m.purge_all = proc(sub_raw: rawptr, prefix: string) {
		mw_purge_app((^App(T))(sub_raw), prefix)
	}
	m.body_resolve = proc(sub_raw: rawptr, route_index: int, r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value {
		sub := (^App(T))(sub_raw)
		if sub == nil || route_index < 0 || route_index >= len(sub.routes) {
			return current
		}
		return body_route_resolve(sub, &sub.routes[route_index], r, current)
	}
	m.body_fallback_resolve = proc(sub_raw: rawptr, method_not_allowed: bool, r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value {
		sub := (^App(T))(sub_raw)
		if sub == nil {
			return current
		}
		return body_fallback_value(sub, method_not_allowed, r, current)
	}
	if _, err := append(&root.mounts, m); err != nil {
		app_note(root, "mount", prefix_copy, "out of memory")
		delete(prefix_copy, root.allocator)
		delete(m.mw_ids)
		return false
	}
	root.compiled = false
	return true
}

// mount_reaches_target tells whether target is a mounted app anywhere under s.
@(private)
mount_reaches_target :: proc(s: ^App($T), target: rawptr) -> bool {
	for &m in s.mounts {
		if m.sub_addr == target {
			return true
		}
		if m.reaches != nil && m.reaches(m.sub_addr, target) {
			return true
		}
	}
	return false
}

// mount_make_prefix joins the prefix of a group view with prefix and owns a trimmed copy.
@(private)
mount_make_prefix :: proc(root: ^App($S), a: ^App(S), prefix: string) -> (string, bool) {
	base := prefix
	builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 && len(a.prefix) > 0 && a.prefix != "/" {
		builder = strings.builder_make(root.allocator)
		base, joined = join_group_pattern(a.prefix, prefix, &builder)
	}
	trimmed := base
	for len(trimmed) > 1 && trimmed[len(trimmed) - 1] == '/' {
		trimmed = trimmed[:len(trimmed) - 1]
	}
	copy_text, err := strings.clone(trimmed, root.allocator)
	if joined {
		strings.builder_destroy(&builder)
	}
	if err != nil {
		app_note(root, "mount", prefix, "out of memory")
		return "", false
	}
	return copy_text, true
}

// mount_prefix_check checks the shape of a prefix, compiles its rules and counts its segments.
@(private)
mount_prefix_check :: proc(root: ^App($S), prefix: string) -> (segs: int, ok: bool) {
	if _, err := validate_pattern(prefix); err != .None {
		app_note(root, "mount", prefix, pattern_error_text(err))
		return 0, false
	}
	start := 1 if len(prefix) > 0 && prefix[0] == '/' else 0
	for has := len(prefix) > start; has; {
		text, next, more := advance_segment(prefix, start)
		start, has = next, more
		seg, perr := parse_segment(text, more)
		if perr != .None {
			app_note(root, "mount", prefix, pattern_error_text(perr))
			return 0, false
		}
		switch seg.kind {
		case .Static, .Star:
		case .Param:
			if seg.optional {
				app_note(root, "mount", prefix, "a mount prefix cannot have an optional parameter")
				return 0, false
			}
			if len(seg.rule) > 0 {
				if _, rerr := router_rule_intern(&root.router, seg.rule); rerr != .None {
					app_note(root, "mount", prefix, pattern_error_text(rerr))
					return 0, false
				}
			}
		case .Wild:
			app_note(root, "mount", prefix, "a mount prefix cannot end with a star")
			return 0, false
		}
		segs += 1
	}
	return segs, true
}

// mount_mark_started counts one server more (1) or less (-1) for the app and all mounted inner apps.
@(private)
mount_mark_started :: proc(root: ^App($S), change: int) {
	sync.atomic_add(&root._started, change)
	for &m in root.mounts {
		if m.mark_started != nil {
			m.mark_started(m.sub_addr, change)
		}
	}
}

// mounts_destroy frees the mount records, their prefixes, ids and bridge arenas.
@(private)
mounts_destroy :: proc(a: ^App($S), alloc: mem.Allocator) {
	for &m in a.mounts {
		if len(m.prefix) > 0 {
			delete(m.prefix, alloc)
		}
		delete(m.mw_ids)
		if m.arena_ready {
			vmem.arena_destroy(&m.arena)
			m.arena_ready = false
		}
	}
	delete(a.mounts)
	a.mounts = nil
}
