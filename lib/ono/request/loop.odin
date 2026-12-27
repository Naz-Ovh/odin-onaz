package request

import "core:mem"
import prep "onaz:ono/middleware/prepare"

Loop_Run :: struct {
	states:      []rawptr,
	parts:       []prep.Loop_Part_Entry,
	allocator:   mem.Allocator,
	late_loop:   rawptr,
	live_loop:   rawptr,
	ws_loop:     rawptr,
	answer_hold: proc(r: ^Request) -> (hold: Answer_Hold, ok: bool),
}

loop_state :: proc(r: ^Request, slot: int) -> rawptr {
	if r == nil || r._loops == nil || slot < 0 || slot >= len(r._loops.states) {
		return nil
	}
	if state := r._loops.states[slot]; state != nil {
		return state
	}
	return loop_state_make(r._loops, slot)
}

loop_state_make :: #force_no_inline proc(run: ^Loop_Run, slot: int) -> rawptr {
	for entry in run.parts {
		if entry.slot == slot && entry.part.make != nil {
			run.states[slot] = entry.part.make(entry.data, run.allocator)
			return run.states[slot]
		}
	}
	return nil
}
