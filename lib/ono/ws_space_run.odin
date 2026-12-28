package ono

import "core:sync"
import "core:time"
import "onaz:net/loop"

// ws_space_tick_before tells whether a is strictly before b.
@(private)
ws_space_tick_before :: #force_inline proc(a, b: time.Tick) -> bool {
	// tick_diff(a, b) is b-a, so it is positive exactly when a is before b.
	return time.tick_diff(a, b) > 0
}

// ws_space_tick_ms ceil of a positive duration in milliseconds, for timer_start.
@(private)
ws_space_tick_ms :: #force_inline proc(d: time.Duration) -> i64 {
	if d <= 0 {
		return 0
	}
	return i64((d + time.Millisecond - 1) / time.Millisecond)
}

// ws_space_tick_add links a space with members into the tick list of its owner route.
@(private)
ws_space_tick_add :: proc(sp: ^Ws_Space) {
	if sp.in_tick || sp.route.tick == nil {
		return
	}
	oroute := sp.owner_route
	sp.tick_next = oroute.tick_head
	sp.tick_prev = nil
	if oroute.tick_head != nil {
		oroute.tick_head.tick_prev = sp
	}
	oroute.tick_head = sp
	sp.in_tick = true
	if !loop.timer_active(&oroute.tick_timer) {
		interval := time.Duration(sp.route.tick_ms) * time.Millisecond
		oroute.next_tick = time.tick_add(time.tick_now(), interval)
		oroute.tick_timer.run = ws_space_tick_fire
		oroute.tick_timer.data = rawptr(oroute)
		_ = loop.timer_start(sp.owner.lp, &oroute.tick_timer, i64(sp.route.tick_ms))
	}
}

// ws_space_tick_remove takes a space out of the tick list and stops the timer when it empties.
@(private)
ws_space_tick_remove :: proc(sp: ^Ws_Space) {
	if !sp.in_tick {
		return
	}
	oroute := sp.owner_route
	if oroute.tick_walk == sp {
		oroute.tick_walk = sp.tick_next
	}
	if sp.tick_prev != nil {
		sp.tick_prev.tick_next = sp.tick_next
	} else {
		oroute.tick_head = sp.tick_next
	}
	if sp.tick_next != nil {
		sp.tick_next.tick_prev = sp.tick_prev
	}
	sp.tick_next, sp.tick_prev = nil, nil
	sp.in_tick = false
	if oroute.tick_head == nil {
		loop.timer_stop(sp.owner.lp, &oroute.tick_timer)
	}
}

// ws_space_tick_fire runs one tick round of one owner route on the owner loop.
@(private)
ws_space_tick_fire :: proc(lp: ^loop.Loop, t: ^loop.Timer) {
	oroute := cast(^Ws_Space_Owner_Route)t.data
	if oroute.tick_head == nil {
		return
	}
	route := oroute.route
	interval := time.Duration(route.tick_ms) * time.Millisecond
	now := time.tick_now()
	next := oroute.next_tick
	if !ws_space_tick_before(now, next) {
		late := time.tick_diff(next, now)
		skip := late / interval + 1
		next = time.tick_add(next, skip*interval)
	}
	oroute.next_tick = next
	sp := oroute.tick_head
	oroute.tick_walk = sp
	for sp != nil {
		oroute.tick_walk = sp.tick_next
		if len(sp.members) > 0 && sp.started && !ws_space_ended_t(sp) && route.tick != nil {
			dt := time.tick_diff(sp.last_tick, now)
			if dt < 0 {
				dt = 0
			}
			sp.last_tick = now
			sp.busy += 1
			route.tick(sp.live, dt)
			sp.busy -= 1
			ws_space_drain(sp)
		}
		sp = oroute.tick_walk
	}
	if oroute.tick_head != nil {
		oroute.tick_timer.run = ws_space_tick_fire
		oroute.tick_timer.data = rawptr(oroute)
		_ = loop.timer_start(lp, &oroute.tick_timer, ws_space_tick_ms(time.tick_diff(now, oroute.next_tick)))
	}
}

// ws_space_idle_arm_new puts an empty started space at the tail of its route idle queue.
@(private)
ws_space_idle_arm_new :: proc(sp: ^Ws_Space) {
	if sp.in_idle || !sp.started || len(sp.members) > 0 || ws_space_ended_t(sp) {
		return
	}
	oroute := sp.owner_route
	sp.idle_at = time.tick_add(time.tick_now(), time.Duration(sp.route.idle_seconds)*time.Second)
	sp.idle_next = nil
	sp.idle_prev = oroute.idle_tail
	if oroute.idle_tail != nil {
		oroute.idle_tail.idle_next = sp
	} else {
		oroute.idle_head = sp
	}
	oroute.idle_tail = sp
	sp.in_idle = true
	if oroute.idle_head == sp {
		ws_space_idle_arm_sched(oroute)
	}
}

// ws_space_idle_arm_sched starts the idle timer of a route for its queue head.
@(private)
ws_space_idle_arm_sched :: proc(oroute: ^Ws_Space_Owner_Route) {
	oroute.idle_timer.run = ws_space_idle_fire
	oroute.idle_timer.data = rawptr(oroute)
	ms := ws_space_tick_ms(time.tick_diff(time.tick_now(), oroute.idle_head.idle_at))
	_ = loop.timer_start(oroute.owner_loop.lp, &oroute.idle_timer, ms)
}

// ws_space_idle_remove takes a space out of the idle queue of its route.
@(private)
ws_space_idle_remove :: proc(sp: ^Ws_Space) {
	if !sp.in_idle {
		return
	}
	oroute := sp.owner_route
	was_head := oroute.idle_head == sp
	if sp.idle_prev != nil {
		sp.idle_prev.idle_next = sp.idle_next
	} else {
		oroute.idle_head = sp.idle_next
	}
	if sp.idle_next != nil {
		sp.idle_next.idle_prev = sp.idle_prev
	} else {
		oroute.idle_tail = sp.idle_prev
	}
	sp.idle_next, sp.idle_prev = nil, nil
	sp.in_idle = false
	if was_head {
		if oroute.idle_head == nil {
			loop.timer_stop(sp.owner.lp, &oroute.idle_timer)
		} else {
			ws_space_idle_arm_sched(oroute)
		}
	}
}

// ws_space_idle_fire ends every empty space of a route whose wait is over.
@(private)
ws_space_idle_fire :: proc(_lp: ^loop.Loop, t: ^loop.Timer) {
	oroute := cast(^Ws_Space_Owner_Route)t.data
	now := time.tick_now()
	for oroute.idle_head != nil && !ws_space_tick_before(now, oroute.idle_head.idle_at) {
		sp := oroute.idle_head
		oroute.idle_head = sp.idle_next
		if oroute.idle_head != nil {
			oroute.idle_head.idle_prev = nil
		} else {
			oroute.idle_tail = nil
		}
		sp.idle_next, sp.idle_prev = nil, nil
		sp.in_idle = false
		if len(sp.members) == 0 && sp.started && !ws_space_ended_t(sp) {
			ws_space_finish(sp, 1001, "space ended")
		}
	}
	if oroute.idle_head != nil {
		ws_space_idle_arm_sched(oroute)
	}
}

// ws_space_finish ends a space: it takes the last member again and again through the normal
// leave, then stop runs once. Owner loop only.
@(private)
ws_space_finish :: proc(sp: ^Ws_Space, code: u16, reason: string) {
	if ws_space_ended_t(sp) {
		return
	}
	// Release store marks the end first: other loops stop queueing input and output for it,
	// and a reader that sees the end also sees everything written before it.
	sync.atomic_store_explicit(&sp.ended, 1, .Release)
	ws_space_registry_remove(sp)
	ws_space_tick_remove(sp)
	ws_space_idle_remove(sp)
	for len(sp.members) > 0 {
		m := sp.members[len(sp.members) - 1]
		sp.busy += 1
		ws_space_leave_one(sp, m, code, reason, true)
		sp.busy -= 1
	}
	ws_space_drain(sp)
	if sp.started && !sp.stop_done {
		sp.stop_done = true
		sp.busy += 1
		if sp.route.stop != nil {
			sp.route.stop(sp.live)
		}
		sp.busy -= 1
	}
	ws_space_owner_list_remove(sp)
	ws_space_release(sp)
}

// ws_space_loop_reset finishes every space of this loop and frees its space state.
@(private)
ws_space_loop_reset :: proc(l: ^Ws_Loop) {
	spaces := ws_space_loop_load(l)
	if spaces == nil {
		return
	}
	// Stop through the loop kept in the state: at stop, Ws_Loop.lp is already nil, and a stop
	// on a nil loop would leave the timers armed in the wheel while their routes are freed.
	lp := spaces.lp
	if lp == nil {
		lp = l.lp
	}
	loop.timer_stop(lp, &spaces.retry_timer)
	// The state stays published while the finishes run: a callback that touches it then still
	// finds this one state, which is freed below, not a second one nobody frees.
	for idx in 0 ..< len(spaces.routes) {
		oroute := spaces.routes[idx]
		loop.timer_stop(lp, &oroute.tick_timer)
		loop.timer_stop(lp, &oroute.idle_timer)
		for oroute.all_head != nil {
			ws_space_finish(oroute.all_head, 1001, "server stopping")
		}
	}
	// A finish can arm timers again (a blocked outbox drain, an empty space): stop them
	// once more before the state that holds them is freed.
	loop.timer_stop(lp, &spaces.retry_timer)
	for oroute in spaces.routes {
		loop.timer_stop(lp, &oroute.tick_timer)
		loop.timer_stop(lp, &oroute.idle_timer)
	}
	sync.atomic_store_explicit(&l.spaces, nil, .Release)
	for box in spaces.outboxes {
		ws_space_outbox_drop(box, l.allocator)
	}
	delete(spaces.outboxes)
	for spaces.leaves_head != nil {
		m := spaces.leaves_head
		spaces.leaves_head = m.leave_next
		m.leave_next = nil
		ws_space_member_release(m)
	}
	spaces.leaves_tail = nil
	for _, part in spaces.parts {
		for part.head != nil {
			m := part.head
			part.head = m.part_next
			m.part_next, m.part_prev = nil, nil
			m.in_part = false
			ws_space_member_release(m)
		}
		ws_space_part_release(part)
	}
	delete(spaces.parts)
	for oroute in spaces.routes {
		if oroute.scratch_ready {
			req_arena_destroy(&oroute.scratch)
		}
		free(oroute, l.allocator)
	}
	delete(spaces.routes)
	free(spaces, l.allocator)
}
