#+build !js
// The fade of the combo list.
package ui

import "core:slice"
import "core:testing"

@(private = "file")
open_frame :: proc(t: ^testing.T, r: ^Rig, now_ms: u64) {
	_ = context_tick(&r.ctx, now_ms)
	combo_frame(t, r, "")
}

// open_click clicks the chevron, or row pos of the open list.
@(private = "file")
open_click :: proc(t: ^testing.T, r: ^Rig, row: i32 = -1) {
	n := combo_node(r)
	x, y := n.c_rect.x + n.c_rect.w - 8, n.c_rect.y + n.c_rect.h / 2
	if row >= 0 {
		panel := combo_dropdown_rect(&r.ctx, n, 4)
		x, y = panel.x + 10, panel.y + combo_list_inset(&r.ctx) + row * combo_row_h(&r.ctx, n) + 4
	}
	_, err := dispatch(&r.ctx, Event(Pointer_Down{x = x, y = y, button = 1}))
	testing.expect(t, err == nil)
	_, err = dispatch(&r.ctx, Event(Pointer_Up{x = x, y = y, button = 1}))
	testing.expect(t, err == nil)
}

// list_pixels copies rows below the field and its focus ring.
@(private = "file")
list_pixels :: proc(r: ^Rig, out: []u32) {
	n := combo_node(r)
	start := int(n.c_rect.y + n.c_rect.h + 8) * 200
	copy(out, r.pixels[start:])
}

@(test)
test_combo_list_fades_in :: proc(t: ^testing.T) {
	r, still := rig_make(t), rig_make(t)
	defer rig_free(r)
	defer rig_free(still)
	rig_anim_enable(t, r, false)
	open_frame(t, r, 1000)
	combo_frame(t, still, "")
	closed, first, mid, last, want: [4000]u32
	list_pixels(r, closed[:])
	open_click(t, r)
	open_click(t, still)
	combo_frame(t, still, "")
	list_pixels(still, want[:])
	// The fade starts at the first paint, however late that is.
	open_frame(t, r, 2000)
	list_pixels(r, first[:])
	testing.expect(t, slice.equal(first[:], closed[:]), "first frame is at opacity 0")
	_, active := context_next_frame_at(&r.ctx)
	testing.expect(t, active)
	open_frame(t, r, 2070)
	list_pixels(r, mid[:])
	testing.expect(t, !slice.equal(mid[:], closed[:]) && !slice.equal(mid[:], want[:]), "middle value")
	open_frame(t, r, 2140)
	list_pixels(r, last[:])
	testing.expect(t, slice.equal(last[:], want[:]), "ends on the settled drawing")
	open_frame(t, r, 2160)
	_, active = context_next_frame_at(&r.ctx)
	testing.expect(t, !active, "no wake after the end")

	// Closing is instant; opening again starts again, and a click works.
	open_click(t, r)
	open_frame(t, r, 3000)
	_, active = context_next_frame_at(&r.ctx)
	list_pixels(r, last[:])
	testing.expect(t, !combo_node(r).c_value && slice.equal(last[:], closed[:]))
	open_click(t, r)
	open_frame(t, r, 4000)
	list_pixels(r, first[:])
	testing.expect(t, slice.equal(first[:], closed[:]), "reopening starts at opacity 0")
	open_click(t, r, 2)
	open_frame(t, r, 4000)
	testing.expect(t, r.combo_res.accepted && r.combo_res.accepted_index == 2, "click while opening")
}

@(test)
test_combo_list_reduced_motion_is_settled :: proc(t: ^testing.T) {
	r, still := rig_make(t), rig_make(t)
	defer rig_free(r)
	defer rig_free(still)
	rig_anim_enable(t, r, true)
	open_frame(t, r, 1000)
	combo_frame(t, still, "")
	testing.expect(t, motion_clock(&r.ctx) == 0)
	open_click(t, r)
	open_click(t, still)
	open_frame(t, r, 1001)
	combo_frame(t, still, "")
	testing.expect(t, slice.equal(r.pixels, still.pixels))
	_, active := context_next_frame_at(&r.ctx)
	testing.expect(t, !active)
}
