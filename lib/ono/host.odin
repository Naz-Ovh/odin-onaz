package ono

import "core:mem"
import "core:strings"
import "onaz:net/http/parse"

// A host view keeps the routes of one host in a router of its own. A request finds its view by the
// Host header, without the port and without regard to case: an exact host first, then the patterns
// in the order of registration. The routes of the view are searched first; a request whose host has
// no view, or whose view has no route for the path, is served by the routes of the app itself.
// A pattern is made of labels: `api.example.com` is exact, `*.example.com` takes one or more labels
// in front, and `:tenant.example.com` takes one label as the parameter "tenant". An app that never
// calls host() does no host work at all: dispatch_request tests len(hosts) once.

// Host_Label_Kind tells how one label of a host pattern matches.
@(private)
Host_Label_Kind :: enum u8 {
	Literal, // The label equals the text, in lower case.
	Capture, // Any one non-empty label; the text is the parameter name.
	Many, // Only first: one or more labels of any kind.
}

// Host_Label is one dot-separated label of a host pattern.
@(private)
Host_Label :: struct {
	kind: Host_Label_Kind,
	text: string,
}

// host_captures returns how many parameters a host pattern takes.
@(private)
host_captures :: proc(labels: []Host_Label) -> int {
	n := 0
	for label in labels {
		if label.kind == .Capture {
			n += 1
		}
	}
	return n
}

@(private)
host_exact :: proc(labels: []Host_Label) -> bool {
	for label in labels {
		if label.kind != .Literal {
			return false
		}
	}
	return true
}

@(private)
lower_byte :: #force_inline proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

// equal_fold tells whether a and b are equal when ASCII case is ignored.
@(private)
equal_fold :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower_byte(a[i]) != lower_byte(b[i]) {
			return false
		}
	}
	return true
}

// host_label reads one label of a host pattern. A literal is kept in lower case. first and multi
// tell where the label is: only the first of several may be `*`.
@(private)
host_label :: proc(part: string, first, multi: bool, allocator: mem.Allocator) -> (label: Host_Label, ok: bool) {
	if len(part) == 0 {
		return {}, false
	}
	for c in transmute([]u8)part {
		if c <= ' ' || c >= 0x7f || c == '/' || c == '[' || c == ']' {
			return {}, false
		}
	}
	if part == "*" {
		return Host_Label{kind = .Many}, first && multi
	}
	name := part
	if part[0] == ':' {
		name = part[1:]
		label.kind = .Capture
	}
	if len(name) == 0 || strings.contains_rune(name, ':') || strings.contains_rune(name, '*') {
		return {}, false
	}
	text, err := make([]u8, len(name), allocator)
	if err != nil {
		return {}, false
	}
	for c, i in transmute([]u8)name {
		text[i] = lower_byte(c) if label.kind == .Literal else c
	}
	label.text = string(text)
	return label, true
}

// host_parse splits a host pattern into labels.
@(private)
host_parse :: proc(pattern: string, allocator: mem.Allocator) -> (labels: []Host_Label, ok: bool) {
	if len(pattern) == 0 || len(pattern) > 255 {
		return nil, false
	}
	count := 1
	for c in transmute([]u8)pattern {
		if c == '.' {
			count += 1
		}
	}
	list, err := make([]Host_Label, count, allocator)
	if err != nil {
		return nil, false
	}
	made, start := 0, 0
	for i in 0 ..= len(pattern) {
		if i < len(pattern) && pattern[i] != '.' {
			continue
		}
		label, lok := host_label(pattern[start:i], made == 0, count > 1, allocator)
		if !lok || (label.kind == .Capture && host_captures(list[:made]) >= MAX_PARAMS) {
			host_free_labels(list[:made], allocator) // Frees the list too: its start is the start of list.
			return nil, false
		}
		list[made] = label
		made += 1
		start = i + 1
	}
	return list, true
}

// host_free_labels frees the labels of a host pattern and the list itself.
@(private)
host_free_labels :: proc(labels: []Host_Label, allocator: mem.Allocator) {
	for label in labels {
		if label.kind != .Many {
			delete(label.text, allocator)
		}
	}
	delete(labels, allocator)
}

// host_match tells whether host (without a port) fits the labels. The labels are compared from the
// right. The values of the captures go to values in the order of the pattern. Nothing is allocated.
@(private)
host_match :: proc(labels: []Host_Label, host: string, values: ^[MAX_PARAMS]string) -> bool {
	end := len(host) // The labels from end to the left are not used yet.
	next := host_captures(labels)
	for i := len(labels) - 1; i >= 0; i -= 1 {
		label := labels[i]
		if end < 0 {
			return false
		}
		if label.kind == .Many {
			return end > 0
		}
		dot := strings.last_index_byte(host[:end], '.')
		part := host[dot + 1:end]
		end = dot
		if len(part) == 0 {
			return false
		}
		switch label.kind {
		case .Literal:
			if !equal_fold(part, label.text) {
				return false
			}
		case .Capture:
			next -= 1
			values[next] = part
		case .Many:
		}
	}
	return end < 0
}

// request_host returns the Host header without its port, or "" when there is none.
@(private)
request_host :: proc(headers: []parse.Header) -> string {
	for h in headers {
		if len(h.name) == 4 && equal_fold(h.name, "host") {
			value := h.value
			if len(value) > 0 && value[0] == '[' {
				if close := strings.index_byte(value, ']'); close >= 0 {
					return value[:close + 1]
				}
				return value
			}
			if colon := strings.index_byte(value, ':'); colon >= 0 {
				return value[:colon]
			}
			return value
		}
	}
	return ""
}

// host_find returns the index of the host view for host: an exact host first, then the patterns.
@(private)
host_find :: proc(root: ^App($S), host: string, values: ^[MAX_PARAMS]string) -> int {
	for pass in 0 ..< 2 {
		for &record, i in root.hosts {
			if host_exact(record.labels) == (pass == 0) && host_match(record.labels, host, values) {
				return i
			}
		}
	}
	return -1
}

// host returns a view whose routes only match the given Host pattern: dot-separated labels, exact, "*" as the first
// label, or ":name" captures (read with param). No port. The same pattern, in any case, gives the same routes.
// Fails: a nil app returns an empty view; a bad pattern or a call after start gives a bad view (routes refused).
// Memory: the pattern is copied into the app. Both failures are noted for app_error.
// See: group, mount, app_error
host :: proc(a: ^App($S), pattern: string) -> App(S) {
	root := app_root(a)
	if root == nil {
		return {}
	}
	view: App(S)
	view.allocator = root.allocator
	view._root = root
	view._group_id = -1
	if !app_writable(root, "host", pattern) {
		view._bad = true
		return view
	}
	labels, ok := host_parse(pattern, root.allocator)
	if !ok {
		app_note(root, "host", pattern, "a host pattern is labels with dots: exact, `*` first, or `:name`, and no port")
		view._bad = true
		return view
	}
	index := -1
	for &record, i in root.hosts {
		if len(record.labels) == len(labels) && host_labels_equal(record.labels, labels) {
			index = i
		}
	}
	if index >= 0 {
		host_free_labels(labels, root.allocator)
	} else {
		pattern_copy, perr := strings.clone(pattern, root.allocator)
		if perr != nil {
			app_note(root, "host", pattern, "out of memory")
			host_free_labels(labels, root.allocator)
			view._bad = true
			return view
		}
		record := Host_Record(S){labels = labels, pattern = pattern_copy}
		router_init(&record.router, root.allocator)
		record.routes = make([dynamic]Route_Record(S), 0, 4, root.allocator)
		if _, err := append(&root.hosts, record); err != nil {
			app_note(root, "host", pattern, "out of memory")
			delete(pattern_copy, root.allocator)
			host_free_labels(labels, root.allocator)
			view._bad = true
			return view
		}
		index = len(root.hosts) - 1
	}
	group_id := len(root.groups)
	_, gerr := append(&root.groups, Group_Record(S){mw_ids = make([dynamic]int, 0, 2, root.allocator), host = index + 1})
	if gerr != nil {
		app_note(root, "host", pattern, "out of memory")
		view._bad = true
		return view
	}
	view._group_id = group_id
	view._host = index + 1
	return view
}

@(private)
host_labels_equal :: proc(a, b: []Host_Label) -> bool {
	for label, i in a {
		if label.kind != b[i].kind || label.text != b[i].text {
			return false
		}
	}
	return true
}

// hosts_destroy releases the host views of an app.
@(private)
hosts_destroy :: proc(a: ^App($S), alloc: mem.Allocator) {
	for &record in a.hosts {
		routes_destroy(&record.routes, alloc)
		router_destroy(&record.router)
		if len(record.pattern) > 0 {
			delete(record.pattern, alloc)
		}
		host_free_labels(record.labels, alloc)
	}
	delete(a.hosts)
	a.hosts = nil
}

// match_hosts is router_match for an app that has host views. It returns the result, the routes that
// its route_index points into, and the host view it used or matched (1 + index), or 0.
// The routes of the host come first. A host with no route for the path falls back to the app's own
// routes, but a 405 of the host is kept if the app has no route either.
@(private)
match_hosts :: proc (
	root: ^App($S),
	method, path: string,
	headers: []parse.Header,
	params: ^[MAX_PARAMS]Param,
	allow_buf: []u8,
) -> (res: Router_Result, routes: ^[dynamic]Route_Record(S), view: int) {
	host := request_host(headers)
	values: [MAX_PARAMS]string
	index := -1
	if len(host) > 0 {
		index = host_find(root, host, &values)
	}
	if index < 0 {
		return router_match(&root.router, method, path, params, allow_buf), &root.routes, 0
	}
	record := &root.hosts[index]
	res = router_match(&record.router, method, path, params, allow_buf)
	if res.status == .Found {
		taken := 0
		for label in record.labels {
			if label.kind == .Capture {
				// route_add proved that the values of the path and of the host together fit MAX_PARAMS.
				params[res.param_count] = Param{key = label.text, value = values[taken]}
				res.param_count += 1
				taken += 1
			}
		}
		return res, &record.routes, index + 1
	}
	if res.status == .Method_Not_Allowed {
		other: [ALLOW_BUF_BYTES]u8 = ---
		own := router_match(&root.router, method, path, params, other[:])
		if own.status == .Found {
			return own, &root.routes, index + 1
		}
		return res, &root.routes, index + 1
	}
	return router_match(&root.router, method, path, params, allow_buf), &root.routes, index + 1
}
