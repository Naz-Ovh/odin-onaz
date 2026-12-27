package ono

import "core:sync"
import "onaz:net/loop"

// The wheel: one timer per loop, one tick a second. A stream sits in the slot of the second in
// which it has something to do, so heartbeats are spread and a quiet second costs almost nothing.

// LIVE_WHEEL is the number of slots. A later second waits more than one turn in its slot.
@(private)
LIVE_WHEEL :: 64

// LIVE_MAX_SECONDS keeps the tick arithmetic far from overflow.
@(private)
LIVE_MAX_SECONDS :: 1 << 28

// live_comment is the heartbeat, a comment line, as an HTTP chunk and alone.
@(private)
live_comment := "3\r\n:\n\n\r\n"

// live_beat_open sets the first beat and the end of a new stream. The first beats of streams that
// open together are spread over the interval.
@(private)
live_beat_open :: proc(ll: ^Live_Loop, slot: ^Live_Slot, max_seconds: int) {
	slot.last_sent = ll.tick
	due: u32
	if max_seconds > 0 {
		slot.end_at = ll.tick + u32(min(max_seconds, LIVE_MAX_SECONDS))
		due = slot.end_at
	}
	if slot.heartbeat > 0 {
		first := ll.tick + 1 + slot.index % slot.heartbeat
		due = first if due == 0 else min(due, first)
	}
	if due != 0 {
		live_beat_link(ll, slot, due)
	}
}

// live_beat_link puts the stream in the slot of due and starts the timer for the first one.
@(private)
live_beat_link :: proc(ll: ^Live_Loop, slot: ^Live_Slot, due: u32) {
	slot.due = due
	head := &ll.wheel[due % LIVE_WHEEL]
	slot.beat_next = head^
	if head^ != nil {
		head^.beat_link = &slot.beat_next
	}
	head^ = slot
	slot.beat_link = head
	ll.timed += 1
	live_beat_arm(ll)
}

// live_beat_unlink takes the stream out of the wheel. Without streams the timer stops.
@(private)
live_beat_unlink :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	if slot.beat_link == nil {
		return
	}
	slot.beat_link^ = slot.beat_next
	if slot.beat_next != nil {
		slot.beat_next.beat_link = slot.beat_link
	}
	slot.beat_next, slot.beat_link = nil, nil
	ll.timed -= 1
	if ll.timed == 0 {
		loop.timer_stop(ll.lp, &ll.timer)
	}
}

// live_beat_arm starts the timer if it has work and does not run. A running timer keeps a loop
// alive, so it must not run without streams.
@(private)
live_beat_arm :: proc(ll: ^Live_Loop) {
	if ll.timed == 0 || loop.timer_active(&ll.timer) {
		return
	}
	ll.timer.data = ll
	ll.timer.run = proc(l: ^loop.Loop, t: ^loop.Timer) {
		_ = l
		live_tick(cast(^Live_Loop)t.data)
	}
	// Refused only off the loop thread, where no caller is. The next link tries again.
	_ = loop.timer_start(ll.lp, &ll.timer, 1000)
}

// live_tick serves the streams of one second.
@(private)
live_tick :: proc(ll: ^Live_Loop) {
	ll.tick += 1
	ll.busy = true
	head := &ll.wheel[ll.tick % LIVE_WHEEL]
	// The slot is emptied first, so a stream that goes back into it waits for the next turn.
	ll.firing = head^
	head^ = nil
	if ll.firing != nil {
		ll.firing.beat_link = &ll.firing
	}
	for ll.firing != nil {
		slot := ll.firing
		live_beat_unlink(ll, slot)
		if slot.due > ll.tick {
			live_beat_link(ll, slot, slot.due)
		} else {
			live_beat_due(ll, slot)
		}
	}
	ll.busy = false
	live_beat_arm(ll)
	live_post_rest(ll)
}

// live_beat_due ends a stream whose time is up, or sends its heartbeat if nothing went out lately.
@(private)
live_beat_due :: proc(ll: ^Live_Loop, slot: ^Live_Slot) {
	if slot.ending {
		live_drop(ll, slot) // The client did not take the rest in time.
		return
	}
	if slot.end_at != 0 && ll.tick >= slot.end_at {
		live_begin_end(ll, slot)
		return
	}
	next := slot.end_at
	if beat := slot.heartbeat; beat > 0 {
		// Beat up to a quarter early, by stream, so that one event to all does not line up their beats.
		lead := slot.index % (beat / 4 + 1)
		// A client with bytes waiting needs no sign of life.
		if ll.tick + lead >= slot.last_sent + beat && slot.queue == nil && sync.atomic_load_explicit(&slot.held, .Relaxed) == 0 {
			id := Live_Id{slot = slot.index, generation = slot.generation}
			comment := transmute([]u8)live_comment
			_ = live_push(ll, slot, comment if slot.chunked else comment[3:len(comment) - 2], nil, false)
			if live_find(ll, id) != slot {
				return
			}
		}
		due := slot.last_sent + beat - lead
		if due <= ll.tick {
			due = ll.tick + beat - lead // Nothing was sent: look again one interval on.
		}
		next = due if next == 0 else min(next, due)
	}
	if next != 0 {
		live_beat_link(ll, slot, next)
	}
}
