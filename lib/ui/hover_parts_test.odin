#+build !js
// Hover part tests: list/tabs moves damage only the changed parts,
// same-part moves damage nothing, and commit refresh follows scroll
// and pointer leave without repainting the whole node.
package ui

import "core:testing"
import "onaz:gfx/canvas"

hp_row_text :: proc(user: rawptr, row: int, buf: []u8) -> string {
	_ = user
	_ = row
	_ = buf
	return "row"
}

hp_damage_area :: proc(ctx: ^Context) -> i64 {
	total: i64 = 0
	for r in canvas.damage_rects(&ctx.damage) {
		total += i64(r.w) * i64(r.h)
	}
	return total
}

hp_rect_area :: proc(r: canvas.Rect) -> i64 {
	return i64(r.w) * i64(r.h)
}

hp_visible_rect :: proc(n: ^Node, r: canvas.Rect) -> canvas.Rect {
	return rect_inter(r, rect_inter(n.c_rect, n.c_clip))
}

hp_build_list_no_ack :: proc(t: ^testing.T, r: ^Rig) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	testing.expect(t, column(&r.ctx, "root", {pad = 8, grow = 1}) == nil)
	_, lerr := list(&r.ctx, "list", 20, -1, nil, hp_row_text, {grow = 1})
	testing.expect(t, lerr == nil, "list builds")
	testing.expect(t, end(&r.ctx) == nil)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "list frame commits")
}

hp_build_list :: proc(t: ^testing.T, r: ^Rig) {
	hp_build_list_no_ack(t, r)
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
}

@(test)
test_hover_list_damages_only_rows :: proc(t: ^testing.T) {
	r := rig_make(t, 256, 16384, 200 * 200)
	defer rig_free(r)
	hp_build_list(t, r)
	idx := find_id(&r.ctx, "list")
	testing.expect(t, idx > 0, "list committed")
	n := &r.ctx.nodes[idx]
	// Row fills stay one border inside the frame.
	in_frame := inset_rect(n.c_rect, 1)
	row1 := rect_inter(hp_visible_rect(n, lt_row_rect(&r.ctx, n, 1)), in_frame)
	row2 := rect_inter(hp_visible_rect(n, lt_row_rect(&r.ctx, n, 2)), in_frame)
	testing.expect(t, rect_area(row1) && rect_area(row2), "visible rows")
	row1_area := hp_rect_area(row1)
	row2_area := hp_rect_area(row2)
	// Entering the list damages one row, never the whole list.
	_, e := dispatch(&r.ctx, Event(Pointer_Move{
		x = row1.x + row1.w / 2, y = row1.y + row1.h / 2,
	}))
	testing.expect(t, e == nil, "enter list")
	testing.expect(t, r.ctx.hover_idx == idx && lt_hover_row(&r.ctx, n) == 1, "hover row 1")
	hp_build_list_no_ack(t, r)
	testing.expect(t, hp_damage_area(&r.ctx) == row1_area, "enter damages exactly row 1")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack enter")
	// Moving inside the same row changes no part: no damage.
	_, e = dispatch(&r.ctx, Event(Pointer_Move{
		x = row1.x + 3, y = row1.y + row1.h / 2,
	}))
	testing.expect(t, e == nil, "move inside row")
	testing.expect(t, lt_hover_row(&r.ctx, n) == 1, "still row 1")
	hp_build_list_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "inside-row move damages nothing")
	// Moving to the next row damages at most the two rows.
	_, e = dispatch(&r.ctx, Event(Pointer_Move{
		x = row2.x + row2.w / 2, y = row2.y + row2.h / 2,
	}))
	testing.expect(t, e == nil, "move to row 2")
	testing.expect(t, lt_hover_row(&r.ctx, n) == 2, "hover row 2")
	hp_build_list_no_ack(t, r)
	testing.expect(t, hp_damage_area(&r.ctx) <= row1_area + row2_area, "row move damages at most both rows")
	testing.expect(t, hp_damage_area(&r.ctx) > 0, "row move damages the part")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack row 2")
	// Scrolling under a stationary pointer refreshes the hovered row on commit.
	_, e = dispatch(&r.ctx, Event(Pointer_Wheel{
		x = row2.x + row2.w / 2, y = row2.y + row2.h / 2, dy = 48,
	}))
	testing.expect(t, e == nil, "wheel over list")
	hp_build_list(t, r)
	idx2 := find_id(&r.ctx, "list")
	testing.expect(t, idx2 == idx && r.ctx.hover_idx == idx, "same hovered list after scroll commit")
	n2 := &r.ctx.nodes[idx]
	want_row := lt_row_at(&r.ctx, n2, r.ctx.ptr_x, r.ctx.ptr_y)
	testing.expect(t, want_row >= 0 && lt_hover_row(&r.ctx, n2) == want_row,
		"scroll refresh updates hovered row")
	old_part_rect := hp_visible_rect(n2, lt_row_rect(&r.ctx, n2, want_row))
	// Pointer leave/cancel clears hover and damages only its row.
	_, e = dispatch(&r.ctx, Event(Cancel{}))
	testing.expect(t, e == nil, "cancel")
	testing.expect(t, r.ctx.hover_idx < 0 && lt_hover_row(&r.ctx, n2) < 0, "leave clears hover")
	hp_build_list_no_ack(t, r)
	testing.expect(t, hp_damage_area(&r.ctx) <= hp_rect_area(old_part_rect), "leave damages only old row part")
}

hp_build_tabs_no_ack :: proc(t: ^testing.T, r: ^Rig) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	testing.expect(t, column(&r.ctx, "root", {pad = 8, grow = 1}) == nil)
	labels := [3]string{"One", "Two", "Three"}
	_, _, terr := tabs(&r.ctx, "tabs", labels[:], 2, {align = .Start})
	testing.expect(t, terr == nil, "tabs build")
	testing.expect(t, end(&r.ctx) == nil)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "tabs frame commits")
}

hp_build_tabs :: proc(t: ^testing.T, r: ^Rig) {
	hp_build_tabs_no_ack(t, r)
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
}

@(test)
test_hover_tabs_damages_only_segments :: proc(t: ^testing.T) {
	r := rig_make(t, 256, 16384, 200 * 200)
	defer rig_free(r)
	hp_build_tabs(t, r)
	idx := find_id(&r.ctx, "tabs")
	testing.expect(t, idx > 0, "tabs committed")
	n := &r.ctx.nodes[idx]
	s0, ok0 := tabs_seg_rect(&r.ctx, n, 0)
	s1, ok1 := tabs_seg_rect(&r.ctx, n, 1)
	testing.expect(t, ok0 && ok1, "segments exist")
	r0 := hp_visible_rect(n, s0)
	r1 := hp_visible_rect(n, s1)
	a0 := hp_rect_area(r0)
	a1 := hp_rect_area(r1)
	_, e := dispatch(&r.ctx, Event(Pointer_Move{x = r0.x + r0.w / 2, y = r0.y + r0.h / 2}))
	testing.expect(t, e == nil, "enter tab 0")
	testing.expect(t, r.ctx.hover_idx == idx, "hover tab 0")
	hp_build_tabs_no_ack(t, r)
	// Hover only brightens the label, so its box is the whole damage.
	dmg := canvas.damage_rects(&r.ctx.damage)
	testing.expect(t, len(dmg) == 1 && dmg[0] == {r0.x + 8, r0.y, 22, 26} && hp_damage_area(&r.ctx) < a0, "enter damages exactly tab 0")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack tab 0")
	_, e = dispatch(&r.ctx, Event(Pointer_Move{x = r0.x + 2, y = r0.y + r0.h / 2}))
	testing.expect(t, e == nil, "move inside tab 0")
	hp_build_tabs_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "inside-segment move damages nothing")
	_, e = dispatch(&r.ctx, Event(Pointer_Move{x = r1.x + r1.w / 2, y = r1.y + r1.h / 2}))
	testing.expect(t, e == nil, "move to tab 1")
	hp_build_tabs_no_ack(t, r)
	testing.expect(t, hp_damage_area(&r.ctx) <= a0 + a1, "segment move damages at most both segments")
	testing.expect(t, hp_damage_area(&r.ctx) > 0, "segment move damages parts")
}
