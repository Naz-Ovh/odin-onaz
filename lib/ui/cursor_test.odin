#+build !js
// Cursor intent tests: cursor_kind follows the one committed
// hit-test (capture first, then the tracked pointer), through
// capture drags, leave/focus loss, disable/hide/remove edits and
// scrolling under a stationary pointer. Same-node moves and idle
// commit hover refreshes must not re-damage.
package ui

import "core:testing"
import "onaz:gfx/canvas"

build_cursor_tree :: proc(r: ^Rig, disabled: bool, hidden: bool, present: bool) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	if present {
		_ = button(&r.ctx, "OK", {id = "ok", disabled = disabled, hidden = hidden, align = .Start})
	} else {
		label(&r.ctx, "Gone", {id = "ok-ph", align = .Start})
	}
	checked := false
	_ = checkbox(&r.ctx, "Check", &checked, {id = "chk", disabled = disabled, hidden = hidden, align = .Start})
	_ = text_field(&r.ctx, rig_text(r, "ab"), {id = "name", disabled = disabled, hidden = hidden})
	label(&r.ctx, "Note", {id = "note", align = .Start})
	end(&r.ctx)
}

cursor_frame :: proc(t: ^testing.T, r: ^Rig, disabled := false, hidden := false, present := true) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "cursor frame_begin")
	build_cursor_tree(r, disabled, hidden, present)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "cursor frame committed")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "cursor ack")
	}
}

point_of :: proc(t: ^testing.T, r: ^Rig, id: string) -> (i32, i32) {
	idx := find_id(&r.ctx, id)
	testing.expect(t, idx >= 0, "cursor node exists")
	if idx < 0 {
		return -1, -1
	}
	return center_of(r.ctx.nodes[idx].c_rect)
}

send_cursor :: proc(t: ^testing.T, r: ^Rig, ev: Event) {
	_, err := dispatch(&r.ctx, ev)
	testing.expect(t, err == nil, "cursor dispatch")
}

move_to :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32) {
	send_cursor(t, r, Event(Pointer_Move{x = x, y = y}))
}

@(test)
test_cursor_nil_uninitialized :: proc(t: ^testing.T) {
	testing.expect(t, cursor_kind(nil) == .Default, "nil context is Default")
	ctx: Context
	testing.expect(t, cursor_kind(&ctx) == .Default, "zero context is Default")
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "no pointer tracked yet is Default")
}

@(test)
test_cursor_button_checkbox_field_blank :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cursor_frame(t, r)
	bx, by := point_of(t, r, "ok")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "button is hand")
	cx, cy := point_of(t, r, "chk")
	move_to(t, r, cx, cy)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "checkbox is hand")
	tx, ty := point_of(t, r, "name")
	move_to(t, r, tx, ty)
	testing.expect(t, cursor_kind(&r.ctx) == .Text, "text field is I-beam")
	nx, ny := point_of(t, r, "note")
	move_to(t, r, nx, ny)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "label is default arrow")
	move_to(t, r, 195, 195)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "blank is default arrow")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "re-entry over button restores hand")
}

@(test)
test_cursor_capture_drag_release_and_cancel :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cursor_frame(t, r)
	bx, by := point_of(t, r, "ok")
	tx, ty := point_of(t, r, "name")
	send_cursor(t, r, Event(Pointer_Down{x = bx, y = by, button = 1, serial = 3}))
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "pressed button is hand")
	move_to(t, r, tx, ty)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "capture drag over field keeps hand")
	move_to(t, r, 195, 195)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "capture drag over blank keeps hand")
	cursor_frame(t, r)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "capture survives a commit")
	btn := find_id(&r.ctx, "ok")
	testing.expect(t, r.ctx.nodes[btn].hovered, "hover frozen on capturer during drag")
	send_cursor(t, r, Event(Pointer_Up{x = tx, y = ty, button = 1, serial = 3}))
	testing.expect(t, cursor_kind(&r.ctx) == .Text, "release over field hands I-beam to hit node")
	// Text-field capture drag, then lost grab.
	send_cursor(t, r, Event(Pointer_Down{x = tx, y = ty, button = 1, serial = 4}))
	move_to(t, r, 195, 195)
	testing.expect(t, cursor_kind(&r.ctx) == .Text, "text drag over blank keeps I-beam")
	send_cursor(t, r, Event(Cancel{}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "lost grab clears cursor at once")
	move_to(t, r, tx, ty)
	testing.expect(t, cursor_kind(&r.ctx) == .Text, "next move after cancel re-tracks")
	// Button capture lost the same way (leave sends Cancel, no up).
	send_cursor(t, r, Event(Pointer_Down{x = bx, y = by, button = 1, serial = 5}))
	send_cursor(t, r, Event(Cancel{}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "cancelled press is not stuck on hand")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "re-entry after cancel restores hand")
}

@(test)
test_cursor_leave_and_focus_loss :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cursor_frame(t, r)
	bx, by := point_of(t, r, "ok")
	btn := find_id(&r.ctx, "ok")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer && r.ctx.nodes[btn].hovered, "hovered button")
	send_cursor(t, r, Event(Window_Focus{gained = false}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "focus loss drops cursor to default")
	testing.expect(t, !r.ctx.nodes[btn].hovered && r.ctx.hover_idx < 0, "focus loss clears stale hover")
	testing.expect(t, !r.ctx.ptr_valid, "focus loss drops tracked pointer")
	cursor_frame(t, r)
	testing.expect(t, cursor_kind(&r.ctx) == .Default && !r.ctx.nodes[btn].hovered, "commit after focus loss does not resurrect hover")
	send_cursor(t, r, Event(Window_Focus{gained = true}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "focus gain alone does not resurrect hover")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "pointer move after regain re-hovers")
	// Leave exactly as the host sends it: off-surface move, then Cancel.
	send_cursor(t, r, Event(Pointer_Down{x = bx, y = by, button = 1, serial = 6}))
	move_to(t, r, -100, -100)
	send_cursor(t, r, Event(Cancel{}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "leave during capture is default")
	testing.expect(t, !r.ctx.nodes[btn].hovered, "leave clears hover")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "re-entry after leave restores hand")
}

@(test)
test_cursor_disabled_hidden_removed_stationary :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cursor_frame(t, r)
	bx, by := point_of(t, r, "ok")
	cx, cy := point_of(t, r, "chk")
	tx, ty := point_of(t, r, "name")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "enabled button is hand")
	cursor_frame(t, r, disabled = true)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled under stationary pointer is default")
	move_to(t, r, cx, cy)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled checkbox is default")
	move_to(t, r, tx, ty)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled field is default")
	move_to(t, r, bx, by)
	cursor_frame(t, r)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "re-enabled under stationary pointer restores hand")
	cursor_frame(t, r, hidden = true)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "hidden under stationary pointer is default")
	cursor_frame(t, r)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "unhidden under stationary pointer restores hand")
	cursor_frame(t, r, present = false)
	testing.expect(t, find_id(&r.ctx, "ok") < 0, "button removed")
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "removed node under stationary pointer is default")
	cursor_frame(t, r)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "restored node under stationary pointer restores hand")
}

@(test)
test_cursor_same_node_move_no_redamage :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cursor_frame(t, r)
	btn := find_id(&r.ctx, "ok")
	rect := r.ctx.nodes[btn].c_rect
	move_to(t, r, rect.x + 2, rect.y + 2)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "enter frame_begin")
	build_cursor_tree(r, false, false, true)
	cm_enter, fe_enter := frame_end(&r.ctx)
	testing.expect(t, cm_enter && fe_enter == nil, "enter frame commits")
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) > 0, "hover entry damages the button")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "enter ack")
	}
	move_to(t, r, rect.x + rect.w - 3, rect.y + rect.h - 3)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "same-node move frame_begin")
	build_cursor_tree(r, false, false, true)
	cm_same, fe_same := frame_end(&r.ctx)
	testing.expect(t, cm_same && fe_same == nil, "same-node move frame commits")
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "move within same node does not re-damage")
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer && r.ctx.nodes[btn].hovered, "still hovered after same-node move")
	// A commit with a stationary pointer must not re-damage hover either.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "idle frame_begin")
	build_cursor_tree(r, false, false, true)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "idle frame commits")
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "commit hover refresh does not re-damage")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "idle ack")
	}
	move_to(t, r, 195, 195)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "leave frame_begin")
	build_cursor_tree(r, false, false, true)
	cm_leave, fe_leave := frame_end(&r.ctx)
	testing.expect(t, cm_leave && fe_leave == nil, "leave frame commits")
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) > 0, "leaving the node damages the transition")
}

filler_ids := [20]string{
	"f00", "f01", "f02", "f03", "f04", "f05", "f06", "f07", "f08", "f09",
	"f10", "f11", "f12", "f13", "f14", "f15", "f16", "f17", "f18", "f19",
}

build_scroll_tree :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	scroll_area(&r.ctx, {id = "sc", grow = 1})
	column(&r.ctx, {id = "sc-content", gap = 4, pad = 8})
	_ = button(&r.ctx, "First", {id = "sc-first", align = .Start})
	for id in filler_ids {
		label(&r.ctx, "Filler row", {id = id, align = .Start})
	}
	end(&r.ctx)
	end(&r.ctx)
	end(&r.ctx)
}

scroll_frame :: proc(t: ^testing.T, r: ^Rig) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "scroll frame_begin")
	build_scroll_tree(r)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "scroll frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "scroll ack")
	}
}

build_split_cursor_tree :: proc(r: ^Rig, vertical: bool) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8, grow = 1})
	ratio := f32(0.5)
	_ = split_pane(&r.ctx, &ratio, {id = "split", vertical = vertical, grow = 1})
	column(&r.ctx, {id = "left", pad = 4})
	_ = button(&r.ctx, "B", {id = "pane-btn", align = .Start})
	end(&r.ctx)
	column(&r.ctx, {id = "right", pad = 4})
	label(&r.ctx, "R", {id = "pane-lab", align = .Start})
	end(&r.ctx)
	end(&r.ctx)
	end(&r.ctx)
}

split_cursor_frame :: proc(t: ^testing.T, r: ^Rig, vertical: bool) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "split cursor frame_begin")
	build_split_cursor_tree(r, vertical)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "split cursor frame committed")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "split cursor ack")
	}
}

@(test)
test_cursor_split_divider_resize :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	split_cursor_frame(t, r, false)
	div := split_divider_rect(&r.ctx, &r.ctx.nodes[find_id(&r.ctx, "split")])
	dx, dy := center_of(div)
	move_to(t, r, dx, dy)
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "horizontal divider hover is col-resize")
	bx, by := point_of(t, r, "pane-btn")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "button inside pane keeps hand, not resize")
	lx, ly := point_of(t, r, "pane-lab")
	move_to(t, r, lx, ly)
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "label inside pane is default, not resize")
	move_to(t, r, dx, dy)
	send_cursor(t, r, Event(Pointer_Down{x = dx, y = dy, button = 1, serial = 9}))
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "pressed divider is col-resize")
	move_to(t, r, bx, by)
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "drag over pane button keeps col-resize")
	move_to(t, r, 195, 195)
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "drag over blank keeps col-resize")
	send_cursor(t, r, Event(Pointer_Up{x = 195, y = 195, button = 1, serial = 9}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "release over blank is default")
	r2 := rig_make(t)
	defer rig_free(r2)
	split_cursor_frame(t, r2, true)
	div2 := split_divider_rect(&r2.ctx, &r2.ctx.nodes[find_id(&r2.ctx, "split")])
	vx, vy := center_of(div2)
	move_to(t, r2, vx, vy)
	testing.expect(t, cursor_kind(&r2.ctx) == .Row_Resize, "vertical divider hover is row-resize")
	bx2, by2 := point_of(t, r2, "pane-btn")
	move_to(t, r2, bx2, by2)
	testing.expect(t, cursor_kind(&r2.ctx) == .Pointer, "button inside vertical pane keeps hand")
	move_to(t, r2, vx, vy)
	send_cursor(t, r2, Event(Pointer_Down{x = vx, y = vy, button = 1, serial = 10}))
	testing.expect(t, cursor_kind(&r2.ctx) == .Row_Resize, "pressed vertical divider is row-resize")
	move_to(t, r2, bx2, by2)
	testing.expect(t, cursor_kind(&r2.ctx) == .Row_Resize, "vertical drag over pane button keeps row-resize")
	send_cursor(t, r2, Event(Pointer_Up{x = bx2, y = by2, button = 1, serial = 10}))
	testing.expect(t, cursor_kind(&r2.ctx) == .Pointer, "release over pane button restores hand")
}

@(test)
test_cursor_scroll_under_stationary_pointer :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	scroll_frame(t, r)
	fx, fy := point_of(t, r, "sc-first")
	move_to(t, r, fx, fy)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "first button is hand before scroll")
	send_cursor(t, r, Event(Pointer_Wheel{x = fx, y = fy, dy = 5000}))
	scroll_frame(t, r)
	first := find_id(&r.ctx, "sc-first")
	testing.expect(t, !rect_contains(rect_inter(r.ctx.nodes[first].c_rect, r.ctx.nodes[first].c_clip), fx, fy), "button scrolled away from the point")
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "scrolled stationary pointer lands on a label: default")
	send_cursor(t, r, Event(Pointer_Wheel{x = fx, y = fy, dy = -5000}))
	scroll_frame(t, r)
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "scrolling back under stationary pointer restores hand")
}
