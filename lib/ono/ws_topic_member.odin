package ono

import "core:strings"
import "core:sync"
import ws_server "onaz:net/ws/server"

// ws_topic_member_slow_pos returns the place of a member in its loop slow list, or -1.
@(private)
ws_topic_member_slow_pos :: #force_inline proc(member: ^Ws_Topic_Member) -> int {
	if member == nil {
		return -1
	}
	v := int(member.slow_word & WS_TOPIC_SLOW_POS_MASK)
	if v == 0 {
		return -1
	}
	return v - 1
}

// ws_topic_member_set_slow_pos stores a slow list place plus one, keeping the flag bits.
@(private)
ws_topic_member_set_slow_pos :: #force_inline proc(member: ^Ws_Topic_Member, pos_plus_one: u32) {
	member.slow_word = (member.slow_word & ~WS_TOPIC_SLOW_POS_MASK) | (pos_plus_one & WS_TOPIC_SLOW_POS_MASK)
}

// ws_topic_member_is_dead tells whether a member was unlinked and waits for the turn-end free.
@(private)
ws_topic_member_is_dead :: #force_inline proc(member: ^Ws_Topic_Member) -> bool {
	return member != nil && member.slow_word & WS_TOPIC_MEMBER_DEAD != 0
}

// ws_topic_member_mark_slow puts a member in the slow list of its loop. Loop thread only.
@(private)
ws_topic_member_mark_slow :: proc(member: ^Ws_Topic_Member) {
	if member == nil || ws_topic_member_is_dead(member) {
		return
	}
	if ws_topic_member_slow_pos(member) >= 0 {
		return
	}
	loop_ptr := member.part.loop
	if _, aerr := append(&loop_ptr.topic_slow, member); aerr != nil {
		member.part.slow_unmarked = true
		return
	}
	member.part.slow_n += 1
	ws_topic_member_set_slow_pos(member, u32(len(loop_ptr.topic_slow)))
}

// ws_topic_member_unmark_slow swaps a member out of the slow list of its loop. Loop thread only.
@(private)
ws_topic_member_unmark_slow :: proc(member: ^Ws_Topic_Member) {
	if member == nil {
		return
	}
	pos := ws_topic_member_slow_pos(member)
	if pos < 0 {
		return
	}
	ws_topic_member_set_slow_pos(member, 0)
	loop_ptr := member.part.loop
	if pos >= len(loop_ptr.topic_slow) || loop_ptr.topic_slow[pos] != member {
		return
	}
	last := loop_ptr.topic_slow[len(loop_ptr.topic_slow) - 1]
	loop_ptr.topic_slow[pos] = last
	if last != member {
		ws_topic_member_set_slow_pos(last, u32(pos + 1))
	}
	loop_ptr.topic_slow[len(loop_ptr.topic_slow) - 1] = nil
	resize(&loop_ptr.topic_slow, len(loop_ptr.topic_slow) - 1)
	if member.part.slow_n > 0 {
		member.part.slow_n -= 1
	}
}

// ws_topic_member_box returns the pending box of a member, making it on first use. Loop thread only.
@(private)
ws_topic_member_box :: proc(member: ^Ws_Topic_Member) -> ^Ws_Topic_Pending_Box {
	if member == nil || member.part == nil {
		return nil
	}
	if member.pending != nil {
		return member.pending
	}
	info := member.part.info
	box, berr := new(Ws_Topic_Pending_Box, info.allocator)
	if berr != nil || box == nil {
		return nil
	}
	box^ = Ws_Topic_Pending_Box{entries = make([dynamic]Ws_Topic_Pending, 0, 0, info.allocator)}
	member.pending = box
	return box
}

// ws_topic_member_pending_count returns how many messages a member keeps waiting.
@(private)
ws_topic_member_pending_count :: #force_inline proc(member: ^Ws_Topic_Member) -> int {
	if member == nil || member.pending == nil {
		return 0
	}
	return len(member.pending.entries)
}

// ws_topic_member_missed_count returns how many dropped messages a member has not reported yet.
@(private)
ws_topic_member_missed_count :: #force_inline proc(member: ^Ws_Topic_Member) -> u32 {
	if member == nil || member.pending == nil {
		return 0
	}
	return member.pending.missed_count
}

// ws_topic_member_has_slow_state tells whether a member keeps anything waiting or closes next flush.
@(private)
ws_topic_member_has_slow_state :: proc(member: ^Ws_Topic_Member) -> bool {
	if member == nil {
		return false
	}
	if member.slow_word & WS_TOPIC_MEMBER_CLOSE != 0 {
		return true
	}
	return ws_topic_member_slow_pos(member) >= 0 || ws_topic_member_missed_count(member) > 0 ||
		ws_topic_member_pending_count(member) > 0
}

// ws_topic_record_missed adds dropped messages to one member, replacing the count when asked. Loop thread only.
@(private)
ws_topic_record_missed :: proc(member: ^Ws_Topic_Member, last_seq: u64, count: u32, replace: bool) {
	if member == nil || ws_topic_member_is_dead(member) || count == 0 {
		return
	}
	box := ws_topic_member_box(member)
	if box == nil {
		return
	}
	if replace {
		box.missed_count = count
	} else {
		total := u64(box.missed_count) + u64(count)
		if total > u64(max(u32)) {
			total = u64(max(u32))
		}
		box.missed_count = u32(total)
	}
	box.missed_last = last_seq
	ws_topic_member_mark_slow(member)
}

// ws_topic_pending_insert keeps one undelivered message for one member under the topic rule. Loop thread only.
@(private)
ws_topic_pending_insert :: proc(member: ^Ws_Topic_Member, key: string, frame: ^Ws_Frame_Data, seq: u64) {
	if member == nil || frame == nil || ws_topic_member_is_dead(member) {
		return
	}
	info := member.part.info
	rule := info.pattern.rule
	if rule.slow == .Close {
		return
	}
	if rule.slow == .Drop {
		ws_topic_record_missed(member, seq, 1, false)
		return
	}
	box := ws_topic_member_box(member)
	if box == nil {
		ws_topic_record_missed(member, seq, 1, false)
		return
	}
	for &pending in box.entries {
		if pending.key == key {
			if seq > pending.seq {
				ws_frame_release(pending.frame)
				ws_frame_acquire(frame)
				pending.frame = frame
				pending.seq = seq
				ws_topic_member_mark_slow(member)
			}
			return
		}
	}
	if len(box.entries) >= WS_TOPIC_PENDING_MAX_KEYS {
		oldest := 0
		for pending, i in box.entries {
			if pending.seq < box.entries[oldest].seq {
				oldest = i
			}
		}
		evicted := box.entries[oldest]
		ws_frame_release(evicted.frame)
		if len(evicted.key) > 0 {
			delete(evicted.key, info.allocator)
		}
		ws_topic_record_missed(member, evicted.seq, 1, false)
		last := box.entries[len(box.entries) - 1]
		box.entries[oldest] = last
		resize(&box.entries, len(box.entries) - 1)
	}
	key_copy := ""
	if len(key) > 0 {
		cloned, kerr := strings.clone(key, info.allocator)
		if kerr != nil {
			ws_topic_record_missed(member, seq, 1, false)
			return
		}
		key_copy = cloned
	}
	ws_frame_acquire(frame)
	ws_topic_member_mark_slow(member)
	if _, aerr := append(&box.entries, Ws_Topic_Pending{key = key_copy, frame = frame, seq = seq}); aerr != nil {
		ws_frame_release(frame)
		if len(key_copy) > 0 {
			delete(key_copy, info.allocator)
		}
		ws_topic_record_missed(member, seq, 1, false)
	}
}

// ws_topic_member_close_mark flags a member for the Close rule at the next flush. Loop thread only.
@(private)
ws_topic_member_close_mark :: proc(member: ^Ws_Topic_Member) {
	if member == nil || ws_topic_member_is_dead(member) {
		return
	}
	member.slow_word |= WS_TOPIC_MEMBER_CLOSE
	ws_topic_member_mark_slow(member)
}

// ws_topic_member_free_pending releases the slow state a member holds.
@(private)
ws_topic_member_free_pending :: proc(member: ^Ws_Topic_Member) {
	if member == nil || member.pending == nil {
		return
	}
	info := member.part.info
	for pending in member.pending.entries {
		if pending.frame != nil {
			ws_frame_release(pending.frame)
		}
		if len(pending.key) > 0 {
			delete(pending.key, info.allocator)
		}
	}
	delete(member.pending.entries)
	free(member.pending, info.allocator)
	member.pending = nil
}

// ws_topic_member_find_in_conn returns the membership of a connection for one part, or nil.
@(private)
ws_topic_member_find_in_conn :: proc(head: ^Ws_Topic_Member, part: ^Ws_Topic_Part) -> ^Ws_Topic_Member {
	for member := head; member != nil; member = member.next {
		if member.part == part {
			return member
		}
	}
	return nil
}

// ws_topic_member_find_info returns the membership of a connection for one topic, or nil.
@(private)
ws_topic_member_find_info :: proc(head: ^Ws_Topic_Member, info: ^Ws_Topic_Info) -> ^Ws_Topic_Member {
	for member := head; member != nil; member = member.next {
		if member.part != nil && member.part.info == info {
			return member
		}
	}
	return nil
}

// ws_topic_member_ws_view returns the connection state view behind a member connection.
@(private)
ws_topic_member_ws_view :: proc(member: ^Ws_Topic_Member) -> ^Ws(u8) {
	if member == nil || member.conn == nil || member.conn.user_data == nil {
		return nil
	}
	return cast(^Ws(u8))member.conn.user_data
}

// ws_topic_member_remove unlinks one membership everywhere and defers its record to the turn end. Loop thread only.
@(private)
ws_topic_member_remove :: proc(member: ^Ws_Topic_Member, ws_view: ^Ws(u8), unsubscribe: bool) -> bool {
	if member == nil || member.part == nil || ws_topic_member_is_dead(member) {
		return false
	}
	if ws_view == nil {
		return false
	}
	info := member.part.info
	part := member.part
	loop_ptr := part.loop
	if unsubscribe && member.conn != nil {
		_ = ws_server.unsubscribe(member.conn, info.name)
	}
	ws_topic_member_unmark_slow(member)
	link := &ws_view._topic_head
	for link^ != nil {
		if link^ == member {
			link^ = member.next
			break
		}
		link = &link^.next
	}
	member.slow_word |= WS_TOPIC_MEMBER_DEAD
	ws_topic_member_free_pending(member)
	if member.counted_sub {
		member.counted_sub = false
		if part.members_n > 0 {
			part.members_n -= 1
		}
	}
	// Presence removal runs before the member count drops, so the membership keeps info alive.
	ws_presence_member_removed(member, loop_ptr)
	sync.mutex_lock(&info.mutex)
	if info.members > 0 {
		info.members -= 1
	}
	ws_topic_touch_empty_locked(info)
	sync.mutex_unlock(&info.mutex)
	member.next = loop_ptr.topic_dead_head
	loop_ptr.topic_dead_head = member
	return true
}
