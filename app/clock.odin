// Monotonic clock and idle-safe wake deadline helpers for onaz
// hosts. Every timestamp handed to ui.context_tick and pointer
// events comes from now_ms so OS input timestamps from a different
// clock domain can never drift against animation deadlines.
package app

import "core:time"
import ui "onaz:ui"

// ANIM_IMMEDIATE_MS is the one-frame threshold under which a
// host asks the compositor for the next frame immediately rather
// than waiting for a timer expiry.
ANIM_IMMEDIATE_MS :: 16

// now_ms returns the monotonic host clock in milliseconds.
@(require_results)
now_ms :: proc() -> u64 {
	ns := time.tick_now()._nsec
	if ns <= 0 {
		return 0
	}
	return u64(ns / 1_000_000)
}

// wake_delay_ms converts an absolute deadline to a wait_events
// timeout: 0 when already due, clamped to max(i32).
@(require_results)
wake_delay_ms :: proc(at_ms: u64, current_ms: u64) -> i32 {
	if at_ms <= current_ms {
		return 0
	}
	d := at_ms - current_ms
	if d > u64(max(i32)) {
		return max(i32)
	}
	return i32(d)
}

// next_wait_ms computes the single wait_events timeout across
// contexts (plus an optional caller deadline): -1 (block forever,
// zero idle wakeups) when nothing is armed, else ms until earliest.
@(require_results)
next_wait_ms :: proc(ctxs: []^ui.Context, extra_deadline_ms: u64 = 0, has_extra := false) -> i32 {
	earliest := extra_deadline_ms
	found := has_extra
	for ctx in ctxs {
		if ctx == nil {
			continue
		}
		if at, active := ui.context_next_frame_at(ctx); active && (!found || at < earliest) {
			earliest = at
			found = true
		}
	}
	if !found {
		return -1
	}
	return wake_delay_ms(earliest, now_ms())
}

// anim_wake_needed reports whether ctx has an in-flight animation
// whose next frame is due within one frame cadence (16 ms).
@(require_results)
anim_wake_needed :: proc(ctx: ^ui.Context, current_ms: u64) -> bool {
	if ctx == nil {
		return false
	}
	at, active := ui.context_next_frame_at(ctx)
	return active && wake_delay_ms(at, current_ms) <= ANIM_IMMEDIATE_MS
}
