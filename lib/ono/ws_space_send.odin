package ono

import "onaz:net/loop"
import ws_server "onaz:net/ws/server"

// Ws_Space_Send_Result is the outcome of one direct frame attempt.
@(private)
Ws_Space_Send_Result :: enum u8 {
	Sent,
	Full,
	Closed,
}

// ws_space_try_send sends one shared frame to one member on its loop, looking only at the connection.
@(private)
ws_space_try_send :: proc(m: ^Ws_Space_Member, frame: ^Ws_Frame_Data) -> Ws_Space_Send_Result {
	view := cast(^Ws(u8))m.ws
	if view == nil || view._closed || view._conn == nil {
		return .Closed
	}
	c := view._conn
	ws_server.conn_drain_queued(c)
	if c.cleaned || c.state != .Open {
		return .Closed
	}
	limit := WS_SPACE_WAITING_DEFAULT_BYTES
	if m.space.route.max_waiting < 0 {
		limit = max(int)
	} else if c.bp_limit > 0 {
		limit = c.bp_limit
	}
	if ws_server.buffered_amount(c) > limit {
		return .Full
	}
	chosen := frame.plain
	if c.deflate_on && len(frame.compressed) > 0 {
		chosen = frame.compressed
	}
	result, err := ws_server.send_frame(c, chosen)
	if err != .None {
		return .Closed
	}
	switch result {
	case .Sent:
		return .Sent
	case .Dropped:
		return .Full
	case .Closed:
		return .Closed
	}
	return .Closed
}

// ws_space_end_conn starts the close handshake of one member on its own loop.
@(private)
ws_space_end_conn :: proc(m: ^Ws_Space_Member, code: u16, reason: string) {
	view := cast(^Ws(u8))m.ws
	if view != nil && view._conn != nil {
		_ = ws_server.end(view._conn, code, reason)
	}
}

// ws_space_part_walk_next returns the next member of a running delivery.
@(private)
ws_space_part_walk_next :: #force_inline proc(part: ^Ws_Space_Part) -> ^Ws_Space_Member {
	if part.walk_next == nil {
		return nil
	}
	m := part.walk_next
	part.walk_next = m.part_next
	return m
}

// ws_space_deliver_one sends one frame to the one named member.
@(private)
ws_space_deliver_one :: proc(m: ^Ws_Space_Member, frame: ^Ws_Frame_Data, before: u64, skippable: bool) {
	id := ws_space_member_id_load(m)
	if id == 0 || id >= before {
		return
	}
	if ws_space_try_send(m, frame) == .Full && !skippable && m.space.route.slow == .Close {
		ws_space_end_conn(m, 1013, "slow reader")
	}
}

// ws_space_rec_wants tells whether the member with id gets one Send_All record.
@(private)
ws_space_rec_wants :: #force_inline proc(rec: ^Ws_Space_Record, id: u64) -> bool {
	return id != 0 && id < rec.before && id != rec.except
}

// ws_space_deliver_chain sends the chained frames to m in one write; one frame goes out without a copy.
@(private)
ws_space_deliver_chain :: proc(m: ^Ws_Space_Member, buf: [dynamic]u64, head: i32, slow: Ws_Space_Slow) {
	view := cast(^Ws(u8))m.ws
	if view == nil || view._closed || view._conn == nil {
		return
	}
	c := view._conn // Freed only after the turn, unlike m, which a close can free at once.
	id := ws_space_member_id_load(m)
	corked := false
	sent := 0
	for off := head; off != 0; {
		rec, _ := ws_space_rec_at(buf, int(off - 1))
		off = rec.pend_next
		if !ws_space_rec_wants(rec, id) {
			continue
		}
		if sent == 0 && ws_space_chain_wants(buf, off, id) {
			corked = loop.cork(c.loop_ptr, c.sock) == .None
		}
		sent += 1
		result := ws_space_try_send(m, rec.frame)
		if result == .Full && rec.skippable {
			continue // A skippable message is missed, not retried and never closes the member.
		}
		if result == .Full && slow == .Close {
			ws_space_end_conn(m, 1013, "slow reader")
		}
		if result != .Sent {
			break
		}
	}
	if corked && !c.cleaned {
		_ = loop.uncork(c.loop_ptr, c.sock)
	}
}

// ws_space_chain_wants tells whether the member with id gets any record of the chain from off on.
@(private)
ws_space_chain_wants :: proc(buf: [dynamic]u64, off: i32, id: u64) -> bool {
	for next := off; next != 0; {
		rec, _ := ws_space_rec_at(buf, int(next - 1))
		if ws_space_rec_wants(rec, id) {
			return true
		}
		next = rec.pend_next
	}
	return false
}

// ws_space_deliver_group sends one chain of Send_All records to every member of its part.
@(private)
ws_space_deliver_group :: proc(part: ^Ws_Space_Part, buf: [dynamic]u64, head: i32) {
	slow := part.space.route.slow
	part.walk_next = part.head
	for m := ws_space_part_walk_next(part); m != nil; m = ws_space_part_walk_next(part) {
		ws_space_deliver_chain(m, buf, head, slow)
	}
}

// ws_space_end_part closes every member of a part joined before the cutoff, on its loop.
@(private)
ws_space_end_part :: proc(part: ^Ws_Space_Part, code: u16, reason: string, before: u64) {
	part.walk_next = part.head
	for m := ws_space_part_walk_next(part); m != nil; m = ws_space_part_walk_next(part) {
		id := ws_space_member_id_load(m)
		if id != 0 && id < before {
			ws_space_end_conn(m, code, reason)
		}
	}
}

// ws_space_close_member closes one member from the owner loop as a record behind every earlier
// record for its loop, or by a close job when even that fails.
@(private, require_results)
ws_space_close_member :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member, code: u16, reason: string) -> bool {
	if ws_space_member_flag(m, WS_SPACE_MEMBER_CONN_CLOSED) {
		return true
	}
	rec := Ws_Space_Record{kind = .Close_Member, code = code, space = sp, member = m}
	if ws_space_append_record(m.loop, rec, transmute([]u8)reason, true) {
		return true
	}
	handle := Ws_Handle(u8){_loop = m.loop, _slot = m.handle_slot, _generation = m.handle_gen}
	return ws_post_close(handle, code, reason)
}

// ws_space_close_part_told appends a Close_Part record for a refused part, once per join generation.
@(private)
ws_space_close_part_told :: proc(sp: ^Ws_Space, part: ^Ws_Space_Part) {
	if part.close_before == sp.next_id {
		return
	}
	part.close_before = sp.next_id
	reason := "slow reader"
	rec := Ws_Space_Record{kind = .Close_Part, code = 1013, space = sp, part = part, before = sp.next_id}
	_ = ws_space_append_record(part.loop, rec, transmute([]u8)reason, true)
}

// ws_space_send_all_t shares data with every part; owner loop only, sp valid in a callback.
@(private)
ws_space_send_all_t :: proc(sp: ^Ws_Space, kind: Ws_Kind, data: []u8, except_id: u64, skippable: bool) -> bool {
	if ws_current_loop != sp.owner || ws_space_ended_t(sp) {
		return false
	}
	frame, fok := ws_frame_data_new(sp.route.state, sp.allocator, kind, data)
	if !fok {
		return false
	}
	defer ws_frame_release(frame)
	before := sp.next_id
	accepted := false
	refused := false
	for part in sp.parts {
		rec := Ws_Space_Record{kind = .Send_All, space = sp, part = part, frame = frame, before = before, except = except_id, skippable = skippable}
		if ws_space_append_record(part.loop, rec, nil, false) {
			accepted = true
		} else if !skippable {
			refused = true
			if sp.route.slow == .Close {
				ws_space_close_part_told(sp, part)
			}
		}
	}
	return accepted && !refused
}

// ws_space_send_one_t shares data with the one named member; owner loop only.
@(private)
ws_space_send_one_t :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member, kind: Ws_Kind, data: []u8, skippable: bool) -> bool {
	if ws_current_loop != sp.owner || ws_space_ended_t(sp) {
		return false
	}
	frame, fok := ws_frame_data_new(sp.route.state, sp.allocator, kind, data)
	if !fok {
		return false
	}
	defer ws_frame_release(frame)
	before := sp.next_id
	rec := Ws_Space_Record{kind = .Send_One, space = sp, member = m, frame = frame, before = before, skippable = skippable}
	if ws_space_append_record(m.loop, rec, nil, false) {
		return true
	}
	if !skippable && sp.route.slow == .Close {
		_ = ws_space_close_member(sp, m, 1013, "slow reader")
	}
	return false
}

// Internal: shares one message with every member except the skipped id, through realtime.space_send_all.
// Thread: owner loop only. Use: realtime.space_send_all(sp, event, value, except_id, skippable)
ws_space_send_all_data :: proc(sp: ^Ws_Space, kind: Ws_Kind, data: []u8, except: u64, skippable := false) -> bool {
	return ws_space_send_all_t(sp, kind, data, except, skippable)
}

// Internal: shares one message with one member, through realtime.space_send.
// Thread: owner loop only. Use: realtime.space_send(sp, m, event, value, skippable)
ws_space_send_one_data :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member, kind: Ws_Kind, data: []u8, skippable := false) -> bool {
	if m.space != sp || ws_space_member_id_load(m) == 0 {
		return false
	}
	return ws_space_send_one_t(sp, m, kind, data, skippable)
}

// Internal: shares one message with the member itself, for realtime error frames.
// Thread: owner loop only.
ws_space_send_member_data :: proc(m: ^Ws_Space_Member, kind: Ws_Kind, data: []u8) -> bool {
	if m.space == nil {
		return false
	}
	return ws_space_send_one_data(m.space, m, kind, data)
}

// Internal: closes one member behind every earlier record for its loop, through realtime.space_kick.
// Thread: owner loop only. Use: realtime.space_kick(sp, m, code, reason)
ws_space_kick_member :: proc(sp: ^Ws_Space, m: ^Ws_Space_Member, code: u16, reason: string) -> bool {
	if ws_current_loop != sp.owner || m.space != sp || ws_space_ended_t(sp) {
		return false
	}
	ws_space_member_mark(m, WS_SPACE_MEMBER_KICK)
	return ws_space_close_member(sp, m, code, reason)
}

// Internal: ends a space after the running callback, through realtime.space_end.
// Thread: owner loop only. Use: realtime.space_end(sp)
ws_space_end_space :: proc(sp: ^Ws_Space) -> bool {
	if ws_current_loop != sp.owner || ws_space_ended_t(sp) {
		return false
	}
	sp.end_pending = true
	ws_space_drain(sp)
	return true
}
