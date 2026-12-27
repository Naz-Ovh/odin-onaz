package ono

import "core:sync"
import "onaz:net/http/server"

// LIVE_END_GRACE_SECONDS is how long live_end waits for a slow client to take the rest.
@(private)
LIVE_END_GRACE_SECONDS :: 30

// Live_Slot is the state of one open stream. It is what a quiet stream costs in this package.
@(private)
Live_Slot :: struct {
	ll:         ^Live_Loop,
	handle:     server.Response_Handle,
	generation: u64,
	index:      u32,
	chunked:    bool,
	ending:     bool, // The loop is ending the stream; nothing new is taken.
	closing:    bool, // Other threads may add nothing more. Guarded by ll.mu.
	when_full:  Live_When_Full,
	max_wait:   int,
	held:       int, // Atomic: bytes that wait for the client. The loop writes it, senders read it.
	posted:     int, // Bytes in the loop queue for this stream. Guarded by ll.mu.
	queue:      ^Live_Queue, // Nil while nothing waits.
	join:       Live_Join, // The first channel of the stream.
	more_joins: ^[dynamic]Live_Join, // The other channels.
	beat_next:  ^Live_Slot,
	beat_link:  ^^Live_Slot, // The pointer that points here, or nil when not in the wheel.
	due:        u32,
	end_at:     u32,
	last_sent:  u32,
	heartbeat:  u32,
	on_close:   proc(live: Live_Id, data: rawptr),
	data:       rawptr,
}

// live_hooks are the calls of the engine for every live stream. Their data is the slot.
@(private)
live_hooks := server.Live_Hooks{
	writable = proc(data: rawptr) {
		slot := cast(^Live_Slot)data
		ll := slot.ll
		was := ll.busy
		ll.busy = true
		live_flush(ll, slot)
		ll.busy = was
		if !was {
			live_post_rest(ll)
		}
	},
	closed = proc(data: rawptr) {
		slot := cast(^Live_Slot)data
		ll := slot.ll
		was := ll.busy
		ll.busy = true
		live_release(ll, slot)
		ll.busy = was
		if !was {
			live_post_rest(ll)
		}
	},
}

// live_slot_open makes the slot of a new stream and opens the answer in the engine. Loop thread.
@(private, require_results)
live_slot_open :: proc(ll: ^Live_Loop, h: server.Response_Handle, opts: Live_Options, event_stream: bool) -> (Live_Id, bool) {
	slot, err := new(Live_Slot, ll.allocator)
	if err != nil {
		return {}, false
	}
	slot.ll = ll
	slot.handle = h
	slot.when_full = opts.when_full
	slot.max_wait = opts.max_waiting_bytes if opts.max_waiting_bytes > 0 else DEFAULT_LIVE_MAX_WAITING
	slot.on_close, slot.data = opts.on_close, opts.data
	if event_stream && opts.heartbeat_seconds >= 0 {
		seconds := opts.heartbeat_seconds if opts.heartbeat_seconds > 0 else DEFAULT_LIVE_HEARTBEAT_SECONDS
		slot.heartbeat = u32(min(seconds, LIVE_MAX_SECONDS))
	}
	if !live_slot_register(ll, slot) {
		free(slot, ll.allocator)
		return {}, false
	}
	chunked, opened := server.response_live_open(h, &live_hooks, slot)
	if !opened {
		live_slot_remove(ll, slot)
		return {}, false
	}
	slot.chunked = chunked
	live_beat_open(ll, slot, opts.max_seconds)
	return Live_Id{loop = ll, slot = slot.index, generation = slot.generation}, true
}

// live_slot_register gives the slot its index and generation.
@(private, require_results)
live_slot_register :: proc(ll: ^Live_Loop, slot: ^Live_Slot) -> bool {
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	ll.next_generation += 1
	slot.generation = ll.next_generation
	if len(ll.holes) > 0 {
		slot.index = pop(&ll.holes)
		ll.slots[slot.index] = slot
	} else {
		slot.index = u32(len(ll.slots))
		if _, err := append(&ll.slots, slot); err != nil {
			return false
		}
	}
	ll.open += 1
	return true
}

// live_slot_remove takes the slot out of the list and frees it. A loop without streams keeps no list.
@(private)
live_slot_remove :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	sync.mutex_lock(&ll.mu)
	ll.slots[slot.index] = nil
	ll.open -= 1
	lost := false
	if ll.open > 0 {
		_, err := append(&ll.holes, slot.index)
		lost = err != nil // The index stays empty; it costs one pointer.
	}
	if ll.open == 0 && !lost {
		delete(ll.slots)
		delete(ll.holes)
		ll.slots = make([dynamic]^Live_Slot, 0, 0, ll.allocator)
		ll.holes = make([dynamic]u32, 0, 0, ll.allocator)
	}
	sync.mutex_unlock(&ll.mu)
	free(slot, ll.allocator)
}

// live_find returns the slot that id names, or nil. Loop thread, or with ll.mu held.
@(private)
live_find :: #force_inline proc(ll: ^Live_Loop, id: Live_Id) -> ^Live_Slot {
	if int(id.slot) >= len(ll.slots) {
		return nil
	}
	slot := ll.slots[id.slot]
	if slot == nil || slot.generation != id.generation {
		return nil
	}
	return slot
}

// live_find_open_locked returns the slot that may still be written to. ll.mu is held.
@(private)
live_find_open_locked :: proc(ll: ^Live_Loop, id: Live_Id) -> ^Live_Slot {
	if !ll.active {
		return nil
	}
	slot := live_find(ll, id)
	if slot == nil || slot.closing {
		return nil
	}
	return slot
}

// live_alive tells from any thread if the stream is still open.
@(private)
live_alive :: proc(ll: ^Live_Loop, id: Live_Id) -> bool {
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	return live_find_open_locked(ll, id) != nil
}

// live_forget ends all bookkeeping of a stream and returns what its on_close needs.
@(private)
live_forget :: proc(ll: ^Live_Loop, slot: ^Live_Slot) -> (on_close: proc(live: Live_Id, data: rawptr), id: Live_Id, data: rawptr) {
	on_close, data = slot.on_close, slot.data
	id = Live_Id{loop = ll, slot = slot.index, generation = slot.generation}
	live_beat_unlink(ll, slot)
	channel_leave_all(slot)
	live_queue_free(slot)
	live_slot_remove(ll, slot)
	return
}

// live_release forgets a stream whose connection is detached or gone, then runs on_close.
@(private)
live_release :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	on_close, id, data := live_forget(ll, slot)
	if on_close != nil {
		on_close(id, data)
	}
}

// live_drop closes the connection of a stream at once. ll.busy is set.
@(private)
live_drop :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	server.response_live_close(slot.handle)
	live_release(ll, slot)
}

// live_detach_release forgets a stream and leaves its connection to the server.
@(private)
live_detach_release :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	server.response_live_detach(slot.handle)
	live_release(ll, slot)
}

// live_finish ends the body of the answer, after tail. The stream is forgotten first, because the
// end of the answer may run the next request of the connection.
@(private)
live_finish :: proc(ll: ^Live_Loop, slot: ^Live_Slot, close_conn: bool, tail: ^Live_Entry) {
	h := slot.handle
	rest: []u8
	msg: ^Live_Msg
	if tail != nil {
		rest, msg = tail.rest, tail.msg
		live_msg_retain(msg)
	}
	on_close, id, data := live_forget(ll, slot)
	// A connection that cannot take the end is closed by the engine.
	_ = server.response_live_end(h, rest, close_conn)
	if msg != nil {
		live_msg_release(msg)
	}
	if on_close != nil {
		on_close(id, data)
	}
}

// live_begin_end ends the stream once what waits has left.
@(private)
live_begin_end :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	if slot.ending {
		return
	}
	slot.ending = true
	sync.mutex_lock(&ll.mu)
	slot.closing = true
	sync.mutex_unlock(&ll.mu)
	if slot.queue == nil {
		live_finish(ll, slot, false, nil)
		return
	}
	live_beat_unlink(ll, slot)
	live_beat_link(ll, slot, ll.tick + LIVE_END_GRACE_SECONDS)
}

// live_force_end ends the stream now for shutdown: whole events that have not started are dropped.
@(private)
live_force_end :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	tail: ^Live_Entry
	if q := slot.queue; q != nil && q.head < len(q.entries) && q.entries[q.head].started {
		tail = &q.entries[q.head]
	}
	live_finish(ll, slot, true, tail)
}
