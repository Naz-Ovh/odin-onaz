// Driver callbacks, the reply entry pool, and reply classification.
package redis_store

import redis "onaz:db/redis"
import "onaz:net/loop"

// on_connect marks a slot ready and asks for a flush on the next turn.
@(private)
on_connect :: proc(c: ^redis.Async_Conn, user_data: rawptr) {
	slot := cast(^Slot)user_data
	if slot == nil || slot.client == nil || slot.client.destroying {
		return
	}
	if slot.state != .Connecting {
		return
	}
	loop.timer_stop(slot.client.home, &slot.timer)
	slot.state = .Ready
	slot.has_retry = false
	schedule_kick(slot.client)
}

// on_reply matches one reply with the oldest sent command of its slot.
@(private)
on_reply :: proc(c: ^redis.Async_Conn, reply: redis.Owned_Reply, user_data: rawptr) {
	slot := cast(^Slot)user_data
	owned := reply
	if slot == nil || slot.client == nil {
		redis.reply_destroy(&owned)
		return
	}
	client := slot.client
	if client.destroying {
		redis.reply_destroy(&owned)
		return
	}
	slot.fail_streak = 0
	if slot.inflight_head == -1 {
		redis.reply_destroy(&owned)
		redis.async_close(&slot.conn)
		if slot.state == .Ready || slot.state == .Connecting {
			redis.async_destroy(&slot.conn)
			slot.failed_handled = false
			slot_conn_gone(slot)
		}
		return
	}
	idx := slot.inflight_head
	cmd := slot.entries[idx].cmd
	next := slot.entries[idx].next
	slot.inflight_head = next
	if next == -1 {
		slot.inflight_tail = -1
	}
	if slot.inflight_count > 0 {
		slot.inflight_count -= 1
	}
	entry_free(slot, idx)
	maybe_shrink_entries(slot)
	if cmd == nil {
		redis.reply_destroy(&owned)
		return
	}
	if cmd.state != .Sent || cmd.entry_index != idx || cmd.client != client {
		redis.reply_destroy(&owned)
		return
	}
	cmd_stop_timer(cmd)
	cmd_release_count(client, cmd)
	if reply_is_bad(owned.reply) {
		redis.reply_destroy(&owned)
		zero: redis.Owned_Reply
		cmd_finish(cmd, .Bad_Reply, &zero)
		return
	}
	done_ok := cmd.done != nil
	cmd_finish(cmd, .Ok, &owned)
	if !done_ok {
		redis.reply_destroy(&owned)
	}
}

// on_error records one lost connection through the shared failure path.
@(private)
on_error :: proc(c: ^redis.Async_Conn, err: redis.Error, user_data: rawptr) {
	slot := cast(^Slot)user_data
	if slot != nil {
		slot_conn_gone(slot)
	}
}

// on_close records one lost connection through the shared failure path.
@(private)
on_close :: proc(c: ^redis.Async_Conn, user_data: rawptr) {
	slot := cast(^Slot)user_data
	if slot != nil {
		slot_conn_gone(slot)
	}
}

// reply_is_bad tells whether a reply root is a server error or a push.
@(private)
reply_is_bad :: proc(r: redis.Reply) -> bool {
	node, ok := redis.reply_root(r)
	if !ok {
		return true
	}
	switch node.kind {
	case .Simple_Error, .Bulk_Error, .Push:
		return true
	case .Nil, .Simple_String, .Integer, .Bulk_String, .Verbatim_String, .Boolean,
	     .Double, .Big_Number, .Array, .Map, .Set, .Attribute:
		return false
	}
	return true
}

// entries_reserve grows the entry pool so it can hold need entries.
@(private)
entries_reserve :: proc(slot: ^Slot, need: int) -> bool {
	if len(slot.entries) >= need {
		return true
	}
	new_cap := max(16, len(slot.entries) * 2)
	for new_cap < need {
		if new_cap > max(int) / 2 {
			return false
		}
		new_cap *= 2
	}
	nb, err := make([]Entry, new_cap, slot.client.allocator)
	if err != nil {
		return false
	}
	if slot.entries_len > 0 {
		copy(nb[:slot.entries_len], slot.entries[:slot.entries_len])
	}
	old := slot.entries
	slot.entries = nb
	if raw_data(old) != nil {
		delete(old, slot.client.allocator)
	}
	return true
}

// entry_alloc takes one entry from the pool without new heap use when the
// pool has already grown to fit the working set.
@(private)
entry_alloc :: proc(slot: ^Slot) -> (int, bool) {
	if slot.free_head != -1 {
		idx := slot.free_head
		slot.free_head = slot.entries[idx].next
		slot.entries[idx] = Entry{cmd = nil, prev = -1, next = -1, in_use = true}
		return idx, true
	}
	if slot.entries_len >= len(slot.entries) {
		if !entries_reserve(slot, slot.entries_len + 1) {
			return -1, false
		}
	}
	idx := slot.entries_len
	slot.entries_len += 1
	slot.entries[idx] = Entry{cmd = nil, prev = -1, next = -1, in_use = true}
	return idx, true
}

// entry_free returns one entry to the pool free list.
@(private)
entry_free :: proc(slot: ^Slot, idx: int) {
	if idx < 0 || idx >= slot.entries_len {
		return
	}
	slot.entries[idx] = Entry{cmd = nil, prev = 0, next = slot.free_head, in_use = false}
	slot.free_head = idx
}

// inflight_append puts an entry at the tail of the sent queue.
@(private)
inflight_append :: proc(slot: ^Slot, idx: int) {
	slot.entries[idx].prev = slot.inflight_tail
	slot.entries[idx].next = -1
	if slot.inflight_tail != -1 {
		slot.entries[slot.inflight_tail].next = idx
	} else {
		slot.inflight_head = idx
	}
	slot.inflight_tail = idx
	slot.inflight_count += 1
}

// maybe_shrink_entries drops a large empty entry pool.
@(private)
maybe_shrink_entries :: proc(slot: ^Slot) {
	if slot.inflight_count != 0 || len(slot.entries) <= 256 {
		return
	}
	nb, err := make([]Entry, 64, slot.client.allocator)
	if err != nil {
		return
	}
	old := slot.entries
	slot.entries = nb
	slot.entries_len = 0
	slot.free_head = -1
	if raw_data(old) != nil {
		delete(old, slot.client.allocator)
	}
}

