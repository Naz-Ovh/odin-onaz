package ono

import "base:runtime"
import "core:mem"
import "onaz:net/http/parse"
import server "onaz:net/http/server"

// URL rules run before the router sees the path. Redirect and rewrite patterns live in routers
// of their own, so they use the same precedence and capture code as routes. With no rule,
// redirect_slash or method_override set, the dispatch path checks one flag and does nothing more.

@(private)
url_target_valid :: proc(target: string) -> bool {
	if len(target) == 0 || target[0] != '/' {
		return false
	}
	if len(target) > 1 && target[1] == '/' {
		return false
	}
	for ch in transmute([]u8)target {
		if ch < 0x20 || ch == 0x7f || ch == '\\' {
			return false
		}
	}
	return true
}

@(private)
url_param :: proc(params: []Param, name: string) -> (string, bool) {
	for param in params {
		if param.key == name {
			return param.value, true
		}
	}
	return "", false
}

@(private)
url_name_char :: #force_inline proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// url_placeholder reads a ':name' or '*name' placeholder at pos in target.
@(private)
url_placeholder :: proc(target: string, pos: int) -> (name: string, next: int, ok: bool) {
	if target[pos] == ':' {
		j := pos + 1
		for j < len(target) && url_name_char(target[j]) {
			j += 1
		}
		if j == pos + 1 {
			return "", pos, false
		}
		return target[pos + 1:j], j, true
	}
	if target[pos] == '*' {
		j := pos + 1
		for j < len(target) && url_name_char(target[j]) {
			j += 1
		}
		if j == pos + 1 {
			return "*", j, true
		}
		return target[pos + 1:j], j, true
	}
	return "", pos, false
}

// url_expand_target fills the placeholders of target from the route parameters. Without a
// placeholder it returns target itself and allocates nothing.
@(private)
url_expand_target :: proc(target: string, params: []Param, allocator: runtime.Allocator) -> (string, bool) {
	used := false
	total := 0
	i := 0
	for i < len(target) {
		if target[i] == ':' || target[i] == '*' {
			name, next, ok := url_placeholder(target, i)
			if ok {
				used = true
				if value, found := url_param(params, name); found {
					total += len(value)
				} else {
					total += next - i
				}
				i = next
				continue
			}
		}
		total += 1
		i += 1
	}
	if !used {
		return target, true
	}
	if total < 0 {
		return "", false
	}
	out, err := make([]u8, total, allocator)
	if err != nil {
		return "", false
	}
	at := 0
	i = 0
	for i < len(target) {
		if target[i] == ':' || target[i] == '*' {
			name, next, ok := url_placeholder(target, i)
			if ok {
				if value, found := url_param(params, name); found {
					copy(out[at:], transmute([]u8)value)
					at += len(value)
				} else {
					copy(out[at:], transmute([]u8)target[i:next])
					at += next - i
				}
				i = next
				continue
			}
		}
		out[at] = target[i]
		at += 1
		i += 1
	}
	return string(out[:at]), true
}

@(private)
url_append_query :: proc(target, query: string, allocator: runtime.Allocator) -> (string, bool) {
	if len(query) == 0 {
		return target, true
	}
	has_query := false
	for ch in transmute([]u8)target {
		if ch == '?' {
			has_query = true
			break
		}
	}
	sep_len := 1
	sep := u8('?')
	if has_query {
		sep = '&'
	}
	total := len(target) + sep_len + len(query)
	out, err := make([]u8, total, allocator)
	if err != nil {
		return "", false
	}
	copy(out, transmute([]u8)target)
	out[len(target)] = sep
	copy(out[len(target) + 1:], transmute([]u8)query)
	return string(out[:]), true
}

// url_target_names_ok checks that every placeholder of target names a parameter of pattern.
@(private)
url_target_names_ok :: proc(pattern, target: string) -> bool {
	names: [MAX_PARAMS + 1]string
	count := 0
	if len(pattern) > 1 {
		start := 1
		for has := true; has; {
			text, next, more := advance_segment(pattern, start)
			start, has = next, more
			seg, _ := parse_segment(text, more)
			switch seg.kind {
			case .Static, .Star:
			case .Param, .Wild:
				if count < len(names) {
					names[count] = seg.name
					count += 1
				}
			}
		}
	}
	i := 0
	for i < len(target) {
		if target[i] == ':' || target[i] == '*' {
			name, next, ok := url_placeholder(target, i)
			if ok {
				found := false
				for n in names[:count] {
					if n == name {
						found = true
						break
					}
				}
				if !found {
					return false
				}
				i = next
				continue
			}
		}
		i += 1
	}
	return true
}

@(private)
url_rules_add_target :: proc(
	root: ^App($S),
	router: ^Router,
	targets: ^[dynamic]string,
	statuses: ^[dynamic]u16,
	pattern, target: string,
	status: u16,
	use_status: bool,
	what: string,
) -> bool {
	_, perr := validate_pattern(pattern)
	if perr != .None {
		app_note_pattern(root, what, pattern, pattern, perr)
		return false
	}
	if !url_target_valid(target) {
		app_note(root, what, target, "the target must be a local path with no backslash or line break")
		return false
	}
	if !use_status {
		for ch in transmute([]u8)target {
			if ch == '?' {
				app_note(root, what, target, "a rewrite target has no query")
				return false
			}
		}
	}
	if !url_target_names_ok(pattern, target) {
		app_note(root, what, target, "the target names a parameter that the pattern does not have")
		return false
	}
	if router.allocator.procedure == nil {
		router_init(router, root.allocator)
	}
	target_bytes, cerr := make([]u8, len(target), root.allocator)
	if cerr != nil {
		app_note(root, what, target, "out of memory")
		return false
	}
	copy(target_bytes, transmute([]u8)target)
	target_copy := string(target_bytes)
	if _, aerr := append(targets, target_copy); aerr != nil {
		delete(target_copy, root.allocator)
		app_note(root, what, target, "out of memory")
		return false
	}
	if use_status {
		if _, serr := append(statuses, status); serr != nil {
			_ = pop(targets)
			delete(target_copy, root.allocator)
			app_note(root, what, target, "out of memory")
			return false
		}
	}
	if _, rerr := router_add_bit(router, ALL_BIT, pattern); rerr != .None {
		_ = pop(targets)
		if use_status {
			_ = pop(statuses)
		}
		delete(target_copy, root.allocator)
		app_note_pattern(root, what, pattern, pattern, rerr)
		return false
	}
	root.compiled = false
	return true
}

// redirect_rule answers a request whose path matches pattern with status and Location target.
// The query of the request is kept. Parameters and a trailing `*` of pattern fill the same names
// in target.
redirect_rule :: proc(a: ^App($S), pattern, target: string, status := 301) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	switch status {
	case 301, 302, 303, 307, 308:
	case:
		app_note(root, "redirect_rule", pattern, "the status must be 301, 302, 303, 307 or 308")
		return false
	}
	return url_rules_add_target(
		root,
		&root._url_redirect_router,
		&root._url_redirect_targets,
		&root._url_redirect_statuses,
		pattern,
		target,
		u16(status),
		true,
		"redirect_rule",
	)
}

// rewrite_rule changes the path of a matching request to target before the route lookup.
rewrite_rule :: proc(a: ^App($S), pattern, target: string) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	return url_rules_add_target(
		root,
		&root._url_rewrite_router,
		&root._url_rewrite_targets,
		nil,
		pattern,
		target,
		0,
		false,
		"rewrite_rule",
	)
}

// url_rules_destroy releases the targets and routers of the URL rules.
@(private)
url_rules_destroy :: proc(root: ^App($S), allocator: mem.Allocator) {
	for target in root._url_redirect_targets {
		delete(target, allocator)
	}
	delete(root._url_redirect_targets)
	delete(root._url_redirect_statuses)
	for target in root._url_rewrite_targets {
		delete(target, allocator)
	}
	delete(root._url_rewrite_targets)
	router_destroy(&root._url_redirect_router)
	router_destroy(&root._url_rewrite_router)
	root._url_redirect_targets = nil
	root._url_redirect_statuses = nil
	root._url_rewrite_targets = nil
}

// url_rules_compile checks the options and compiles the rule routers once.
@(private)
url_rules_compile :: proc(root: ^App($S)) -> bool {
	if len(root.options.method_override) > 0 {
		for ch in transmute([]u8)root.options.method_override {
			if !header_token_char(ch) {
				app_note(root, "App_Options", "method_override", "the header name is not a header token")
				return false
			}
		}
	}
	switch root.options.redirect_slash {
	case .Off, .Remove, .Add:
	case:
		app_note(root, "App_Options", "redirect_slash", "unknown mode")
		return false
	}
	if len(root._url_redirect_targets) > 0 {
		router_compile(&root._url_redirect_router)
		if !root._url_redirect_router.compiled {
			return false
		}
	}
	if len(root._url_rewrite_targets) > 0 {
		router_compile(&root._url_rewrite_router)
		if !root._url_rewrite_router.compiled {
			return false
		}
	}
	root._url_rules_active =
		len(root._url_redirect_targets) > 0 ||
		len(root._url_rewrite_targets) > 0 ||
		root.options.redirect_slash != .Off ||
		len(root.options.method_override) > 0
	return true
}

@(private)
Url_Redirect :: struct {
	status:   u16,
	location: string,
}

@(private)
Url_Begin :: struct {
	method:   string,
	path:     string,
	redirect: ^Url_Redirect,
}

// url_rules_begin applies method_override, redirect rules and rewrite rules before the route
// lookup. A redirect result is allocated in the request arena; nil means no redirect.
@(private)
url_rules_begin :: proc(
	root: ^App($S),
	method, path, query: string,
	headers: []parse.Header,
	arena: runtime.Allocator,
) -> Url_Begin {
	out := Url_Begin{method = method, path = path}
	if len(root.options.method_override) > 0 && out.method == "POST" {
		if value, found := parse.header_get(headers, root.options.method_override); found {
			trimmed := trim_ows(value)
			if trimmed == "PUT" || trimmed == "PATCH" || trimmed == "DELETE" {
				out.method = trimmed
			}
		}
	}
	if len(root._url_redirect_targets) > 0 {
		params: [MAX_PARAMS]Param = ---
		allow: [ALLOW_BUF_BYTES]u8 = ---
		res := router_match(&root._url_redirect_router, "GET", out.path, &params, allow[:])
		if res.status == .Found && res.route_index >= 0 && res.route_index < len(root._url_redirect_targets) {
			target := root._url_redirect_targets[res.route_index]
			expanded, ok := url_expand_target(target, params[:res.param_count], arena)
			if ok {
				location, qok := url_append_query(expanded, query, arena)
				if qok && url_target_valid(location) {
					red, err := new(Url_Redirect, arena)
					if err != nil {
						return out
					}
					red.status = root._url_redirect_statuses[res.route_index]
					red.location = location
					out.redirect = red
					return out
				}
			}
		}
	}
	if len(root._url_rewrite_targets) > 0 {
		params: [MAX_PARAMS]Param = ---
		allow: [ALLOW_BUF_BYTES]u8 = ---
		res := router_match(&root._url_rewrite_router, "GET", out.path, &params, allow[:])
		if res.status == .Found && res.route_index >= 0 && res.route_index < len(root._url_rewrite_targets) {
			target := root._url_rewrite_targets[res.route_index]
			expanded, ok := url_expand_target(target, params[:res.param_count], arena)
			if ok && url_target_valid(expanded) {
				out.path = expanded
			}
		}
	}
	return out
}

@(private)
url_redirect_terminal :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	_ = c
	red := (^Url_Redirect)(data)
	return redirect(red.status, red.location)
}

// url_rules_redirect_chain builds the global middleware chain with the redirect as its end.
@(private)
url_rules_redirect_chain :: proc(root: ^App($S), arena: runtime.Allocator, red: ^Url_Redirect) -> []Chain_Entry(S) {
	total := chain_room(root, root.global_ids[:]) + 1
	chain, err := make([]Chain_Entry(S), total, arena)
	if err != nil {
		return nil
	}
	pos := 0
	chain_put(root, chain, &pos, root.global_ids[:])
	chain[pos] = Chain_Entry(S){run = url_redirect_terminal, data = red}
	pos += 1
	return chain[:pos]
}

// url_redirect_dispatch runs the global middleware and the redirect terminal, then sends the answer.
@(private)
url_redirect_dispatch :: proc(
	w: ^Loop_Worker($S),
	req: ^server.Request,
	red: ^Url_Redirect,
	method, path, client_path, query: string,
	headers: []parse.Header,
	body_data: []u8,
	pending: ^Pending_Req = nil,
) -> bool {
	root := w.app
	fallback: [1]Chain_Entry(S) = ---
	chain := url_rules_redirect_chain(root, w.arena_alloc, red)
	if chain == nil {
		fallback[0] = Chain_Entry(S){run = url_redirect_terminal, data = red}
		chain = fallback[:]
	}
	ctx: Ctx(S) = ---
	ctx_begin(&ctx, w, req, method, path, client_path, query, headers, body_data)
	ctx._chain = chain
	res := next(&ctx)
	if w.late_loop != nil && w.late_loop.current_slot != nil {
		if _, is_later := res.(Later); is_later {
			if late_move(w, &ctx, req, pending) {
				return true
			}
			_ = late_cancel_reserved(w.late_loop)
			res = Http_Error{status = 500, message = "deferred reply out of memory"}
		} else {
			_ = late_cancel_reserved(w.late_loop)
		}
	}
	if e, is_err := res.(Http_Error); is_err && root.error_handler != nil {
		res = root.error_handler(&ctx, e)
	}
	if ctx._hooks == nil {
		_, _ = flush_outcome(&ctx, res)
		return false
	}
	return flush_with_hooks(&ctx, &res, w, req, pending)
}

@(private)
url_route_exists :: proc(root: ^App($S), method, path: string, headers: []parse.Header) -> bool {
	params: [MAX_PARAMS]Param = ---
	allow: [ALLOW_BUF_BYTES]u8 = ---
	if len(root.hosts) == 0 {
		return router_match(&root.router, method, path, &params, allow[:]).status == .Found
	}
	res, _, _ := match_hosts(root, method, path, headers, &params, allow[:])
	return res.status == .Found
}

// url_rules_slash_redirect builds the redirect to the canonical trailing slash form when only that
// form has a route.
@(private)
url_rules_slash_redirect :: proc(
	root: ^App($S),
	method, path, query: string,
	headers: []parse.Header,
	arena: runtime.Allocator,
) -> ^Url_Redirect {
	alt := ""
	switch root.options.redirect_slash {
	case .Remove:
		if len(path) > 1 && path[len(path) - 1] == '/' {
			alt = path[:len(path) - 1]
		}
	case .Add:
		if path != "/" && len(path) > 0 && path[len(path) - 1] != '/' {
			buf, err := make([]u8, len(path) + 1, arena)
			if err != nil {
				return nil
			}
			copy(buf, transmute([]u8)path)
			buf[len(path)] = '/'
			alt = string(buf[:])
		}
	case .Off:
	}
	if len(alt) == 0 || !url_target_valid(alt) {
		return nil
	}
	if !url_route_exists(root, method, alt, headers) {
		return nil
	}
	target, qok := url_append_query(alt, query, arena)
	if !qok || !url_target_valid(target) {
		return nil
	}
	red, err := new(Url_Redirect, arena)
	if err != nil {
		return nil
	}
	red.location = target
	if method == "GET" || method == "HEAD" {
		red.status = 301
	} else {
		red.status = 308
	}
	return red
}
