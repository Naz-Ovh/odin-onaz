package ono

import "core:strings"
import "core:sync"
import "core:time"

// ws_space_loop_load reads the space state of a loop. Acquire pairs with the Release store of
// ws_space_loop_ensure, so a foreign reader that sees the state also sees its fields.
@(private)
ws_space_loop_load :: #force_inline proc(l: ^Ws_Loop) -> ^Ws_Loop_Spaces {
	return sync.atomic_load_explicit(&l.spaces, .Acquire)
}

// ws_space_loop_ensure returns the space state of this loop, making it at the first space join.
@(private, require_results)
ws_space_loop_ensure :: proc(l: ^Ws_Loop) -> ^Ws_Loop_Spaces {
	if spaces := ws_space_loop_load(l); spaces != nil {
		return spaces
	}
	fresh, ferr := new(Ws_Loop_Spaces, l.allocator)
	if ferr != nil || fresh == nil {
		return nil
	}
	fresh^ = Ws_Loop_Spaces{
		lp       = l.lp,
		routes   = make([dynamic]^Ws_Space_Owner_Route, 0, 0, l.allocator),
		outboxes = make([dynamic]^Ws_Space_Outbox, 0, 0, l.allocator),
		parts    = make(map[^Ws_Space]^Ws_Space_Part, 0, l.allocator),
	}
	// Release publishes the finished state to foreign readers of ws_space_loop_load.
	sync.atomic_store_explicit(&l.spaces, fresh, .Release)
	return fresh
}

// ws_space_owner_route returns the owner state of route on loop, making it on first use there.
@(private, require_results)
ws_space_owner_route :: proc(l: ^Ws_Loop, route: ^Ws_Space_Route) -> ^Ws_Space_Owner_Route {
	spaces := ws_space_loop_ensure(l)
	if spaces == nil {
		return nil
	}
	for oroute in spaces.routes {
		if oroute.route == route {
			return oroute
		}
	}
	fresh, ferr := new(Ws_Space_Owner_Route, l.allocator)
	if ferr != nil || fresh == nil {
		return nil
	}
	fresh^ = Ws_Space_Owner_Route{
		route     = route,
		owner_loop = l,
	}
	if _, aerr := append(&spaces.routes, fresh); aerr != nil {
		free(fresh, l.allocator)
		return nil
	}
	return fresh
}

// ws_space_owner_list_remove takes a space out of the owner route list of all owned spaces.
@(private)
ws_space_owner_list_remove :: proc(sp: ^Ws_Space) {
	oroute := sp.owner_route
	if sp.owner_prev != nil {
		sp.owner_prev.owner_next = sp.owner_next
	} else {
		oroute.all_head = sp.owner_next
	}
	if sp.owner_next != nil {
		sp.owner_next.owner_prev = sp.owner_prev
	}
	sp.owner_next, sp.owner_prev = nil, nil
}

// ws_space_make makes a fresh space owned by loop, with the owner reference only.
@(private, require_results)
ws_space_make :: proc(route: ^Ws_Space_Route, l: ^Ws_Loop, ws_view: ^Ws(u8)) -> ^Ws_Space {
	alloc := l.allocator
	sp, serr := new(Ws_Space, alloc)
	if serr != nil || sp == nil {
		return nil
	}
	key, kerr := strings.clone(ws_view.path, alloc)
	if kerr != nil {
		free(sp, alloc)
		return nil
	}
	params, pok := ws_space_clone_params(ws_view, alloc)
	if !pok {
		if len(key) > 0 {
			delete(key, alloc)
		}
		free(sp, alloc)
		return nil
	}
	live := route.make_live(route.data, alloc)
	if live == nil {
		if len(key) > 0 {
			delete(key, alloc)
		}
		ws_space_free_params(params, alloc, len(params))
		free(sp, alloc)
		return nil
	}
	oroute := ws_space_owner_route(l, route)
	if oroute == nil {
		route.free_live(live, alloc)
		if len(key) > 0 {
			delete(key, alloc)
		}
		ws_space_free_params(params, alloc, len(params))
		free(sp, alloc)
		return nil
	}
	sp^ = Ws_Space{
		refs        = 1,
		route       = route,
		live        = live,
		key         = key,
		params      = params,
		owner       = l,
		owner_route = oroute,
		allocator   = alloc,
		shard       = int(ws_space_hash(key) & WS_SPACE_SHARD_MASK),
		next_id     = 1,
		last_tick   = time.tick_now(),
		members     = make([dynamic]^Ws_Space_Member, 0, 0, alloc),
		parts       = make([dynamic]^Ws_Space_Part, 0, 0, alloc),
	}
	// The typed live value starts with its core space pointer; publish it before the space is used.
	(cast(^rawptr)live)^ = rawptr(sp)
	sp.owner_next = oroute.all_head
	if oroute.all_head != nil {
		oroute.all_head.owner_prev = sp
	}
	oroute.all_head = sp
	return sp
}

// ws_space_member_make makes the one-block member of one connection with its first reference.
@(private, require_results)
ws_space_member_make :: proc(route: ^Ws_Space_Route, l: ^Ws_Loop, ws_view: ^Ws(u8)) -> ^Ws_Space_Member {
	block := route.make_member(route.data, l.allocator)
	if block == nil {
		return nil
	}
	m := cast(^Ws_Space_Member)block
	m^ = Ws_Space_Member{
		refs        = 1,
		route       = route,
		loop        = l,
		ws          = rawptr(ws_view),
		handle_slot = ws_view._slot,
		handle_gen  = ws_view._generation,
		allocator   = l.allocator,
		index       = max(u32),
	}
	ws_set_aux(ws_view, rawptr(m))
	return m
}

// ws_space_part_ensure links m into the part of its space on its loop, making the part there.
@(private, require_results)
ws_space_part_ensure :: proc(m: ^Ws_Space_Member, sp: ^Ws_Space) -> bool {
	if m.part != nil && m.part.space == sp {
		return true
	}
	alloc := m.allocator
	spaces := ws_space_loop_ensure(m.loop)
	if spaces == nil {
		return false
	}
	part := spaces.parts[sp]
	if part == nil {
		fresh, ferr := new(Ws_Space_Part, alloc)
		if ferr != nil || fresh == nil {
			return false
		}
		ws_space_acquire(sp)
		fresh^ = Ws_Space_Part{refs = 1, space = sp, loop = m.loop}
		part = fresh
		spaces.parts[sp] = part
		if spaces.parts[sp] != part {
			ws_space_part_release(part)
			return false
		}
	}
	ws_space_part_acquire(part)
	m.part = part
	m.in_part = true
	m.part_next = part.head
	m.part_prev = nil
	if part.head != nil {
		part.head.part_prev = m
	}
	part.head = m
	return true
}

// ws_space_part_remove unlinks m from its part on its loop. Loop thread only.
@(private)
ws_space_part_remove :: proc(m: ^Ws_Space_Member) {
	part := m.part
	if part == nil || !m.in_part {
		return
	}
	m.in_part = false
	// m.part stays: the owner still needs it to drop the joined count at the leave.
	// A running delivery keeps its next node in the part, and every unlink moves it on.
	if part.walk_next == m {
		part.walk_next = m.part_next
	}
	if m.part_prev != nil {
		m.part_prev.part_next = m.part_next
	} else {
		part.head = m.part_next
	}
	if m.part_next != nil {
		m.part_next.part_prev = m.part_prev
	}
	m.part_next, m.part_prev = nil, nil
	if part.head != nil {
		return
	}
	// The part is empty: take it out of the map and drop the map reference. The member keeps
	// its own part reference until it is freed, so the owner can still read m.part safely.
	spaces := ws_space_loop_load(part.loop)
	if spaces.parts[part.space] == part {
		delete_key(&spaces.parts, part.space)
	}
	ws_space_part_release(part)
}

// ws_space_close_direct closes the socket of a member of this loop.
@(private)
ws_space_close_direct :: proc(m: ^Ws_Space_Member, code: u16, reason: string) {
	view := cast(^Ws(u8))m.ws
	if view != nil && !view._closed {
		ws_close(view, code, reason)
	}
}

// ws_space_join_existing links m into an existing space, then runs or queues its join.
@(private)
ws_space_join_existing :: proc(m: ^Ws_Space_Member, sp: ^Ws_Space) {
	ws_space_acquire(sp)
	m.space = sp
	if !ws_space_part_ensure(m, sp) {
		m.space = nil
		ws_space_close_direct(m, 1011, "out of memory")
		if sp.owner == m.loop {
			ws_space_empty_check(sp)
		}
		ws_space_release(sp)
		return
	}
	if sp.owner == m.loop {
		ws_space_run_join(sp, m)
		return
	}
	rec := Ws_Space_Record{kind = .Join, space = sp, member = m}
	if ws_space_append_record(sp.owner, rec, nil, false) {
		ws_space_member_mark(m, WS_SPACE_MEMBER_JOIN_QUEUED)
	} else {
		ws_space_close_direct(m, 1013, "space queue full")
	}
}

// ws_space_open makes the member, runs enter, then joins it to its space.
// Joins and messages are dispatched only by the loop from socket events (hook_data and the
// handshake hooks in net/ws/server/conn.odin), and loop dispatch never re-enters while a
// callback runs, so no join or message can arrive inside a callback: only a close can, and
// closes defer to the leave queue of the space.
@(private)
ws_space_open :: proc(ws: ^Ws($S)) {
	route := cast(^Ws_Space_Route)ws_route_data(ws)
	if route == nil || ws._loop == nil {
		return
	}
	view := cast(^Ws(u8))rawptr(ws)
	l := ws._loop
	m := ws_space_member_make(route, l, view)
	if m == nil {
		ws_close(ws, 1011, "out of memory")
		return
	}
	// Hold this reference for the whole open: enter may send or close, the close handler then
	// drops only the connection reference and cannot free m under this proc.
	ws_space_member_acquire(m)
	defer ws_space_member_release(m)
	if route.enter != nil && !route.enter(rawptr(ws), route.data) {
		m.refused = true
		ws_close(ws, 1008, "join refused")
		return
	}
	if ws._closed || ws_space_member_flag(m, WS_SPACE_MEMBER_CONN_CLOSED) {
		return
	}
	user_text := ws_user_current(view)
	if len(user_text) > 0 {
		cloned, cerr := strings.clone(user_text, l.allocator)
		if cerr != nil {
			m.refused = true
			ws_close(ws, 1011, "out of memory")
			return
		}
		m.user = cloned
	}
	existing := ws_space_registry_lookup(route.state, ws.path)
	if existing != nil {
		ws_space_join_existing(m, existing)
		ws_space_release(existing)
		return
	}
	sp := ws_space_make(route, l, view)
	if sp == nil {
		m.refused = true
		ws_close(ws, 1011, "out of memory")
		return
	}
	found, claim := ws_space_registry_claim(sp)
	switch claim {
	case .Claimed:
		sp.busy += 1
		started_ok := true
		if route.start != nil {
			started_ok = route.start(sp.live)
		}
		sp.busy -= 1
		if !started_ok {
			sync.atomic_store_explicit(&sp.ended, 1, .Release)
			ws_space_owner_list_remove(sp)
			ws_space_registry_remove(sp)
			ws_space_release(sp)
			m.refused = true
			ws_close(ws, 1013, "space refused")
			return
		}
		sp.started = true
		ws_space_join_existing(m, sp)
	case .Exists:
		ws_space_owner_list_remove(sp)
		ws_space_release(sp)
		ws_space_join_existing(m, found)
		ws_space_release(found)
	case .Full:
		ws_space_owner_list_remove(sp)
		ws_space_release(sp)
		m.refused = true
		ws_close(ws, 1013, "space limit")
	case .Out_Of_Memory:
		ws_space_owner_list_remove(sp)
		ws_space_release(sp)
		m.refused = true
		ws_close(ws, 1011, "out of memory")
	}
}

// ws_space_message handles one message on the member loop.
@(private)
ws_space_message :: proc(ws: ^Ws($S), kind: Ws_Kind, data: []u8) {
	m := cast(^Ws_Space_Member)ws_aux(ws)
	if m == nil || m.space == nil {
		return
	}
	route := m.route
	sp := m.space
	if route.admit != nil {
		switch route.admit(route.data, rawptr(m), len(data)) {
		case .Ok:
		case .Drop:
			return
		case .Close:
			ws_close(ws, 1008, "rate limited")
			return
		}
	}
	if ws_space_member_flag(m, WS_SPACE_MEMBER_CONN_CLOSED) || ws_space_ended_t(sp) {
		return
	}
	if sp.owner == m.loop {
		// Direct on the owner loop, without a copy. A message cannot arrive while a callback
		// of this space runs (see ws_space_open), so no queue is needed here.
		ws_space_member_acquire(m)
		ws_space_acquire(sp)
		alloc := ws_parse_begin(cast(^Ws(u8))rawptr(ws))
		if alloc.procedure == nil {
			ws_close(ws, 1011, "out of memory")
			ws_space_release(sp)
			ws_space_member_release(m)
			return
		}
		sp.busy += 1
		ws_space_process_msg(sp, m, kind, data, alloc)
		sp.busy -= 1
		ws_space_drain(sp)
		ws_space_release(sp)
		ws_space_member_release(m)
		return
	}
	rec := Ws_Space_Record{kind = .Msg, msg_kind = kind, space = sp, member = m}
	if !ws_space_append_record(sp.owner, rec, data, false) {
		ws_space_close_direct(m, 1013, "space queue full")
	}
}

// ws_space_leave_route sends a leave to the owner: now on this loop, as a record, or linked
// by the member itself behind the records when even that does not fit.
@(private)
ws_space_leave_route :: proc(m: ^Ws_Space_Member) {
	sp := m.space
	if sp.owner == m.loop {
		ws_space_request_leave(sp, m)
		return
	}
	rec := Ws_Space_Record{kind = .Leave, space = sp, member = m}
	if ws_space_append_record(sp.owner, rec, nil, true) {
		return
	}
	spaces := ws_space_loop_ensure(m.loop)
	ws_space_member_acquire(m)
	m.leave_next = nil
	if spaces.leaves_tail != nil {
		spaces.leaves_tail.leave_next = m
	} else {
		spaces.leaves_head = m
	}
	spaces.leaves_tail = m
}

// ws_space_close removes the membership links of a closing connection.
@(private)
ws_space_close :: proc(ws: ^Ws($S), _code: u16, _reason: string) {
	m := cast(^Ws_Space_Member)ws_aux(ws)
	if m == nil {
		return
	}
	view := cast(^Ws(u8))rawptr(ws)
	ws_set_aux(view, nil)
	m.ws = nil
	ws_space_member_mark(m, WS_SPACE_MEMBER_CONN_CLOSED)
	ws_space_part_remove(m)
	sp := m.space
	if sp != nil && !m.refused {
		if sp.owner == m.loop {
			if m.joined {
				ws_space_request_leave(sp, m)
			}
		} else if ws_space_member_flag(m, WS_SPACE_MEMBER_JOIN_QUEUED) {
			ws_space_leave_route(m)
		}
	}
	ws_space_member_release(m)
}
