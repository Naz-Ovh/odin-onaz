package ono

import "onaz:ono/middleware"
import server "onaz:net/http/server"

// middleware.Body_Limit sets the maximum request body size for its scope.

// Body_Plan_Kind says how a chain's body limit is resolved.
@(private)
Body_Plan_Kind :: enum u8 {
	None,
	Fixed,
	Dynamic,
}

// Body_Limit_Plan is the body limit of a chain, or that a request must walk it.
@(private)
Body_Limit_Plan :: struct {
	kind:      Body_Plan_Kind,
	max_bytes: u64,
	message:   string,
}

// Body_Limit_Value is the limit and message in force for one request.
@(private)
Body_Limit_Value :: struct {
	max_bytes: u64,
	message:   string,
}

// body_limit_prepare copies the configured message into app-owned memory.

// body_limit_run is a marker; the body limit is enforced when the request head arrives.
// body_limit_run marks a body limit in the application chain.
body_limit_run :: #force_inline proc(c: ^Ctx($S), data: rawptr) -> Res {
	return middleware.body_limit_run(c, data, #force_inline proc(c: ^Ctx(S)) -> Res { return next(c) })
}

// body_reject refuses a body and closes the connection without accepting its remaining bytes.
@(private)
body_reject :: proc(req: ^server.Request, message: string) {
	if !server.response_reject_body(req.resp, 413, transmute([]u8)message, "text/plain; charset=utf-8") {
		worker_send_no_memory(req)
	}
}

// body_chain_plan finds the fixed limit of a chain, or that a request must walk it.
@(private)
body_chain_plan :: proc(chain: []Chain_Entry($S)) -> Body_Limit_Plan {
	marker: proc(c: ^Ctx(S), data: rawptr) -> Res = body_limit_run
	guard: proc(c: ^Ctx(S), data: rawptr) -> Res = guard_run
	has_limit, has_guard, has_skip := false, false, false
	last: Body_Limit_Plan
	for entry in chain {
		if entry.run == marker {
			d := (^middleware.Body_Limit_Data)(entry.data)
			has_limit = true
			last.max_bytes, last.message = d.max_bytes, d.message
			has_skip = has_skip || d.skip != nil
		} else if entry.run == guard {
			has_guard = true
		}
	}
	if !has_limit {
		return {}
	}
	if has_skip || has_guard {
		return Body_Limit_Plan{kind = .Dynamic}
	}
	last.kind = .Fixed
	return last
}

// body_plan_combine joins an outer chain plan with the plan of its mounted inner route.
@(private)
body_plan_combine :: proc(outer, inner: Body_Limit_Plan) -> Body_Limit_Plan {
	switch inner.kind {
	case .None:
		return outer
	case .Fixed:
		return inner
	case .Dynamic:
		return Body_Limit_Plan{kind = .Dynamic}
	}
	return outer
}

// body_chain_walk applies the active body limits of a chain, in order.
@(private)
body_chain_walk :: proc(chain: []Chain_Entry($S), r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value {
	marker: proc(c: ^Ctx(S), data: rawptr) -> Res = body_limit_run
	guard: proc(c: ^Ctx(S), data: rawptr) -> Res = guard_run
	value := current
	i := 0
	for i < len(chain) {
		entry := chain[i]
		i += 1
		if entry.run == guard {
			g := (^Guard_Data)(entry.data)
			if g.skip != nil && g.skip(r) {
				i += g.span
			}
		} else if entry.run == marker {
			d := (^middleware.Body_Limit_Data)(entry.data)
			if d.skip == nil || !d.skip(r) {
				value.max_bytes, value.message = d.max_bytes, d.message
			}
		}
	}
	return value
}

// body_plan_apply applies a plan to current; a fixed plan needs no chain walk.
@(private)
body_plan_apply :: proc(chain: []Chain_Entry($S), plan: Body_Limit_Plan, r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value {
	switch plan.kind {
	case .None:
		return current
	case .Fixed:
		return Body_Limit_Value{max_bytes = plan.max_bytes, message = plan.message}
	case .Dynamic:
		return body_chain_walk(chain, r, current)
	}
	return current
}

// body_route_resolve finds the body limit of a matched route and its mounted inner routes.
@(private)
body_route_resolve :: proc(root: ^App($S), route: ^Route_Record(S), r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value {
	r._env = &root._env
	switch route._body_plan.kind {
	case .None:
		return current
	case .Fixed:
		return Body_Limit_Value{max_bytes = route._body_plan.max_bytes, message = route._body_plan.message}
	case .Dynamic:
	}
	value := body_plan_apply(route.chain, route._chain_plan, r, current)
	if route._mount && route.run_data != nil {
		d := (^Mount_Route_Data)(route.run_data)
		if d.body_resolve != nil {
			inner: Request = r^
			inner.path = mount_strip_path(r.path, d.skip_segs)
			if len(inner._full_path) == 0 {
				inner._full_path = r.path
			}
			value = d.body_resolve(d.sub, d.route_index, &inner, value)
		}
	}
	return value
}

// body_fallback_value applies the body limits of a mounted app's 404 or 405 chain.
@(private)
body_fallback_value :: proc(root: ^App($S), method_not_allowed: bool, r: ^Request, current: Body_Limit_Value) -> Body_Limit_Value {
	r._env = &root._env
	if len(root.fallbacks) != 0 {
		if fg := fallback_group(root, r.path, 0, method_not_allowed); fg != nil {
			chain := fg.method_not_allowed_chain if method_not_allowed else fg.not_found_chain
			plan := fg.method_not_allowed_body if method_not_allowed else fg.not_found_body
			value := body_plan_apply(chain, plan, r, current)
			if fg.body_resolve != nil && fg.body_sub != nil {
				inner: Request = r^
				inner.path = mount_strip_path(r.path, fg.body_skip_segs)
				return fg.body_resolve(fg.body_sub, method_not_allowed, &inner, value)
			}
			return value
		}
	}
	if method_not_allowed {
		return body_plan_apply(root.method_not_allowed_chain, root._method_not_allowed_body, r, current)
	}
	return body_plan_apply(root.not_found_chain, root._not_found_body, r, current)
}

// body_limit_head matches the copied head only to find the body limit and message in force.
@(private)
body_limit_head :: proc(w: ^Loop_Worker($S), req: ^server.Request, limited: ^Limited_Pending) {
	p := &limited.base
	root := w.app
	defer req_arena_free_all(&w.arena.arena)
	params: [MAX_PARAMS]Param = ---
	allow_buf: [ALLOW_BUF_BYTES]u8 = ---
	m: Match_Result(S) = ---
	match_request(root, p.method, p.path, p.query, p.headers[:], &params, allow_buf[:], w.arena_alloc, &m)
	body_limit_apply(w, req, limited, &m, &params)
}

// body_limit_head_matched finds the limit of a head match kept with the body.
@(private)
body_limit_head_matched :: proc(w: ^Loop_Worker($S), req: ^server.Request, limited: ^Limited_Pending, m: ^Match_Result(S)) {
	body_limit_apply(w, req, limited, m, &matched_keep(&limited.base).params)
}

// body_limit_apply reads the limit and message in force for one matched head.
@(private)
body_limit_apply :: proc(w: ^Loop_Worker($S), req: ^server.Request, limited: ^Limited_Pending, m: ^Match_Result(S), params: ^[MAX_PARAMS]Param) {
	p := &limited.base
	root := w.app
	limited.body_limit = root.options.max_body_bytes
	if limited.body_limit == 0 {
		limited.body_limit = server.DEFAULT_MAX_BODY_BYTES
	}
	limited.body_message = "Payload Too Large"
	r := Request{
		method = m.method, path = m.path, query = p.query, req_headers = p.headers[:],
		params = params^, param_count = m.mres.param_count, arena = w.arena_alloc,
		raw_resp = req.resp, raw_server = req.server, _env = &root._env,
		_pattern = m.pattern, _full_path = p.path,
	}
	current := Body_Limit_Value{max_bytes = limited.body_limit, message = limited.body_message}
	if m.redirect != nil {
		chain := url_rules_redirect_chain(root, w.arena_alloc, m.redirect)
		current = body_chain_walk(chain, &r, current)
	} else if m.route != nil {
		current = body_route_resolve(root, m.route, &r, current)
	} else {
		current = body_plan_apply(m.chain, m.body_plan, &r, current)
		if m.fallback != nil && m.fallback.body_resolve != nil && m.fallback.body_sub != nil {
			inner: Request = r
			inner.path = mount_strip_path(r.path, m.fallback.body_skip_segs)
			current = m.fallback.body_resolve(
				m.fallback.body_sub,
				m.mres.status == .Method_Not_Allowed,
				&inner,
				current,
			)
		}
	}
	limited.body_limit, limited.body_message = current.max_bytes, current.message
}
