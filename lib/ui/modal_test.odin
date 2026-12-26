#+build !js
// Modal focus trap tests: Tab/Shift+Tab cycle only inside
// the pushed subtree and pop_modal restores the saved focus
// (ui_test rig).
package ui

import "core:testing"

modal_frame :: proc(t: ^testing.T, r: ^Rig) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	_ = button(&r.ctx, "Outside", {id = "outside"})
	column(&r.ctx, {id = "dlg", gap = 4, pad = 8})
	_ = button(&r.ctx, "One", {id = "in1"})
	_ = button(&r.ctx, "Two", {id = "in2"})
	end(&r.ctx)
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil)
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	}
}

tab_key :: proc(t: ^testing.T, r: ^Rig, shift: bool = false) -> bool {
	handled, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true, shift = shift}))
	testing.expect(t, err == nil, "tab dispatch")
	return handled
}

focused_id_is :: proc(r: ^Rig, id: string) -> bool {
	return r.ctx.focus_idx == find_id(&r.ctx, id)
}

@(test)
test_modal_tab_trap_and_restore :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	modal_frame(t, r)
	// Focus the outside widget, then push the trap.
	out_idx := find_id(&r.ctx, "outside")
	cx, cy := center_of(r.ctx.nodes[out_idx].c_rect)
	click(t, r, cx, cy)
	testing.expect(t, focused_id_is(r, "outside"), "click focuses the outside button")
	testing.expect(t, modal_depth(&r.ctx) == 0)
	testing.expect(t, push_modal(&r.ctx, handle_of_id(&r.ctx, "dlg")), "push lands on a live subtree")
	testing.expect(t, modal_depth(&r.ctx) == 1)
	testing.expect(t, focused_id_is(r, "in1"), "push focuses the first widget inside")
	// Tab cycles in1 -> in2 -> in1, never reaching outside.
	testing.expect(t, tab_key(t, r), "tab handled inside trap")
	testing.expect(t, focused_id_is(r, "in2"), "tab moves to the second widget inside")
	testing.expect(t, tab_key(t, r))
	testing.expect(t, focused_id_is(r, "in1"), "tab wraps inside the trap")
	testing.expect(t, tab_key(t, r, true))
	testing.expect(t, focused_id_is(r, "in2"), "shift-tab wraps backwards inside")
	testing.expect(t, tab_key(t, r, true))
	testing.expect(t, focused_id_is(r, "in1"), "shift-tab cycles back")
	// Pointer focus outside is redirected inside while trapped.
	click(t, r, cx, cy)
	testing.expect(t, focused_id_is(r, "in1"), "outside press cannot steal focus from the trap")
	// Pop restores the previously focused outside widget.
	testing.expect(t, pop_modal(&r.ctx))
	testing.expect(t, modal_depth(&r.ctx) == 0)
	testing.expect(t, focused_id_is(r, "outside"), "pop restores the saved focus")
	testing.expect(t, tab_key(t, r))
	testing.expect(t, focused_id_is(r, "in1"), "tab is free again after pop")
}

@(test)
test_modal_push_rejects_stale_root :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	modal_frame(t, r)
	testing.expect(t, !push_modal(&r.ctx, {}), "zero handle rejected")
	testing.expect(t, !pop_modal(&r.ctx), "pop with no trap is false")
	testing.expect(t, modal_depth(&r.ctx) == 0)
}
