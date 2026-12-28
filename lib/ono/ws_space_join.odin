package ono

import "core:mem"
import "core:time"

// ws_space_scratch_alloc returns the decode allocator of the owner route for foreign input.
@(private)
ws_space_scratch_alloc :: proc(sp: ^Ws_Space) -> mem.Allocator {
	oroute := sp.owner_route
	if !oroute.scratch_ready {
		if !req_arena_init(&oroute.scratch, sp.owner.allocator) {
			return {}
		}
		oroute.scratch_ready = true
	} else {
		req_arena_free_all(&oroute.scratch)
	}
	return req_arena_allocator(&oroute.scratch)
}

// ws_space_run_join runs one join with the busy count held, then drains deferred leaves.
@(private)
ws_space_run_join :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member) {
	sp.busy += 1
	ws_space_process_join(sp, m)
	sp.busy -= 1
	ws_space_empty_check(sp)
	ws_space_drain(sp)
}

// ws_space_process_join accepts or refuses one joining member. Owner loop only.
@(private)
ws_space_process_join :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member) {
	if ws_space_ended_t(sp) || sp.end_pending || !sp.started {
		_ = ws_space_close_member(sp, m, 1013, "space ended")
		return
	}
	if ws_space_member_flag(m, WS_SPACE_MEMBER_CONN_CLOSED) {
		return
	}
	if len(sp.members) >= sp.route.max_members {
		_ = ws_space_close_member(sp, m, 1008, "space full")
		return
	}
	first := len(sp.members) == 0
	ws_space_member_id_store(m, sp.next_id)
	sp.next_id += 1
	if sp.next_id == 0 {
		sp.next_id = 1
	}
	if _, aerr := append(&sp.members, m); aerr != nil {
		_ = ws_space_close_member(sp, m, 1011, "out of memory")
		return
	}
	ws_space_member_acquire(m)
	m.index = u32(len(sp.members) - 1)
	part := m.part
	part.joined += 1
	if part.joined == 1 {
		ws_space_part_acquire(part)
		if _, aerr := append(&sp.parts, part); aerr != nil {
			ws_space_part_release(part)
			part.joined -= 1
			last := sp.members[len(sp.members) - 1]
			sp.members[m.index] = last
			last.index = m.index
			resize(&sp.members, len(sp.members) - 1)
			m.index = max(u32)
			ws_space_member_release(m)
			_ = ws_space_close_member(sp, m, 1011, "out of memory")
			return
		}
	}
	m.joined = true
	if first {
		ws_space_idle_remove(sp)
		ws_space_tick_add(sp)
		sp.last_tick = time.tick_now()
	}
	accepted := true
	if sp.route.open != nil {
		accepted = sp.route.open(sp.live, rawptr(m))
	}
	if accepted {
		return
	}
	ws_space_leave_one(sp, m, 1008, "join refused", false)
}

// ws_space_leave_one removes m from the space once: array swap, part count, close callback,
// the close of its socket when a code is given, then the array reference. Owner loop only.
@(private)
ws_space_leave_one :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member, code: u16, reason: string, run_close: bool) {
	if m.left_done {
		return
	}
	m.left_done = true
	in_array := m.index != max(u32)
	if in_array {
		last := sp.members[len(sp.members) - 1]
		sp.members[m.index] = last
		last.index = m.index
		resize(&sp.members, len(sp.members) - 1)
		m.index = max(u32)
		part := m.part
		part.joined -= 1
		if part.joined == 0 {
			for i in 0 ..< len(sp.parts) {
				if sp.parts[i] == part {
					sp.parts[i] = sp.parts[len(sp.parts) - 1]
					resize(&sp.parts, len(sp.parts) - 1)
					break
				}
			}
			ws_space_part_release(part)
		}
	}
	if run_close && m.joined && !m.close_done {
		m.close_done = true
		if sp.route.close != nil {
			sp.route.close(sp.live, rawptr(m))
		}
	}
	if code != 0 {
		_ = ws_space_close_member(sp, m, code, reason)
	}
	// Last: at a server stop the loop of m may already have dropped every other reference.
	if in_array {
		ws_space_member_release(m)
	}
}

// ws_space_empty_check takes an empty started space out of the tick list and into the idle queue.
@(private)
ws_space_empty_check :: proc(sp: ^Ws_Space) {
	if len(sp.members) == 0 && !ws_space_ended_t(sp) && !sp.end_pending {
		ws_space_tick_remove(sp)
		ws_space_idle_arm_new(sp)
	}
}

// ws_space_request_leave asks for the leave of m: now, or behind the running callback.
@(private)
ws_space_request_leave :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member) {
	if m.left_done || m.leave_queued {
		return
	}
	if sp.busy > 0 {
		ws_space_member_acquire(m)
		m.leave_queued = true
		m.leave_next = nil
		if sp.leave_tail != nil {
			sp.leave_tail.leave_next = m
		} else {
			sp.leave_head = m
		}
		sp.leave_tail = m
		return
	}
	sp.busy += 1
	ws_space_leave_one(sp, m, 0, "", true)
	sp.busy -= 1
	ws_space_drain(sp)
}

// ws_space_drain runs the deferred leaves of a space, then a deferred end. Owner loop only.
@(private)
ws_space_drain :: proc(sp: ^Ws_Space) {
	if sp.busy > 0 {
		return
	}
	for sp.leave_head != nil {
		m := sp.leave_head
		sp.leave_head = m.leave_next
		if sp.leave_head == nil {
			sp.leave_tail = nil
		}
		m.leave_next = nil
		m.leave_queued = false
		sp.busy += 1
		ws_space_leave_one(sp, m, 0, "", true)
		sp.busy -= 1
		ws_space_member_release(m)
	}
	ws_space_empty_check(sp)
	if sp.end_pending && !ws_space_ended_t(sp) {
		sp.end_pending = false
		ws_space_finish(sp, 1001, "space ended")
	}
}

// ws_space_process_msg handles one message of a joined member. Owner loop only.
@(private)
ws_space_process_msg :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member, kind: Ws_Kind, data: []u8, alloc: mem.Allocator) {
	if ws_space_ended_t(sp) || !m.joined || m.left_done {
		return
	}
	if ws_space_member_flag(m, WS_SPACE_MEMBER_KICK) {
		return
	}
	if sp.route.message != nil {
		sp.route.message(sp.live, rawptr(m), kind, data, alloc)
	}
}
