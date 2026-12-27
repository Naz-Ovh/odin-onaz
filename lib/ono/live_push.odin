package ono

import "core:sync"
import "onaz:net/http/server"
import "onaz:net/loop"
import "onaz:net/sse"

// Live_Entry is a piece that waits for a slow client. rest is the part of msg still to send.
@(private)
Live_Entry :: struct {
	msg:     ^Live_Msg,
	rest:    []u8,
	replay:  bool, // From the history: it does not count against max_waiting_bytes.
	started: bool, // A part has gone out, so the rest must follow.
}

// Live_Queue is what waits for one slow client. It exists only while something waits.
@(private)
Live_Queue :: struct {
	entries:      [dynamic]Live_Entry,
	head:         int,
	live_bytes:   int,
	replay_bytes: int,
}

// live_room is what the queue of the engine may hold after the next piece, or -1 for no limit.
@(private)
live_room :: #force_inline proc(slot: ^Live_Slot, replay: bool) -> int {
	return -1 if replay else slot.max_wait
}

// live_push hands one framed piece to a stream. msg owns wire, or is nil when wire is on the
// stack. Loop thread with ll.busy set; the slot may be gone when it returns.
@(private)
live_push :: proc(ll: ^Live_Loop, slot: ^Live_Slot, wire: []u8, msg: ^Live_Msg, replay: bool) -> Live_Result {
	if slot.ending {
		return .Closed
	}
	if !replay && len(wire) > slot.max_wait {
		return .Full // Such a piece can never fit; it says nothing about the client.
	}
	slot.last_sent = ll.tick
	rest := wire
	started := false
	if q := slot.queue; q == nil {
		id := Live_Id{slot = slot.index, generation = slot.generation}
		accepted, unsent, state := server.response_live_send(slot.handle, wire, live_room(slot, replay))
		if live_find(ll, id) != slot {
			return .Closed // The write failed and the connection is gone.
		}
		switch state {
		case .Closed:
			live_drop(ll, slot)
			return .Closed
		case .Full:
			live_held_set(slot, unsent)
			return live_refuse(ll, slot)
		case .Ok:
		}
		rest = wire[accepted:]
		started = accepted > 0
		if len(rest) == 0 {
			live_held_set(slot, unsent)
			return .Sent
		}
	} else if !replay {
		waiting := q.live_bytes
		if q.replay_bytes == 0 {
			queued, _ := server.response_live_queued(slot.handle)
			waiting += queued
		}
		if waiting > slot.max_wait - len(wire) {
			return live_refuse(ll, slot)
		}
	}
	kept: bool
	if msg != nil {
		live_msg_retain(msg)
		kept = live_enqueue(ll, slot, Live_Entry{msg = msg, rest = rest, replay = replay, started = started})
	} else if copied := live_msg_raw(rest, ll.allocator); copied != nil {
		kept = live_enqueue(ll, slot, Live_Entry{msg = copied, rest = copied.raw, replay = replay, started = started})
	}
	if !kept {
		live_drop(ll, slot) // Without memory the order cannot be kept.
		return .Closed
	}
	live_held_update(slot)
	return .Sent
}

// live_refuse applies when_full.
@(private)
live_refuse :: proc(ll: ^Live_Loop, slot: ^Live_Slot) -> Live_Result {
	switch slot.when_full {
	case .Refuse:
		return .Full
	case .Close:
		live_drop(ll, slot)
		return .Closed
	}
	return .Full
}

// live_enqueue keeps an entry for later. It takes over the reference of the entry, also when it fails.
@(private, require_results)
live_enqueue :: proc(ll: ^Live_Loop, slot: ^Live_Slot, entry: Live_Entry) -> bool {
	q := slot.queue
	if q == nil {
		new_q, err := new(Live_Queue, ll.allocator)
		if err != nil {
			live_msg_release(entry.msg)
			return false
		}
		new_q.entries = make([dynamic]Live_Entry, 0, 0, ll.allocator)
		slot.queue, q = new_q, new_q
	}
	if _, err := append(&q.entries, entry); err != nil {
		live_msg_release(entry.msg)
		return false
	}
	if entry.replay {
		q.replay_bytes += len(entry.rest)
	} else {
		q.live_bytes += len(entry.rest)
	}
	return true
}

// live_queue_free drops everything that waits.
@(private)
live_queue_free :: proc(slot: ^Live_Slot) {
	q := slot.queue
	if q == nil {
		return
	}
	for e in q.entries[q.head:] {
		live_msg_release(e.msg)
	}
	delete(q.entries)
	free(q, slot.ll.allocator)
	slot.queue = nil
}

// live_held_set stores what other threads see as waiting.
@(private)
live_held_set :: #force_inline proc(slot: ^Live_Slot, held: int) {
	// Only the loop writes it. Senders only compare it with a limit: no other memory depends
	// on its order, so relaxed is enough.
	// Relaxed is enough for a read of the own value.
	if sync.atomic_load_explicit(&slot.held, .Relaxed) != held {
		sync.atomic_store_explicit(&slot.held, held, .Relaxed)
	}
}

// live_held_update counts the queue and the engine again.
@(private)
live_held_update :: proc(slot: ^Live_Slot) {
	_, unsent := server.response_live_queued(slot.handle)
	if q := slot.queue; q != nil {
		unsent = q.live_bytes + (unsent if q.replay_bytes == 0 else 0)
	}
	live_held_set(slot, unsent)
}

// live_flush sends what waits, now that the client has taken bytes. ll.busy is set.
@(private)
live_flush :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	q := slot.queue
	if q == nil {
		live_held_update(slot)
		return
	}
	id := Live_Id{slot = slot.index, generation = slot.generation}
	sock := slot.handle.sock
	lp := ll.lp
	corked := len(q.entries) - q.head > 1 && loop.cork(lp, sock) == .None
	lost := false
	for q.head < len(q.entries) {
		e := &q.entries[q.head]
		accepted, _, state := server.response_live_send(slot.handle, e.rest, -1)
		if live_find(ll, id) != slot {
			return // Closed by the write; the queue is freed and the cork is gone with the socket.
		}
		if state == .Closed {
			lost = true
			break
		}
		if e.replay {
			q.replay_bytes -= accepted
		} else {
			q.live_bytes -= accepted
		}
		e.rest = e.rest[accepted:]
		e.started = e.started || accepted > 0
		if len(e.rest) > 0 {
			break
		}
		live_msg_release(e.msg)
		q.head += 1
	}
	if corked {
		// A failed flush closes the connection, which releases the slot.
		if loop.uncork(lp, sock) != .None || live_find(ll, id) != slot {
			if live_find(ll, id) == slot {
				live_drop(ll, slot)
			}
			return
		}
	}
	if lost {
		live_drop(ll, slot)
		return
	}
	if q.head == len(q.entries) {
		live_queue_free(slot)
		if slot.ending {
			live_finish(ll, slot, false, nil)
			return
		}
	} else if q.head > len(q.entries) / 2 {
		remove_range(&q.entries, 0, q.head)
		q.head = 0
	}
	live_held_update(slot)
}

// live_direct finds the slot for a call on the loop thread that may run at once: nothing waits
// in the loop queue, so the order is kept.
@(private)
live_direct :: proc(ll: ^Live_Loop, id: Live_Id) -> (slot: ^Live_Slot, ready: bool) {
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	if len(ll.inbox) > 0 {
		return nil, false
	}
	return live_find_open_locked(ll, id), true
}

// live_write_now frames small data on the stack, so that a fast client costs no allocation.
@(private)
live_write_now :: proc(ll: ^Live_Loop, id: Live_Id, data: []u8) -> (res: Live_Result, done: bool) {
	slot := live_direct(ll, id) or_return
	if slot == nil {
		return .Closed, true
	}
	ll.busy = true
	if len(data) <= LIVE_STACK_BYTES {
		buf: [LIVE_FRAME_PREFIX + LIVE_STACK_BYTES + 2]u8 = ---
		copy(buf[LIVE_FRAME_PREFIX:], data)
		framed, raw := live_frame(buf[:], len(data))
		// Without a message live_push copies what it keeps, so the stack buffer may be passed.
		res = live_push(ll, slot, transmute([]u8)string(framed if slot.chunked else raw), nil, false)
	} else if msg := live_msg_bytes(data, ll.allocator); msg != nil {
		res = live_push(ll, slot, live_wire(msg, slot.chunked), msg, false)
		live_msg_release(msg)
	} else {
		res = .Full
	}
	ll.busy = false
	live_post_rest(ll)
	return res, true
}

// live_event_now is live_write_now for an event.
@(private)
live_event_now :: proc(ll: ^Live_Loop, id: Live_Id, ev: sse.Event) -> (res: Live_Result, done: bool) {
	slot := live_direct(ll, id) or_return
	if slot == nil {
		return .Closed, true
	}
	ll.busy = true
	res = .Full // For an event that the encoder refuses.
	if live_event_bound(ev) <= LIVE_STACK_BYTES {
		buf: [LIVE_FRAME_PREFIX + LIVE_STACK_BYTES + 2]u8 = ---
		if n, encoded := live_encode(buf[LIVE_FRAME_PREFIX:][:LIVE_STACK_BYTES], ev); encoded {
			framed, raw := live_frame(buf[:], n)
			res = live_push(ll, slot, transmute([]u8)string(framed if slot.chunked else raw), nil, false)
		}
	} else if msg := live_msg_event(ev, ll.allocator); msg != nil {
		res = live_push(ll, slot, live_wire(msg, slot.chunked), msg, false)
		live_msg_release(msg)
	}
	ll.busy = false
	live_post_rest(ll)
	return res, true
}

// live_post_msg hands msg to the loop of the stream.
@(private)
live_post_msg :: proc(ll: ^Live_Loop, id: Live_Id, msg: ^Live_Msg) -> Live_Result {
	res := Live_Result.Sent
	sync.mutex_lock(&ll.mu)
	slot := live_find_open_locked(ll, id)
	if slot == nil {
		res = .Closed
	} else {
		n := len(live_wire(msg, slot.chunked))
		// Relaxed: a count to compare with a limit, nothing else is read through it.
		waiting := sync.atomic_load_explicit(&slot.held, .Relaxed) + slot.posted
		if n > slot.max_wait {
			res = .Full
		} else if waiting > slot.max_wait - n {
			res = .Full
			if slot.when_full == .Close &&
			   live_append_locked(ll, Live_Item{kind = .Drop, slot = id.slot, generation = id.generation}) {
				slot.closing = true
				res = .Closed
			}
		} else if ll.inbox_bytes > LIVE_LOOP_QUEUE_BYTES - n {
			res = .Full
		} else if live_append_locked(ll, Live_Item{kind = .Write, slot = id.slot, generation = id.generation, msg = msg}) {
			live_msg_retain(msg)
			slot.posted += n
			ll.inbox_bytes += n
		} else {
			res = .Full
		}
	}
	sync.mutex_unlock(&ll.mu)
	live_run_own(ll)
	return res
}
