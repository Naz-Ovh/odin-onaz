#+build !js
// Headless tests for loading animations, the waiting button
// and the drag-and-drop file picker (loading_picker.odin).
package ui

import "core:testing"
import "onaz:gfx/canvas"

lp_begin :: proc(t: ^testing.T, r: ^Rig) {
	err := frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000)
	testing.expect(t, err == nil, "lp frame_begin")
}

lp_end :: proc(t: ^testing.T, r: ^Rig) {
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "lp frame_end")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "lp ack")
	}
}

lp_frame_spinner :: proc(t: ^testing.T, r: ^Rig, kind: Loading_Kind, phase: f32, size: i32, label: string) {
	lp_begin(t, r)
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_ = spinner(&r.ctx, "sp", phase, {kind = kind, size = size, label = label})
	_ = end(&r.ctx)
	lp_end(t, r)
}

lp_frame_button :: proc(t: ^testing.T, r: ^Rig, loading: bool, kind: Loading_Kind, phase: f32, loading_label: string) -> bool {
	lp_begin(t, r)
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	clicked, _ := button(&r.ctx, "btn", "Save", {kind = .Primary, loading = loading, loading_kind = kind, loading_label = loading_label, loading_phase = phase})
	_ = end(&r.ctx)
	lp_end(t, r)
	return clicked
}

lp_frame_picker :: proc(t: ^testing.T, r: ^Rig, selected: string, disabled: bool) -> File_Picker_Result {
	lp_begin(t, r)
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	res, _ := file_picker(&r.ctx, "pick", selected, {placeholder = "Drop file here", accept = ".png", disabled = disabled})
	_ = end(&r.ctx)
	lp_end(t, r)
	return res
}

lp_snapshot :: proc(r: ^Rig, rect: canvas.Rect) -> []u32 {
	out := make([]u32, max(0, rect.w * rect.h))
	for yy in 0..<rect.h {
		for xx in 0..<rect.w {
			x := rect.x + xx
			y := rect.y + yy
			if x >= 0 && x < 200 && y >= 0 && y < 200 {
				out[yy * rect.w + xx] = r.pixels[y * 200 + x]
			}
		}
	}
	return out
}

lp_snaps_equal :: proc(a: []u32, b: []u32) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0..<len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

lp_count_non_bg :: proc(r: ^Rig, rect: canvas.Rect) -> int {
	bg := u32(r.theme.bg)
	n := 0
	for yy in 0..<rect.h {
		for xx in 0..<rect.w {
			x := rect.x + xx
			y := rect.y + yy
			if x >= 0 && x < 200 && y >= 0 && y < 200 && r.pixels[y * 200 + x] != bg {
				n += 1
			}
		}
	}
	return n
}

@(test)
test_loading_kinds_draw_distinct :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	kinds := [3]Loading_Kind{.Spinner, .Dots, .Pulse}
	phases := [3]f32{0.0, 0.33, 0.66}
	for pi in 0..<3 {
		lp_frame_spinner(t, r, kinds[pi], phases[pi], 32, "")
		idx := find_id(&r.ctx, "sp")
		testing.expect(t, idx >= 0, "spinner exists")
		rect := r.ctx.nodes[idx].c_rect
		testing.expect(t, rect.w > 0 && rect.h > 0, "spinner rect")
		testing.expect(t, lp_count_non_bg(r, rect) > 0, "spinner paints pixels")
	}
	// Distinct across kinds at the same phase (0.0).
	base_snaps: [3][]u32
	for kk in 0..<3 {
		lp_frame_spinner(t, r, kinds[kk], 0.0, 32, "")
		base_snaps[kk] = lp_snapshot(r, r.ctx.nodes[find_id(&r.ctx, "sp")].c_rect)
	}
	testing.expect(t, !lp_snaps_equal(base_snaps[0], base_snaps[1]), "spinner != dots at phase 0")
	testing.expect(t, !lp_snaps_equal(base_snaps[0], base_snaps[2]), "spinner != pulse at phase 0")
	testing.expect(t, !lp_snaps_equal(base_snaps[1], base_snaps[2]), "dots != pulse at phase 0")
	// Distinct across phases for every kind.
	for kk in 0..<3 {
		lp_frame_spinner(t, r, kinds[kk], 0.33, 32, "")
		s33 := lp_snapshot(r, r.ctx.nodes[find_id(&r.ctx, "sp")].c_rect)
		testing.expect(t, !lp_snaps_equal(base_snaps[kk], s33), "phase 0.33 differs from 0")
		testing.expect(t, lp_count_non_bg(r, r.ctx.nodes[find_id(&r.ctx, "sp")].c_rect) > 0, "phase 0.33 paints")
		lp_frame_spinner(t, r, kinds[kk], 0.66, 32, "")
		s66 := lp_snapshot(r, r.ctx.nodes[find_id(&r.ctx, "sp")].c_rect)
		testing.expect(t, !lp_snaps_equal(base_snaps[kk], s66), "phase 0.66 differs from 0")
		testing.expect(t, !lp_snaps_equal(s33, s66), "phase 0.66 differs from 0.33")
		// Wrapping: phase 1.0 paints like phase 0.0.
		lp_frame_spinner(t, r, kinds[kk], 1.0, 32, "")
		s10 := lp_snapshot(r, r.ctx.nodes[find_id(&r.ctx, "sp")].c_rect)
		testing.expect(t, lp_snaps_equal(base_snaps[kk], s10), "phase 1.0 wraps to 0.0")
		delete(s33)
		delete(s66)
		delete(s10)
	}
	for kk in 0..<3 {
		delete(base_snaps[kk])
	}
}

@(test)
test_spinner_defaults_and_label :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	lp_frame_spinner(t, r, .Dots, 0.25, 0, "Working")
	idx := find_id(&r.ctx, "sp")
	testing.expect(t, idx >= 0)
	testing.expect(t, r.ctx.nodes[idx].c_size == 16, "size <= 0 defaults to 16")
	rect := r.ctx.nodes[idx].c_rect
	testing.expect(t, lp_count_non_bg(r, rect) > 4, "labelled spinner paints")
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "spinner cursor default")
}

@(test)
test_button_loading_blocks_input :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, !lp_frame_button(t, r, true, .Dots, 0.33, "Saving"), "no click while loading frame 1")
	idx := find_id(&r.ctx, "btn")
	testing.expect(t, idx >= 0)
	rect := r.ctx.nodes[idx].c_rect
	cx, cy := center_of(rect)
	// Cursor is Default over a loading button.
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "loading button cursor default")
	// Click (down+up) is swallowed: no press, no activation.
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1, serial = 7}))
	testing.expect(t, !r.ctx.nodes[idx].pressed, "loading button never pressed")
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = cx, y = cy, button = 1, serial = 7}))
	testing.expect(t, !lp_frame_button(t, r, true, .Dots, 0.33, "Saving"), "click blocked while loading")
	// Enter/Space while focused cannot submit either.
	_, _ = dispatch(&r.ctx, Event(Key{code = .Enter, down = true}))
	testing.expect(t, !lp_frame_button(t, r, true, .Pulse, 0.5, "Saving"), "Enter blocked while loading")
	_, _ = dispatch(&r.ctx, Event(Key{code = .Space, down = true}))
	testing.expect(t, !lp_frame_button(t, r, true, .Pulse, 0.5, "Saving"), "Space blocked while loading")
	// Clearing loading_label falls back to the button label.
	testing.expect(t, !lp_frame_button(t, r, true, .Spinner, 0.1, ""), "loading label fallback commits")
	// Animation paints differently at a later phase.
	s1 := lp_snapshot(r, rect)
	defer delete(s1)
	_ = lp_frame_button(t, r, true, .Spinner, 0.6, "")
	s2 := lp_snapshot(r, r.ctx.nodes[idx].c_rect)
	defer delete(s2)
	testing.expect(t, !lp_snaps_equal(s1, s2), "loading animation moves with phase")
	// Once loading clears, clicks work again.
	_ = lp_frame_button(t, r, false, .Spinner, 0, "")
	rect2 := r.ctx.nodes[idx].c_rect
	cx2, cy2 := center_of(rect2)
	click(t, r, cx2, cy2)
	testing.expect(t, lp_frame_button(t, r, false, .Spinner, 0, ""), "click works after loading clears")
	// And keyboard activation resumes.
	_, _ = dispatch(&r.ctx, Event(Key{code = .Enter, down = true}))
	testing.expect(t, lp_frame_button(t, r, false, .Spinner, 0, ""), "Enter works after loading clears")
}

@(test)
test_file_picker_drop_browse_clear :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	res0 := lp_frame_picker(t, r, "", false)
	testing.expect(t, !res0.browse_clicked && !res0.cleared && !res0.dropped, "idle picker")
	idx := find_id(&r.ctx, "pick")
	testing.expect(t, idx >= 0, "picker exists")
	rect := r.ctx.nodes[idx].c_rect
	testing.expect(t, rect.w > 40 && rect.h > 0, "picker rect sized")
	cx, cy := center_of(rect)
	plain := lp_snapshot(r, rect)
	defer delete(plain)
	// Drop hover highlights.
	hovered, _ := dispatch(&r.ctx, Event(Drop_Hover{x = cx, y = cy}))
	testing.expect(t, hovered, "drop hover consumed over picker")
	testing.expect(t, r.ctx.nodes[idx].c_value, "drag-over latched")
	_ = lp_frame_picker(t, r, "", false)
	hi := lp_snapshot(r, rect)
	defer delete(hi)
	testing.expect(t, !lp_snaps_equal(plain, hi), "drag-over highlight paints differently")
	// Drop leave clears it.
	_, _ = dispatch(&r.ctx, Event(Drop_Leave{}))
	testing.expect(t, !r.ctx.nodes[idx].c_value, "drop leave clears drag-over")
	// A real drop delivers the path on the next build.
	dropped_ok, _ := dispatch(&r.ctx, Event(File_Drop{x = cx, y = cy, path = "/tmp/photo.png"}))
	testing.expect(t, dropped_ok, "file drop consumed")
	res := lp_frame_picker(t, r, "", false)
	testing.expect(t, res.dropped, "dropped fires")
	testing.expect(t, res.dropped_path == "/tmp/photo.png", "dropped path delivered")
	buf: [256]u8
	copy(buf[:], transmute([]u8)res.dropped_path)
	selected := string(buf[:len(res.dropped_path)])
	_ = lp_frame_picker(t, r, selected, false)
	testing.expect(t, r.ctx.nodes[idx].c_text == selected, "picker shows adopted path next frame")
	// Clicking the clear strip (right edge) clears.
	click(t, r, rect.x + rect.w - 3, cy)
	res_c := lp_frame_picker(t, r, selected, false)
	testing.expect(t, res_c.cleared, "clear strip clears")
	// Clicking elsewhere browses.
	_ = lp_frame_picker(t, r, "", false)
	click(t, r, cx, cy)
	res_b := lp_frame_picker(t, r, "", false)
	testing.expect(t, res_b.browse_clicked, "click browses")
	// Enter while focused browses too (Tab focuses the picker).
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	_, _ = dispatch(&r.ctx, Event(Key{code = .Enter, down = true}))
	res_k := lp_frame_picker(t, r, "", false)
	testing.expect(t, res_k.browse_clicked, "Enter browses while focused")
}

@(test)
test_file_picker_disabled_ignores :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	_ = lp_frame_picker(t, r, "", true)
	idx := find_id(&r.ctx, "pick")
	testing.expect(t, idx >= 0)
	rect := r.ctx.nodes[idx].c_rect
	cx, cy := center_of(rect)
	hovered, _ := dispatch(&r.ctx, Event(Drop_Hover{x = cx, y = cy}))
	testing.expect(t, !hovered && !r.ctx.nodes[idx].c_value, "disabled ignores hover")
	dropped_ok, _ := dispatch(&r.ctx, Event(File_Drop{x = cx, y = cy, path = "/tmp/x.png"}))
	testing.expect(t, !dropped_ok, "disabled ignores drop")
	click(t, r, cx, cy)
	res := lp_frame_picker(t, r, "", true)
	testing.expect(t, !res.dropped && !res.browse_clicked && !res.cleared, "disabled picker inert")
}

@(test)
test_file_picker_drop_rollback_safe :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	_ = lp_frame_picker(t, r, "", false)
	idx := find_id(&r.ctx, "pick")
	rect := r.ctx.nodes[idx].c_rect
	cx, cy := center_of(rect)
	_, _ = dispatch(&r.ctx, Event(File_Drop{x = cx, y = cy, path = "/tmp/keep.png"}))
	// A failed frame rolls back; the drop latch must survive.
	lp_begin(t, r)
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	res1, _ := file_picker(&r.ctx, "pick", "", {})
	testing.expect(t, res1.dropped && res1.dropped_path == "/tmp/keep.png", "provisional drop before rollback")
	_, _ = button(&r.ctx, "dup", "A")
	_, berr := button(&r.ctx, "dup", "B")
	testing.expect(t, berr == nil, "a repeated id is numbered")
	testing.expect(t, label(&r.ctx, "", "") == Ui_Error.Bad_Id, "an empty id fails the frame")
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, !committed && ferr != nil, "failed frame rolls back")
	res2 := lp_frame_picker(t, r, "", false)
	testing.expect(t, res2.dropped && res2.dropped_path == "/tmp/keep.png", "drop survives rollback")
	// Consumed exactly once after the successful commit.
	res3 := lp_frame_picker(t, r, "", false)
	testing.expect(t, !res3.dropped, "drop consumed once")
}
