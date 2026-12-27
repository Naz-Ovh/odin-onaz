package ono

import "core:fmt"
import "core:strings"

// describe adds the OpenAPI text of one route. The pattern is the one of the route, and on a group it
// is joined with the prefix as for the route. A problem (an unknown method or pattern, a route
// described twice, an id used twice, a param that the pattern has not) is noted for app_error.
// All text and rules are copied, so the rules may live on the stack. A route that does not exist is found at start.
describe :: proc(a: ^App($S), method, pattern: string, doc: Route_Doc) -> bool {
	root := app_root(a)
	if root == nil || a._bad {
		return false
	}
	if !app_writable(root, "describe", pattern) {
		return false
	}
	final_pattern := pattern
	builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 {
		builder = strings.builder_make(root.allocator)
		final_pattern, joined = join_group_pattern(a.prefix, pattern, &builder)
	}
	defer if joined {
		strings.builder_destroy(&builder)
	}
	label_buf: [200]u8
	label := fmt.bprintf(label_buf[:], "%s %s", method, final_pattern)
	if a._host > 0 {
		app_note(root, "describe", label, "routes of a host are not part of the OpenAPI document")
		return false
	}
	d := docs_get(root)
	if d == nil {
		app_note(root, "describe", label, "out of memory")
		return false
	}
	if reason := docs_add(d, method, final_pattern, doc); len(reason) > 0 {
		app_note(root, "describe", label, reason)
		return false
	}
	return true
}
