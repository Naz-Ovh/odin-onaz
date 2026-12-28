package request

import "core:mem"
import prep "onaz:ono/middleware/prepare"

// Internal: the per-loop middleware state of a server loop.
Loop_Run :: struct {
	states:      []rawptr,
	parts:       []prep.Loop_Part_Entry,
	allocator:   mem.Allocator,
	late_loop:   rawptr,
	live_loop:   rawptr,
	ws_loop:     rawptr,
	answer_hold: proc(r: ^Request) -> (hold: Answer_Hold, ok: bool),
	json_loop:   rawptr, // The JSON field plans of the loop.
}

// Internal: the loop state at slot for this request's loop, made on first use, or nil.
loop_state :: proc(r: ^Request, slot: int) -> rawptr {
	if r == nil || r._loops == nil || slot < 0 || slot >= len(r._loops.states) {
		return nil
	}
	if state := r._loops.states[slot]; state != nil {
		return state
	}
	return loop_state_make(r._loops, slot)
}

// late_bridge returns the procedures for a later answer of the app that runs r, or nil.
late_bridge :: proc(r: ^Request) -> ^Late_Bridge {
	if r == nil || r._env == nil || r._env.late.reserve == nil {
		return nil
	}
	return &r._env.late
}

// set_late_cancel stores the cancel callback of one late slot through the loop bridge.
set_late_cancel :: proc(hold: Answer_Hold, cancel: proc(data: rawptr), data: rawptr) -> bool {
	if hold.loop == nil {
		return false
	}
	iface := cast(^Hold_Iface)hold.loop
	if iface.set_cancel == nil {
		return false
	}
	return iface.set_cancel(hold.loop, hold, cancel, data)
}

// held_request returns the request of one late or held slot through the loop bridge.
held_request :: proc(hold: Answer_Hold) -> ^Request {
	if hold.loop == nil {
		return nil
	}
	iface := cast(^Hold_Iface)hold.loop
	if iface.held_request == nil {
		return nil
	}
	return iface.held_request(hold.loop, hold)
}

// Internal: makes the loop state at slot with the run allocator, or nil when there is none.
loop_state_make :: #force_no_inline proc(run: ^Loop_Run, slot: int) -> rawptr {
	for entry in run.parts {
		if entry.slot == slot && entry.part.make != nil {
			run.states[slot] = entry.part.make(entry.data, run.allocator)
			return run.states[slot]
		}
	}
	return nil
}
