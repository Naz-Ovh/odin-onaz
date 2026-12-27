package ono

import "onaz:ono/middleware"
import "core:mem"
import "core:sync"
import "onaz:net/loop"
import ws_server "onaz:net/ws/server"

// ws_hex_nibble turns one hex digit into its value.
@(private)
ws_hex_nibble :: proc(ch: u8) -> (u8, bool) {
	switch {
	case ch >= '0' && ch <= '9':
		return ch - '0', true
	case ch >= 'a' && ch <= 'f':
		return ch - 'a' + 10, true
	case ch >= 'A' && ch <= 'F':
		return ch - 'A' + 10, true
	}
	return 0, false
}

// ws_decode_param_into decodes percent escapes into dst and returns the decoded slice. Invalid
// escapes keep the raw text, as query does. len(dst) must be at least len(raw).
@(private)
ws_decode_param_into :: proc(dst: []u8, raw: string) -> string {
	needs_work := false
	for i in 0 ..< len(raw) {
		if raw[i] == '%' {
			needs_work = true
			break
		}
	}
	if !needs_work {
		copy(dst[:len(raw)], transmute([]u8)raw)
		return string(dst[:len(raw)])
	}
	n, i := 0, 0
	for i < len(raw) {
		ch := raw[i]
		if ch == '%' && i + 2 < len(raw) {
			hi, hi_ok := ws_hex_nibble(raw[i + 1])
			lo, lo_ok := ws_hex_nibble(raw[i + 2])
			if !hi_ok || !lo_ok {
				copy(dst[:len(raw)], transmute([]u8)raw)
				return string(dst[:len(raw)])
			}
			dst[n] = (hi << 4) | lo
			n += 1
			i += 3
			continue
		}
		if ch == '%' {
			copy(dst[:len(raw)], transmute([]u8)raw)
			return string(dst[:len(raw)])
		}
		dst[n] = ch
		n += 1
		i += 1
	}
	return string(dst[:n])
}

// ws_conn_make allocates a connection state and copies the path texts and decoded path values.
@(private)
ws_conn_make :: proc(c: ^Ctx($S), d: ^Ws_Route(S), l: ^Ws_Loop) -> ^Ws(S) {
	count := min(c.param_count, MAX_PARAMS)
	total := count * size_of(Param) + len(c.path) + len(c._request_id)
	whole := full_path(c)
	if whole != c.path {
		total += len(whole)
	}
	for i in 0 ..< count {
		total += len(c.params[i].key) + len(c.params[i].value)
	}
	block, berr := mem.alloc_bytes(size_of(Ws(S)) + total, align_of(Ws(S)), l.allocator)
	if berr != nil {
		return nil
	}
	ws := cast(^Ws(S))raw_data(block)
	ws^ = Ws(S){
		_dead          = Ws_Dead_Link{free = proc(data: rawptr) {
			ws_conn_release(cast(^Ws(S))data)
		}},
		app            = c.app,
		_loop          = l,
		_slot          = -1,
		_route         = rawptr(d),
		pattern        = route_pattern(c),
		language       = middleware.language(c),
		language_index = middleware.language_index(c),
		_clone         = block[size_of(Ws(S)):],
	}
	clone := ws._clone
	off := count * size_of(Param)
	ws.path = copy_str_into(clone, &off, c.path)
	if whole == c.path {
		ws.full_path = ws.path
	} else {
		ws.full_path = copy_str_into(clone, &off, whole)
	}
	ws.request_id = copy_str_into(clone, &off, c._request_id)
	if count > 0 {
		params := ([^]Param)(raw_data(clone))
		for i in 0 ..< count {
			key := copy_str_into(clone, &off, c.params[i].key)
			raw := c.params[i].value
			dst := clone[off:off + len(raw)]
			value := ws_decode_param_into(dst, raw)
			off += len(raw)
			params[i] = Param{key = key, value = value}
		}
		ws._params = ([^]Param)(raw_data(clone))[:count]
	}
	return ws
}

// ws_conn_has_request_state tells if middleware left values or login data that need the arena.
@(private)
ws_conn_has_request_state :: proc(c: ^Ctx($S)) -> bool {
	if c._values != nil {
		return true
	}
	return len(c.jwt_payload) > 0 || c.jwt_verified || len(c.jwt_header.typ) > 0 || len(c.jwt_header.kid) > 0 ||
		len(c.jwt_claims.iss) > 0 || len(c.jwt_claims.sub) > 0 || len(c.jwt_claims.aud) > 0 || len(c.jwt_claims.jti) > 0 ||
		c.jwt_claims.has_exp || c.jwt_claims.has_nbf || c.jwt_claims.has_iat
}

// ws_conn_copy_auth stores what a login middleware left on the request, only when there is one.
@(private)
ws_conn_copy_auth :: proc(c: ^Ctx($S), ws: ^Ws(S), allocator: mem.Allocator) -> bool {
	has := len(c.jwt_payload) > 0 || c.jwt_verified || len(c.jwt_header.typ) > 0 || len(c.jwt_header.kid) > 0 ||
		len(c.jwt_claims.iss) > 0 || len(c.jwt_claims.sub) > 0 || len(c.jwt_claims.aud) > 0 || len(c.jwt_claims.jti) > 0 ||
		c.jwt_claims.has_exp || c.jwt_claims.has_nbf || c.jwt_claims.has_iat
	if !has {
		return true
	}
	auth, err := new(Ws_Auth, allocator)
	if err != nil || auth == nil {
		return false
	}
	auth^ = Ws_Auth{
		claims   = c.jwt_claims,
		header   = c.jwt_header,
		payload  = c.jwt_payload,
		verified = c.jwt_verified,
	}
	ws._auth = auth
	return true
}

// ws_conn_adopt_request takes the request arena over when middleware left values or login data,
// as late_move does, so texts stay valid for the life of the connection. It returns false when the
// arena could not be moved; the caller closes the socket then.
@(private)
ws_conn_adopt_request :: proc(c: ^Ctx($S), ws: ^Ws(S), l: ^Ws_Loop) -> bool {
	if !ws_conn_has_request_state(c) {
		return true
	}
	if l == nil {
		return false
	}
	// A ws route reached inside late_run already moved the request into a slot arena.
	if c._loops != nil && (cast(^Late_Loop)c._loops.late_loop) != nil && (cast(^Late_Loop)c._loops.late_loop).current_slot != nil {
		ll := cast(^Late_Loop)c._loops.late_loop
		slot := cast(^Late_Slot)ll.current_slot
		old := slot.arena_box
		if old == nil {
			return false
		}
		if !ws_conn_copy_auth(c, ws, req_arena_allocator(&old.arena)) {
			return false
		}
		fresh, ok := late_arena_take(ll)
		if !ok {
			return false
		}
		slot.arena_box = fresh
		slot.arena_alloc = req_arena_allocator(&fresh.arena)
		c.arena = slot.arena_alloc
		ws._box, ws._headers, ws._values = old, c.req_headers, c._values
		return true
	}
	w := cast(^Loop_Worker(S))l.worker
	if w == nil || w.arena == nil {
		return false
	}
	if _, ok := head_copy_and_relocate(c); !ok {
		return false
	}
	if !ws_conn_copy_auth(c, ws, w.arena_alloc) {
		return false
	}
	fresh, ok := ws_loop_arena_take(l)
	if !ok {
		return false
	}
	old := w.arena
	w.arena = fresh
	w.arena_alloc = req_arena_allocator(&fresh.arena)
	c.arena = w.arena_alloc
	ws._box, ws._headers, ws._values = old, c.req_headers, c._values
	return true
}

// ws_conn_discard frees a connection state that never reached open.
@(private)
ws_conn_discard :: proc(ws: ^Ws($S)) {
	if ws != nil && ws._dead_queued {
		ws_dead_unlink(ws._loop, rawptr(ws))
	}
	ws_conn_release(ws)
}

// ws_conn_defer_free links a closed state for release at the end of the loop turn, allocating nothing.
@(private)
ws_conn_defer_free :: proc(ws: ^Ws($S)) {
	l := ws._loop
	if l == nil || ws._dead_queued || ws._dead.free == nil {
		if !ws._dead_queued {
			ws_conn_release(ws)
		}
		return
	}
	ws._dead_queued = true
	ws._dead.next = l.dead_head
	l.dead_head = rawptr(ws)
}

// ws_conn_release frees the connection memory, its arenas and the taken request arena.
@(private)
ws_conn_release :: proc(ws: ^Ws($S)) {
	if ws == nil {
		return
	}
	l := ws._loop
	if l == nil {
		return
	}
	allocator := l.allocator
	if ws._arena != nil {
		req_arena_destroy(ws._arena)
		free(ws._arena, allocator)
		ws._arena = nil
	}
	if ws._msg_arena != nil {
		req_arena_destroy(ws._msg_arena)
		free(ws._msg_arena, allocator)
		ws._msg_arena = nil
	}
	box := ws._box
	ws._box = nil
	free(ws, allocator)
	if box != nil {
		ws_loop_arena_put(l, box)
	}
}

// ws_conn_on_open registers the slot and runs the user's open callback.
@(private)
ws_conn_on_open :: proc(ws: ^Ws($S), c: ^ws_server.Conn) {
	if ws == nil || c == nil {
		return
	}
	ws._conn = c
	ws._opened = true
	l := ws._loop
	if l != nil {
		if c.deflate_on && l.app != nil {
			ws._deflated = true
			sync.atomic_add(&l.app.deflated_conns, 1)
		}
		slot, generation := ws_conn_attach_slot(l, c)
		if slot >= 0 {
			ws._slot, ws._generation = slot, generation
			ws_route_count_add(l, ws._route, 1)
		}
		if l.pending_ws == rawptr(ws) {
			l.pending_ws = nil
		}
	}
	route := (^Ws_Route(S))(ws._route)
	if route == nil || route.handlers.open == nil {
		return
	}
	route.handlers.open(ws)
}

// ws_conn_on_close runs the user's close callback once for each open, then waits for the turn-end release.
@(private)
ws_conn_on_close :: proc(ws: ^Ws($S), c: ^ws_server.Conn, code: u16, reason: []u8) {
	if ws == nil {
		return
	}
	if ws._conn == nil {
		ws._conn = c
	}
	if ws._deflated {
		ws._deflated = false
		if ws._loop != nil && ws._loop.app != nil {
			sync.atomic_add(&ws._loop.app.deflated_conns, -1)
		}
	}
	notify := ws._opened && !ws._closed
	if notify {
		ws._closed = true
	}
	ws._conn = nil
	ws._batch_outer = nil
	ws._batch_depth = 0
	if notify {
		route := (^Ws_Route(S))(ws._route)
		if route != nil && route.handlers.close != nil {
			route.handlers.close(ws, code, string(reason))
		}
	}
	ws_users_conn_closed(ws)
	ws_topics_conn_closed(ws)
	ws_conn_detach(ws)
	ws_conn_defer_free(ws)
}

// ws_conn_on_drain runs the user's drain callback.
@(private)
ws_conn_on_drain :: proc(ws: ^Ws($S)) {
	if ws == nil || ws._closed {
		return
	}
	route := (^Ws_Route(S))(ws._route)
	if route != nil && route.handlers.drain != nil {
		route.handlers.drain(ws)
	}
	ws_topics_drain(ws)
}

// ws_conn_detach frees the connection slot so handles from other threads go stale.
@(private)
ws_conn_detach :: proc(ws: ^Ws($S)) {
	l := ws._loop
	if l == nil {
		return
	}
	if ws._slot >= 0 {
		ws_conn_detach_slot(l, ws._slot, ws._generation)
		ws._slot = -1
		ws_route_count_add(l, ws._route, -1)
	}
}

// ws_conn_attach_slot registers a connection in the slot table of its loop.
@(private)
ws_conn_attach_slot :: proc(l: ^Ws_Loop, c: ^ws_server.Conn) -> (slot: i32, generation: u32) {
	slot = -1
	sync.mutex_lock(&l.mutex)
	if l.active {
		slot, generation = ws_slot_take_locked(l, c)
	}
	sync.mutex_unlock(&l.mutex)
	return slot, generation
}

// ws_conn_detach_slot frees one slot so handles of it go stale.
@(private)
ws_conn_detach_slot :: proc(l: ^Ws_Loop, slot: i32, generation: u32) {
	sync.mutex_lock(&l.mutex)
	if slot >= 0 && int(slot) < len(l.slots) {
		entry := &l.slots[slot]
		if entry.active && entry.generation == generation {
			entry.active = false
			entry.conn = nil
			if _, err := append(&l.free_slots, int(slot)); err != nil {
				// The slot stays unused; handles of it are still stale.
			}
		}
	}
	sync.mutex_unlock(&l.mutex)
}

// ws_conn_loop_close closes a socket of the loop when the loop is still there.
@(private)
ws_conn_loop_close :: proc(l: ^Ws_Loop, sock: loop.Socket) {
	if l != nil && l.lp != nil {
		loop.close(l.lp, sock)
	}
}
