package ono

import "base:runtime"
import "onaz:net/http/parse"

// Match_Result is what a request head leads to: a redirect, or a chain with its route.
@(private)
Match_Result :: struct($State: typeid) {
	method:    string,
	path:      string,
	redirect:  ^Url_Redirect,
	mres:      Router_Result,
	chain:     []Chain_Entry(State),
	route:     ^Route_Record(State),
	allow:     string,
	pattern:   ^Route_Pattern,
	body_plan: Body_Limit_Plan,
	fallback:  ^Fallback_Group(State),
}

// match_request applies URL rules, finds the host and route, and picks the chain and its body plan.
// The result is written through out field by field, so no large struct is
// copied by value on the request path; every field is set on every path.
@(private)
match_request :: #force_inline proc (
	root: ^App($S),
	method, path, query: string,
	headers: []parse.Header,
	params: ^[MAX_PARAMS]Param,
	allow_buf: []u8,
	arena: runtime.Allocator,
	out: ^Match_Result(S),
) {
	out.method, out.path = method, path
	out.redirect, out.chain, out.route, out.pattern, out.fallback = nil, nil, nil, nil, nil
	out.mres = Router_Result{status = .Not_Found, route_index = -1}
	out.allow = ""
	out.body_plan = {}
	path := path
	if root._flags & APP_FLAG_URL_RULES != 0 {
		begun := url_rules_begin(root, method, path, query, headers, arena)
		out.method, out.path = begun.method, begun.path
		path = begun.path
		if begun.redirect != nil {
			out.redirect = begun.redirect
			return
		}
	}
	routes := &root.routes
	host_view := 0
	if root._flags & APP_FLAG_HOSTS == 0 {
		router_match_into(&root.router, out.method, out.path, params, allow_buf, &out.mres)
	} else {
		out.mres, routes, host_view = match_hosts(root, out.method, out.path, headers, params, allow_buf)
	}
	switch out.mres.status {
	case .Found:
		if out.mres.route_index >= 0 && out.mres.route_index < len(routes) {
			route := &routes[out.mres.route_index]
			out.route = route
			out.chain = route.chain
			out.pattern = &route.label
		} else {
			out.chain = root.not_found_chain
			out.body_plan = root._not_found_body
		}
	case .Method_Not_Allowed:
		out.chain = root.method_not_allowed_chain
		out.body_plan = root._method_not_allowed_body
		out.allow = out.mres.allow
		if len(root.fallbacks) != 0 {
			if fg := fallback_group(root, path, host_view, true); fg != nil {
				out.chain = fg.method_not_allowed_chain
				out.body_plan = fg.method_not_allowed_body
				out.fallback = fg
			}
		}
	case .Not_Found:
		out.chain = root.not_found_chain
		out.body_plan = root._not_found_body
		if len(root.fallbacks) != 0 {
			if fg := fallback_group(root, path, host_view, false); fg != nil {
				out.chain = fg.not_found_chain
				out.body_plan = fg.not_found_body
				out.fallback = fg
			}
		}
		if root.options.redirect_slash != .Off {
			if red := url_rules_slash_redirect(root, out.method, out.path, query, headers, arena); red != nil {
				out.redirect = red
				return
			}
		}
	}
}
