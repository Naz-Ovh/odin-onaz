package ono

import "core:mem"

// The request-time half of mount: enter the typed context of the inner app, run its chain,
// and copy the response state back to the outer request.

// mount_route_enter runs a mounted route inside its inner app.
@(private)
mount_route_enter :: proc(c: ^Ctx($S), d: ^Mount_Route_Data, sub: ^App($T)) -> Res {
	if d.route_index < 0 || d.route_index >= len(sub.routes) {
		return text(404, "Not Found\n")
	}
	inner_path := mount_strip_path(c.path, d.skip_segs)
	url_prefix := mount_url_prefix(c._url_prefix, d.prefix, c.arena)
	return mount_enter(c, sub, inner_path, url_prefix, sub.routes[d.route_index].chain)
}

// mount_fallback_enter runs the inner 404 or 405 chain with the path without the prefix.
@(private)
mount_fallback_enter :: proc(c: ^Ctx($S), d: ^Mount_Fallback_Data, sub: ^App($T)) -> Res {
	inner_path := mount_strip_path(c.path, d.skip_segs)
	chain := sub.not_found_chain
	if d.method_not_allowed {
		chain = sub.method_not_allowed_chain
	}
	if len(sub.fallbacks) != 0 {
		if group_chain := fallback_chain(sub, inner_path, 0, d.method_not_allowed); group_chain != nil {
			chain = group_chain
		}
	}
	url_prefix := mount_url_prefix(c._url_prefix, d.prefix, c.arena)
	return mount_enter(c, sub, inner_path, url_prefix, chain)
}

// mount_enter makes the typed context of the inner app in one request, runs its chain and copies
// the response parts of the request back. The inner app sees the same request values and hooks.
@(private)
mount_enter :: proc(
	c: ^Ctx($S),
	sub: ^App($T),
	inner_path, url_prefix: string,
	chain: []Chain_Entry(T),
) -> Res {
	inner: Ctx(T) = ---
	inner.request = c.request
	inner.path = inner_path
	inner._full_path = full_path(c)
	inner._root = sub
	inner._env = &sub._env
	inner._url_prefix = url_prefix
	inner.app = &sub.state
	inner._chain = chain
	inner._cursor = 0
	inner._frame = nil
	inner._sse_buf = {}
	inner.jwt_claims = c.jwt_claims
	inner.jwt_header = c.jwt_header
	inner.jwt_payload = c.jwt_payload
	inner.jwt_verified = c.jwt_verified
	res := next(&inner)
	if _, is_later := res.(Later); is_later {
		if inner._loops != nil && (cast(^Late_Loop)inner._loops.late_loop) != nil && (cast(^Late_Loop)inner._loops.late_loop).current_slot != nil {
			if !late_save_inner((cast(^Late_Loop)inner._loops.late_loop).current_slot, &inner) {
				res = Http_Error{status = 500, message = "out of memory"}
			}
		}
	} else if e, is_err := res.(Http_Error); is_err && sub.error_handler != nil {
		res = sub.error_handler(&inner, e)
	}
	// Everything that the inner app left in the request goes back, except how it saw the path and itself.
	path, whole, prefix, env := c.path, c._full_path, c._url_prefix, c._env
	c.request = inner.request
	c.path, c._full_path, c._url_prefix, c._env = path, whole, prefix, env
	if _, is_later := res.(Later); is_later && inner._loops != nil {
		if ll := (cast(^Late_Loop)inner._loops.late_loop); ll != nil && ll.current_slot != nil {
			slot := cast(^Late_Slot)ll.current_slot
			if !slot.landed {
				late_relocate_ctx(cast(^Ctx(Empty))c, slot.reloc)
			}
		}
	}
	c.jwt_claims = inner.jwt_claims
	c.jwt_header = inner.jwt_header
	c.jwt_payload = inner.jwt_payload
	c.jwt_verified = inner.jwt_verified
	return res
}

// mount_strip_path removes the first segs segments of path and keeps a leading slash.
@(private)
mount_strip_path :: proc(path: string, segs: int) -> string {
	if segs <= 0 || len(path) == 0 || path[0] != '/' {
		return path
	}
	pos := 1
	for _ in 0 ..< segs {
		if pos >= len(path) {
			return "/"
		}
		_, next, more := advance_segment(path, pos)
		if !more {
			return "/"
		}
		pos = next
	}
	if pos >= len(path) {
		return "/"
	}
	// next is the byte after the slash that the segment took, so pos - 1 is that slash.
	if pos <= 0 || pos > len(path) || path[pos - 1] != '/' {
		return "/"
	}
	return path[pos - 1:]
}

// mount_url_prefix joins the prefix of an outer mount with the prefix of this mount.
@(private)
mount_url_prefix :: proc(outer, own: string, alloc: mem.Allocator) -> string {
	if len(outer) == 0 || outer == "/" {
		return own
	}
	if len(own) == 0 || own == "/" {
		return outer
	}
	buf, err := make([]u8, len(outer) + len(own), alloc)
	if err != nil {
		return own
	}
	copy(buf, outer)
	copy(buf[len(outer):], own)
	return string(buf)
}
