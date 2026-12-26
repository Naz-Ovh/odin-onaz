#+build !js
// ONZTABS tests: per-item icons on tabs/segmented (measure,
// paint, click), underline styles (active bar top/bottom),
// WAI-ARIA arrow navigation on an icon+underline strip, and
// the a11y Tab/Selected exposure with icons present. Shared
// rig/helpers from ui_test.odin and tabs_split_test.odin.
package ui

import "core:testing"
import "onaz:gfx/canvas"

onztabs_labels := [3]string{"One", "Two", "Three"}

onztabs_app_points := [2][2]f32{{4, 4}, {20, 20}}
onztabs_app_subs := [1]canvas.Path_Subpath{{points = onztabs_app_points[:]}}
onztabs_app_icon := App_Icon{subpaths = onztabs_app_subs[:]}

onztabs_icons := [3]Icon_Ref{
	{builtin = .Files, has_builtin = true},
	{},
	{app = &onztabs_app_icon},
}

draw_onztabs_icons :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	na, ch, _ := tabs(&r.ctx, "tabs", onztabs_labels[:], r.step, {align = .Start, icons = onztabs_icons[:]})
	if ch {
		r.step = na
	}
	_ = end(&r.ctx)
}

draw_onztabs_top :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	na, ch, _ := tabs(&r.ctx, "tabs", onztabs_labels[:], r.step, {align = .Start, tab_style = .Underline_Top, icons = onztabs_icons[:]})
	if ch {
		r.step = na
	}
	_ = end(&r.ctx)
}

draw_onztabs_bottom :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	na, ch, _ := tabs(&r.ctx, "tabs", onztabs_labels[:], r.step, {align = .Start, tab_style = .Underline_Bottom, icons = onztabs_icons[:]})
	if ch {
		r.step = na
	}
	_ = end(&r.ctx)
}

draw_onztabs_seg :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {pad = 8})
	na, ch, _ := segmented(&r.ctx, "seg", onztabs_labels[:], r.step, {align = .Start, icons = onztabs_icons[:]})
	if ch {
		r.step = na
	}
	_ = end(&r.ctx)
}

// onztabs_icon_pixels counts non-background pixels in the
// icon box of one segment (x = seg.x+pad for tabs).
onztabs_icon_pixels :: proc(r: ^Rig, seg: canvas.Rect, pad: i32) -> i32 {
	count: i32 = 0
	size := scale_px(&r.ctx, TAB_ICON_SIZE)
	iy := seg.y + max(0, (seg.h-size) / 2)
	for y in iy ..< iy + size {
		for x in seg.x + pad ..< seg.x + pad + size {
			if px_at(r, x, y) != u32(r.theme.bg) && px_at(r, x, y) != u32(r.theme.surface) {
				count += 1
			}
		}
	}
	return count
}

@(test)
test_onztabs_icon_measure_paint_click :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, draw_onztabs_icons)
	idx := find_id(&r.ctx, "tabs")
	testing.expect(t, idx >= 0, "icon tabs exist")
	n := &r.ctx.nodes[idx]
	slot := icon_slot_w(&r.ctx, onztabs_icons[0], TAB_ICON_SIZE)
	testing.expect(t, slot == 24, "icon slot is 16px glyph plus theme gap")
	// Plain segments are 38/38/50 (text+pad, see v1 tabs test);
	// items 0 and 2 gain one slot each, item 1 stays label-only.
	s0, _ := tabs_seg_rect(&r.ctx, n, 0)
	s1, _ := tabs_seg_rect(&r.ctx, n, 1)
	s2, _ := tabs_seg_rect(&r.ctx, n, 2)
	testing.expect(t, s0.w == 38+slot && s1.w == 38 && s2.w == 50+slot, "icon slots widen only their segments")
	testing.expect(t, n.c_rect.w == s0.w+s1.w+s2.w+2*2, "tabs bar width sums icon segments and gaps")
	// The committed pack round-trips built-in and app refs.
	testing.expect(t, tab_icon_at(n.c_ph, 0) == onztabs_icons[0], "built-in icon ref committed")
	testing.expect(t, icon_ref_empty(tab_icon_at(n.c_ph, 1)), "empty icon ref stays empty")
	testing.expect(t, tab_icon_at(n.c_ph, 2).app == &onztabs_app_icon, "app icon ref pointer committed")
	// Painted: glyph strokes land in the icon box of seg 0.
	testing.expect(t, onztabs_icon_pixels(r, s0, 8) > 0, "tab icon painted in its slot")
	// Clicking the third segment (icon included) switches.
	cx, cy := center_of(s2)
	click(t, r, cx, cy)
	rig_frame(t, r, draw_onztabs_icons)
	testing.expect(t, r.step == 2, "clicking icon tab switches selection")
}

@(test)
test_onztabs_underline_bar_position :: proc(t: ^testing.T) {
	// Underline_Top: accent bar on the top edge rows only.
	r := rig_make(t)
	defer rig_free(r)
	r.step = 1
	rig_frame(t, r, draw_onztabs_top)
	n := &r.ctx.nodes[find_id(&r.ctx, "tabs")]
	seg1, _ := tabs_seg_rect(&r.ctx, n, 1)
	mx := seg1.x + seg1.w / 2
	accent := u32(r.theme.accent)
	testing.expect(t, px_at(r, mx, n.c_rect.y) == accent, "underline-top bar paints the top row")
	testing.expect(t, px_at(r, mx, n.c_rect.y+1) == accent, "underline-top bar spans two rows")
	by := n.c_rect.y + n.c_rect.h - 1
	testing.expect(t, px_at(r, mx, by) != accent, "underline-top has no bottom bar")
	// Underline_Bottom: accent bar on the bottom edge rows only.
	r2 := rig_make(t)
	defer rig_free(r2)
	r2.step = 1
	rig_frame(t, r2, draw_onztabs_bottom)
	n2 := &r2.ctx.nodes[find_id(&r2.ctx, "tabs")]
	seg1b, _ := tabs_seg_rect(&r2.ctx, n2, 1)
	mx2 := seg1b.x + seg1b.w / 2
	testing.expect(t, px_at(r2, mx2, n2.c_rect.y+n2.c_rect.h-1) == accent, "underline-bottom bar paints the bottom row")
	testing.expect(t, px_at(r2, mx2, n2.c_rect.y+n2.c_rect.h-2) == accent, "underline-bottom bar spans two rows")
	testing.expect(t, px_at(r2, mx2, n2.c_rect.y) != accent, "underline-bottom has no top bar")
}

@(test)
test_onztabs_arrow_navigation :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, draw_onztabs_top)
	testing.expect(t, v1_key(t, r, .Tab), "tab reaches icon underline tabs")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "tabs"), "tabs take keyboard focus")
	cases := [6]struct {
		code: Key_Code,
		want: int,
	}{{.Right, 1}, {.Right, 2}, {.Right, 0}, {.Left, 2}, {.Home, 0}, {.End, 2}}
	for c in cases {
		testing.expect(t, v1_key(t, r, c.code), "arrow/home/end handled on icon tabs")
		rig_frame(t, r, draw_onztabs_top)
		testing.expect(t, r.step == c.want, "arrow navigation wraps between icon tabs")
	}
}

@(test)
test_onztabs_segmented_icons :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, draw_onztabs_seg)
	idx := find_id(&r.ctx, "seg")
	testing.expect(t, idx >= 0, "icon segmented exists")
	n := &r.ctx.nodes[idx]
	slot := icon_slot_w(&r.ctx, onztabs_icons[0], TAB_ICON_SIZE)
	// Plain segments are 3*6/3*6/5*6 text + 2*9 pad =
	// 36/36/48 wide; the track adds 1px pads and 1px gaps:
	// 124 plain, +2 slots.
	testing.expect(t, n.c_rect.h == 24, "segmented height unchanged with icons")
	// The column stretches the node box; pref_w is the measure.
	testing.expect(t, n.pref_w == 124 + 2*slot, "segmented width gains one slot per icon")
	s0, _ := segm_seg_rect(&r.ctx, n, 0)
	s1, _ := segm_seg_rect(&r.ctx, n, 1)
	s2, _ := segm_seg_rect(&r.ctx, n, 2)
	testing.expect(t, s0.w == 36+slot && s1.w == 36 && s2.w == 48+slot, "segmented icon slots widen only their segments")
	testing.expect(t, tab_icon_at(n.c_ph, 2).app == &onztabs_app_icon, "segmented app icon ref committed")
	testing.expect(t, onztabs_icon_pixels(r, s0, 11) > 0, "segmented icon painted in its slot")
	cx, cy := center_of(s2)
	click(t, r, cx, cy)
	rig_frame(t, r, draw_onztabs_seg)
	testing.expect(t, r.step == 2, "clicking icon segment switches selection")
}

draw_onztabs_a11y :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	na, ch, _ := tabs(&r.ctx, "tabs", onztabs_labels[:], r.step, {align = .Start, tab_style = .Underline_Top, icons = onztabs_icons[:]})
	if ch {
		r.step = na
	}
	_, _, _ = segmented(&r.ctx, "seg", onztabs_labels[:], r.step, {align = .Start, icons = onztabs_icons[:]})
	_ = end(&r.ctx)
}

@(test)
test_onztabs_a11y_tab_selected :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	r.step = 1
	a11y_frame(t, r, draw_onztabs_a11y)
	tabs_e, ok := a11y_by_widget(&r.ctx, "tabs")
	testing.expect(t, ok && tabs_e.role == .Tab_List, "icon tabs expose Tab_List")
	testing.expect_value(t, tabs_e.child_count, i32(3))
	tab0, ok0 := a11y_child_at(&r.ctx, tabs_e.id, 0)
	tab1, _ := a11y_child_at(&r.ctx, tabs_e.id, 1)
	tab2, _ := a11y_child_at(&r.ctx, tabs_e.id, 2)
	testing.expect(t, ok0 && tab0.role == .Tab && tab1.role == .Tab && tab2.role == .Tab, "icon tabs expose Tab roles")
	testing.expect(t, tab0.name == "One" && tab1.name == "Two", "tab names are the labels")
	testing.expect(t, .Selected not_in tab0.states && .Selected in tab1.states && .Selected not_in tab2.states, "only the active icon tab is Selected")
	seg1, _ := tabs_seg_rect(&r.ctx, &r.ctx.nodes[find_id(&r.ctx, "tabs")], 1)
	testing.expect(t, tab1.bounds.w == seg1.w, "a11y tab bounds include the icon slot geometry")
	seg_e, sok := a11y_by_widget(&r.ctx, "seg")
	testing.expect(t, sok && seg_e.role == .Tab_List, "icon segmented exposes Tab_List")
	seg1e, _ := a11y_child_at(&r.ctx, seg_e.id, 1)
	testing.expect(t, seg1e.role == .Tab && .Selected in seg1e.states, "active icon segment is a Selected Tab")
}