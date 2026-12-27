package loop

import "base:intrinsics"

// Timer_Hook runs on the loop's thread when its timer is due. It may start or stop any timer.
Timer_Hook :: proc(l: ^Loop, t: ^Timer)

// Timer is owned by the caller and lives at a fixed address while it runs.
// The zero value is not running. Use it on the owner thread only.
Timer :: struct {
	run:        Timer_Hook,
	data:       rawptr,
	// The fields below belong to the loop. Never write them.
	next, prev: ^Timer,
	due:        u64,
	index:      u16,
	active:     bool,
}

// A timing wheel with 1 ms ticks: four levels of 64 slots, then one overflow list.
// Level 0 holds one tick per slot. Each level above holds 64 times more.
// Start and stop are a few instructions: a list link plus one bit in a mask.
@(private = "package")
TIMER_BITS :: 6

@(private = "package")
TIMER_SLOTS :: 1 << TIMER_BITS

@(private = "package")
TIMER_LEVELS :: 4

@(private = "package")
TIMER_RANGE_BITS :: TIMER_BITS * TIMER_LEVELS

// Index of the overflow list in Timer.index. The slots of the levels come before it.
@(private = "package")
TIMER_OVERFLOW :: TIMER_LEVELS * TIMER_SLOTS

// Longest time a timer can be set for, in milliseconds (about 35 years).
MAX_TIMER_MS :: 1 << 40

@(private = "package")
NS_PER_MS :: 1_000_000

// Every running timer is in the slot of its due tick, counted from `elapsed`.
// Invariant: a timer in level k sits in a slot after the slot of `elapsed` on that level.
@(private = "package")
Wheel :: struct {
	heads:    [TIMER_LEVELS][TIMER_SLOTS]^Timer,
	overflow: ^Timer,
	occupied: [TIMER_LEVELS]u64,
	elapsed:  u64,
	count:    int,
}

// timer_start runs t.run once after after_ms milliseconds, never earlier. A running timer moves.
// A running timer keeps loop_run alive. Owner thread only.
@(require_results)
timer_start :: #force_inline proc(l: ^Loop, t: ^Timer, after_ms: i64) -> Error {
	if l == nil || owner != l || t == nil || t.run == nil || after_ms < 0 || after_ms > MAX_TIMER_MS {
		return .Invalid
	}
	now := backend_now()
	// Round up to a whole tick so the timer is never early.
	due := u64((now + after_ms * NS_PER_MS + NS_PER_MS - 1) / NS_PER_MS)
	timer_arm(&l.timers, t, due, u64(now / NS_PER_MS))
	return .None
}

// timer_arm puts t in the wheel for tick `due`. An empty wheel first jumps to `now`.
// A due tick that has passed becomes the tick after `elapsed`.
@(private = "package")
timer_arm :: proc(w: ^Wheel, t: ^Timer, due, now: u64) {
	if t.active {
		wheel_unlink(w, t)
	}
	if w.count == 0 {
		w.elapsed = now
	}
	t.due = max(due, w.elapsed + 1)
	wheel_place(w, t)
}

// timer_stop cancels a running timer. It does nothing for a timer that is not running.
timer_stop :: #force_inline proc(l: ^Loop, t: ^Timer) {
	if l != nil && owner == l && t != nil && t.active {
		wheel_unlink(&l.timers, t)
	}
}

// timer_active tells whether the timer is running.
timer_active :: proc(t: ^Timer) -> bool {
	return t != nil && t.active
}

@(private = "file")
wheel_head :: #force_inline proc(w: ^Wheel, index: u16) -> ^^Timer {
	if index == TIMER_OVERFLOW {
		return &w.overflow
	}
	return &w.heads[index / TIMER_SLOTS][index % TIMER_SLOTS]
}

// wheel_place links a timer into the slot of t.due. The due tick is not before w.elapsed.
@(private = "package")
wheel_place :: proc(w: ^Wheel, t: ^Timer) {
	// The highest bit where the two ticks differ picks the level.
	masked := (w.elapsed ~ t.due) | (TIMER_SLOTS - 1)
	level := int(63 - intrinsics.count_leading_zeros(masked)) / TIMER_BITS
	if level >= TIMER_LEVELS {
		t.index = TIMER_OVERFLOW
	} else {
		slot := int(t.due >> uint(level * TIMER_BITS)) & (TIMER_SLOTS - 1)
		t.index = u16(level * TIMER_SLOTS + slot)
		w.occupied[level] |= u64(1) << uint(slot)
	}
	head := wheel_head(w, t.index)
	t.prev = nil
	t.next = head^
	if head^ != nil {
		head^.prev = t
	}
	head^ = t
	t.active = true
	w.count += 1
}

@(private = "package")
wheel_unlink :: proc(w: ^Wheel, t: ^Timer) {
	if t.prev != nil {
		t.prev.next = t.next
	} else {
		wheel_head(w, t.index)^ = t.next
		if t.next == nil && t.index != TIMER_OVERFLOW {
			w.occupied[t.index / TIMER_SLOTS] &~= u64(1) << uint(t.index % TIMER_SLOTS)
		}
	}
	if t.next != nil {
		t.next.prev = t.prev
	}
	t.next, t.prev = nil, nil
	t.active = false
	w.count -= 1
}

// wheel_next gives the earliest tick that needs work and the level of that slot.
// Level 0 holds timers due at that tick. A higher level holds timers to move down.
// The wheel must not be empty.
@(private = "package")
wheel_next :: proc(w: ^Wheel) -> (tick: u64, level: int) {
	tick = max(u64)
	for k in 0 ..< TIMER_LEVELS {
		occupied := w.occupied[k]
		if occupied == 0 {
			continue
		}
		shift := uint(k * TIMER_BITS)
		start := (w.elapsed >> (shift + TIMER_BITS) << (shift + TIMER_BITS)) |
		         intrinsics.count_trailing_zeros(occupied) << shift
		if start < tick {
			tick, level = start, k
		}
	}
	if w.overflow != nil {
		start := ((w.elapsed >> TIMER_RANGE_BITS) + 1) << TIMER_RANGE_BITS
		if start < tick {
			tick, level = start, TIMER_LEVELS
		}
	}
	return
}

// timers_advance runs every timer that is due at tick `now`, in the order of their due ticks.
@(private = "package")
timers_advance :: proc(l: ^Loop, now: u64) {
	w := &l.timers
	for w.count > 0 {
		tick, level := wheel_next(w)
		if tick > now {
			break
		}
		w.elapsed = tick
		if level == 0 {
			// Each run may change this list, so read the head again every time. A run that
			// starts a timer on an empty wheel moves `elapsed`; that timer may land in this
			// very slot for a later block, and it is not due yet.
			head := &w.heads[0][int(tick) & (TIMER_SLOTS - 1)]
			for head^ != nil && head^.due == tick {
				t := head^
				wheel_unlink(w, t)
				t.run(l, t)
			}
		} else {
			cascade(w, tick, level)
		}
	}
	// No slot is due before `now`, so the wheel can move there in one step.
	w.elapsed = max(w.elapsed, now)
}

// cascade moves the timers of a slot to lower levels. Timers due now land in level 0.
@(private = "file")
cascade :: proc(w: ^Wheel, tick: u64, level: int) {
	head := &w.overflow
	if level < TIMER_LEVELS {
		head = &w.heads[level][int(tick >> uint(level * TIMER_BITS)) & (TIMER_SLOTS - 1)]
	}
	// No callback runs here. A timer too far away for the wheel goes back to the overflow
	// list; it is not visited again because the walk keeps the next link first.
	for t := head^; t != nil; {
		next := t.next
		wheel_unlink(w, t)
		wheel_place(w, t)
		t = next
	}
}

// timer_wait shortens a wait so the loop wakes for the next timer. It rounds up to whole
// milliseconds, so the loop does not spin during the last part of a millisecond.
@(private = "package")
timer_wait :: proc(l: ^Loop, timeout_ms: i32) -> i32 {
	tick, _ := wheel_next(&l.timers)
	ns := i64(tick) * NS_PER_MS - backend_now()
	ms: i32
	if ns > 0 {
		ms = i32(min((ns + NS_PER_MS - 1) / NS_PER_MS, i64(max(i32))))
	}
	if timeout_ms >= 0 && timeout_ms < ms {
		return timeout_ms
	}
	return ms
}

// timers_fire runs the timers that are due now.
@(private = "package")
timers_fire :: proc(l: ^Loop) {
	if l.timers.count != 0 {
		timers_advance(l, u64(backend_now() / NS_PER_MS))
	}
}

// timers_reset forgets all running timers, so none keeps a pointer into a destroyed loop.
@(private = "package")
timers_reset :: proc(l: ^Loop) {
	w := &l.timers
	for level in 0 ..< TIMER_LEVELS {
		for occupied := w.occupied[level]; occupied != 0; occupied &= occupied - 1 {
			slot := intrinsics.count_trailing_zeros(occupied)
			forget(w.heads[level][slot])
		}
	}
	forget(w.overflow)
	w^ = {}
}

@(private = "file")
forget :: proc(first: ^Timer) {
	for t := first; t != nil; {
		next := t.next
		t.next, t.prev = nil, nil
		t.active = false
		t = next
	}
}
