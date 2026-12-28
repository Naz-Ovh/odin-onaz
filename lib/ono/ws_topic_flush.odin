package ono

import "core:sync"
import ws_server "onaz:net/ws/server"

// ws_topics_flush_needed tells whether slow members or refused publications wait on this loop. The
// Acquire load pairs with the Release store of the thread that queued a refused part.
@(private)
ws_topics_flush_needed :: #force_inline proc(l: ^Ws_Loop) -> bool {
	return len(l.topic_slow) > 0 || sync.atomic_load_explicit(&l.topic_refused_dirty, .Acquire) != 0
}

// ws_topics_flush_loop retries the slow members of this loop after a loop turn. A socket can drain
// its loop queue without an on_drain, so the post hook is the retry point; an idle loop has no slow members.
@(private)
ws_topics_flush_loop :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	if sync.atomic_load_explicit(&l.topic_refused_dirty, .Acquire) != 0 {
		sync.atomic_store_explicit(&l.topic_refused_dirty, 0, .Release)
		sync.mutex_lock(&l.mutex)
		parts := l.topic_refused_parts
		l.topic_refused_parts = make([dynamic]^Ws_Topic_Part, 0, 0, l.allocator)
		for part in parts {
			part.refused_queued = false
		}
		sync.mutex_unlock(&l.mutex)
		for part in parts {
			ws_topic_apply_refused(part, max(u64))
			ws_topic_part_flight_drop(part)
		}
		delete(parts)
	}
	for i := 0; i < len(l.topic_slow); {
		member := l.topic_slow[i]
		if ws_topic_member_still_full(member) {
			i += 1
			continue
		}
		result := ws_topic_flush_member(member)
		if result == .Still_Full && !ws_topic_member_is_dead(member) {
			i += 1
			continue
		}
		if !ws_topic_member_is_dead(member) && ws_topic_member_slow_pos(member) >= 0 {
			i += 1
		}
	}
}

// ws_topic_member_still_full tells without a lock that a slow member cannot take a message yet.
@(private)
ws_topic_member_still_full :: #force_inline proc(member: ^Ws_Topic_Member) -> bool {
	if member == nil || member.conn == nil || member.slow_word & WS_TOPIC_MEMBER_CLOSE != 0 || ws_topic_member_is_dead(member) {
		return false
	}
	return ws_server.buffered_amount(member.conn) > ws_topic_waiting_limit(member.conn)
}

// ws_topics_before_send delivers what waits for a member of a ruled topic before a direct message is
// sent. The waiting messages were counted against the limit, so none of them may be dropped by a
// message that came later. It tells whether the connection is still open.
@(private)
ws_topics_before_send :: #force_inline proc(ws: ^Ws($S)) -> bool {
	if ws == nil || ws._topic_head == nil {
		return true
	}
	ws_server.conn_drain_queued(ws._conn)
	return !ws._closed && ws._conn != nil
}

// ws_topics_conn_closed removes every ruled membership of a closing connection.
@(private)
ws_topics_conn_closed :: proc(ws: ^Ws($S)) {
	if ws == nil {
		return
	}
	view := cast(^Ws(u8))rawptr(ws)
	for view._topic_head != nil {
		member := view._topic_head
		if !ws_topic_member_remove(member, view, false) {
			break
		}
	}
}

// ws_topics_drain flushes the slow state of a connection whose socket drained.
@(private)
ws_topics_drain :: proc(ws: ^Ws($S)) {
	if ws == nil || ws._conn == nil || ws._topic_head == nil {
		return
	}
	for member := ws._topic_head; member != nil; {
		next := member.next
		if ws_topic_member_has_slow_state(member) {
			_ = ws_topic_flush_member(member)
		}
		ws_presence_member_drain(member)
		member = next
	}
}

// ws_topic_flush_member sends the missed notice and kept newest messages of one member when it can read.
@(private)
ws_topic_flush_member :: proc(member: ^Ws_Topic_Member) -> Ws_Topic_Flush_Result {
	if member == nil || ws_topic_member_is_dead(member) {
		return .Gone
	}
	part := member.part
	info := part.info
	c := member.conn
	if c == nil {
		return .Gone
	}
	ws_topic_apply_refused(part, max(u64))
	if ws_topic_member_is_dead(member) {
		return .Gone
	}
	if member.slow_word & WS_TOPIC_MEMBER_CLOSE != 0 {
		member.slow_word &~= WS_TOPIC_MEMBER_CLOSE
		ws_topic_member_unmark_slow(member)
		_ = ws_server.end(c, 1013, "slow reader")
		return .Flushed
	}
	if ws_topic_member_missed_count(member) == 0 && ws_topic_member_pending_count(member) == 0 {
		ws_topic_member_unmark_slow(member)
		return .Flushed
	}
	if ws_server.buffered_amount(c) > ws_topic_waiting_limit(c) {
		return .Still_Full
	}
	missed_count := ws_topic_member_missed_count(member)
	missed_last: u64
	pending: [dynamic]Ws_Topic_Pending
	pending.allocator = info.allocator
	if member.pending != nil {
		missed_last = member.pending.missed_last
		member.pending.missed_last = 0
		member.pending.missed_count = 0
		pending = member.pending.entries
		member.pending.entries = make([dynamic]Ws_Topic_Pending, 0, 0, info.allocator)
	}
	if missed_count > 0 {
		sent := ws_topic_send_control(info.state, info.name, missed_last, false, u64(missed_count), c)
		if ws_topic_member_is_dead(member) {
			ws_topic_pending_release_all(info, pending)
			return .Gone
		}
		if sent == .Closed {
			ws_topic_pending_release_all(info, pending)
			ws_topic_member_remove(member, ws_topic_member_ws_view(member), false)
			return .Gone
		}
		if sent == .Full {
			ws_topic_record_missed(member, missed_last, missed_count, true)
			ws_topic_restore_pending(member, pending[:], 0)
			ws_topic_pending_release_all(info, pending)
			return .Still_Full
		}
	}
	for i in 1 ..< len(pending) {
		for j := i; j > 0 && pending[j].seq < pending[j - 1].seq; j -= 1 {
			pending[j], pending[j - 1] = pending[j - 1], pending[j]
		}
	}
	for i in 0 ..< len(pending) {
		sent := ws_topic_try_send(c, pending[i].frame)
		if ws_topic_member_is_dead(member) {
			ws_topic_pending_release_all(info, pending)
			return .Gone
		}
		if sent == .Sent {
			continue
		}
		if sent == .Closed {
			ws_topic_pending_release_all(info, pending)
			ws_topic_member_remove(member, ws_topic_member_ws_view(member), false)
			return .Gone
		}
		ws_topic_restore_pending(member, pending[:], i)
		ws_topic_pending_release_all(info, pending)
		return .Still_Full
	}
	ws_topic_pending_release_all(info, pending)
	if ws_topic_member_is_dead(member) {
		return .Gone
	}
	ws_topic_member_unmark_slow(member)
	return .Flushed
}
