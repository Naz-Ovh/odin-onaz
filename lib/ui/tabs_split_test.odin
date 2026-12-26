#+build !js
// Headless v1 tests: tabs, split_pane and icon_button
// layout, click/drag/keyboard, disabled, rollback and paint.
// Shared rig/helpers from ui_test.odin / toggle_radio_test.odin.
package ui

import "core:testing"
import "onaz:gfx/canvas"

TS_State :: struct {
	active:    int,
	new_active: int,
	changed:   bool,
	disabled:  bool,
	ratio:     f32,
	new_ratio: f32,
	ratio_changed: bool,
	vertical:  bool,
	min_first: i32,
	min_second: i32,
	icon_clicks: int,
	icon_kind: Button_Kind,
	icon_pressed: bool,
	icon_dis:  bool,
}

ts_tabs_frame :: proc(t: ^testing.T, r: ^Rig, st: ^TS_State) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "ts tabs begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	labels := [3]string{"One", "Two", "Three"}
	st.new_active, st.changed, _ = tabs(&r.ctx, "tabs", labels[:], st.active, {disabled = st.disabled, align = .Start})
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "ts tabs commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ts tabs ack")
	}
}

ts_split_frame :: proc(t: ^testing.T, r: ^Rig, st: ^TS_State) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "ts split begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8, grow = 1})
	st.new_ratio, st.ratio_changed, _ = split_pane(&r.ctx, "split", st.ratio, {vertical = st.vertical, min_first = st.min_first, min_second = st.min_second, grow = 1})
	_ = column(&r.ctx, "left", {pad = 4})
	_ = label(&r.ctx, "lt", "L")
	_ = end(&r.ctx)
	_ = column(&r.ctx, "right", {pad = 4})
	_ = label(&r.ctx, "rt", "R")
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "ts split commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ts split ack")
	}
}

ts_adopt_tabs :: proc(t: ^testing.T, r: ^Rig, st: ^TS_State) {
	ts_tabs_frame(t, r, st)
	if st.changed {
		st.active = st.new_active
	}
}

@(test)
test_v1_tabs_layout_and_click :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	ts_tabs_frame(t, r, &st)
	idx := find_id(&r.ctx, "tabs")
	testing.expect(t, idx >= 0, "tabs exist")
	rect := r.ctx.nodes[idx].c_rect
	// Segments: 18+20, 18+20, 30+20 and two 2px gaps = 130 wide, nominal 30 high.
	testing.expect(t, rect.w == 130 && rect.h == 30, "tabs bar sized to segments at nominal height")
	testing.expect(t, st.new_active == 0 && !st.changed, "idle tabs echo active 0")
	s0, ok0 := tabs_seg_rect(&r.ctx, &r.ctx.nodes[idx], 0)
	s1, ok1 := tabs_seg_rect(&r.ctx, &r.ctx.nodes[idx], 1)
	s2, ok2 := tabs_seg_rect(&r.ctx, &r.ctx.nodes[idx], 2)
	testing.expect(t, ok0 && ok1 && ok2, "three committed segments")
	testing.expect(t, s0.w == 38 && s1.w == 38 && s2.w == 50, "segment widths are text plus pad insets")
	testing.expect(t, s1.x == s0.x + s0.w + 2 && s2.x == s1.x + s1.w + 2, "segments sit 2px apart")
	n := &r.ctx.nodes[idx]
	testing.expect_value(t, tabs_at_x(&r.ctx, n, s0.x + s0.w - 1), 0)
	testing.expect_value(t, tabs_at_x(&r.ctx, n, s0.x + s0.w), -1)
	testing.expect_value(t, tabs_at_x(&r.ctx, n, s0.x + s0.w + 1), -1)
	testing.expect_value(t, tabs_at_x(&r.ctx, n, s1.x), 1)
	cx, cy := center_of(s2)
	click(t, r, cx, cy)
	ts_tabs_frame(t, r, &st)
	testing.expect(t, st.changed && st.new_active == 2, "clicking third tab switches")
	st.active = st.new_active
	ts_tabs_frame(t, r, &st)
	testing.expect(t, !st.changed && st.new_active == 2, "adopted tab stays without refiring")
	cx0, cy0 := center_of(s0)
	click(t, r, cx0, cy0)
	ts_adopt_tabs(t, r, &st)
	testing.expect(t, st.active == 0, "clicking first tab switches back")
	// Clicking the active tab again reports no change.
	click(t, r, cx0, cy0)
	ts_tabs_frame(t, r, &st)
	testing.expect(t, !st.changed && st.new_active == 0, "clicking active tab is a no-op change")
}

@(test)
test_v1_tabs_keyboard :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	ts_tabs_frame(t, r, &st)
	idx := find_id(&r.ctx, "tabs")
	testing.expect(t, v1_key(t, r, .Tab), "tab reaches tabs")
	testing.expect(t, r.ctx.focus_idx == idx, "tabs take keyboard focus")
	cases := [6]struct {
		code: Key_Code,
		want: int,
	}{{.Right, 1}, {.Right, 2}, {.Right, 0}, {.Left, 2}, {.Home, 0}, {.End, 2}}
	for c in cases {
		testing.expect(t, v1_key(t, r, c.code), "tabs navigation key handled")
		ts_adopt_tabs(t, r, &st)
		testing.expect(t, st.active == c.want, "tabs key switches selection (wrapping)")
	}
	testing.expect(t, v1_key(t, r, .Enter), "enter consumed on focused tabs")
	testing.expect(t, v1_key(t, r, .Space), "space consumed on focused tabs")
	ts_tabs_frame(t, r, &st)
	testing.expect(t, !st.changed && st.new_active == 2, "enter/space reaffirm without spurious change")
	testing.expect(t, !v1_key(t, r, .Up), "up does not drive horizontal tabs")
}

@(test)
test_v1_tabs_empty_clamp_disabled :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Empty labels: safe 0,false and a laid-out empty bar.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	empty: [0]string
	na, ch, err := tabs(&r.ctx, "tabs", empty[:], 5, {align = .Start})
	testing.expect(t, err == nil && na == 0 && !ch, "empty tabs safely return 0,false,nil")
	_ = end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "empty tabs frame commits")
	if context_needs_ack(&r.ctx) {
		_ = context_present_ack(&r.ctx, true)
	}
	st: TS_State
	st.active = 99
	ts_tabs_frame(t, r, &st)
	testing.expect(t, st.new_active == 2 && !st.changed, "active above range clamps to last tab")
	st.active = -4
	ts_tabs_frame(t, r, &st)
	testing.expect(t, st.new_active == 0 && !st.changed, "negative active clamps to first tab")
	// Disabled: click and keys do nothing, cursor stays default.
	st.disabled = true
	st.active = 0
	ts_tabs_frame(t, r, &st)
	idx := find_id(&r.ctx, "tabs")
	seg, _ := tabs_seg_rect(&r.ctx, &r.ctx.nodes[idx], 1)
	cx, cy := center_of(seg)
	click(t, r, cx, cy)
	ts_tabs_frame(t, r, &st)
	testing.expect(t, !st.changed && st.new_active == 0, "disabled tabs ignore clicks")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled tabs give default cursor")
	st.disabled = false
	ts_tabs_frame(t, r, &st)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "enabled tabs give pointer cursor on hover")
}

@(test)
test_v1_tabs_paint_indicator :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	st.active = 1
	ts_tabs_frame(t, r, &st)
	idx := find_id(&r.ctx, "tabs")
	n := &r.ctx.nodes[idx]
	seg1, _ := tabs_seg_rect(&r.ctx, n, 1)
	seg0, _ := tabs_seg_rect(&r.ctx, n, 0)
	by := n.c_rect.y + n.c_rect.h - 1
	testing.expect(t, px_at(r, seg1.x + seg1.w / 2, by) == u32(r.theme.accent), "active tab has 2px accent indicator at bottom")
	testing.expect(t, px_at(r, seg1.x + seg1.w / 2, by - 1) == u32(r.theme.accent), "indicator spans two pixel rows")
	testing.expect(t, px_at(r, seg0.x + seg0.w / 2, by) != u32(r.theme.accent), "inactive tab has no accent indicator")
}

@(test)
test_v1_split_layout_and_min_clamp :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	st.ratio = 0.5
	ts_split_frame(t, r, &st)
	split := r.ctx.nodes[find_id(&r.ctx, "split")]
	left := r.ctx.nodes[find_id(&r.ctx, "left")]
	right := r.ctx.nodes[find_id(&r.ctx, "right")]
	testing.expect(t, split.c_rect.w == 184 && split.c_rect.h == 184, "split grows to fill root content")
	// avail 184-6=178, half is 89; divider 6px between panes.
	testing.expect(t, left.c_rect.w == 89, "first pane takes ratio share of avail")
	testing.expect(t, right.c_rect.x == left.c_rect.x + 89 + 6, "second pane starts after divider strip")
	testing.expect(t, right.c_rect.w == 89, "second pane takes the remainder")
	div := split_divider_rect(&r.ctx, &split)
	testing.expect(t, div.w == 6 && div.x == left.c_rect.x + 89, "divider hit strip is 6px at the seam")
	testing.expect(t, px_at(r, div.x + 2, div.y + 10) == u32(r.theme.border), "1px hairline centred in divider")
	// Min-first clamps the first pane.
	st.min_first = 120
	st.min_second = 20
	ts_split_frame(t, r, &st)
	left2 := r.ctx.nodes[find_id(&r.ctx, "left")]
	testing.expect(t, left2.c_rect.w == 120, "min_first clamps first pane size")
	// Extreme ratio clamps to 0.95 of avail.
	st2: TS_State
	st2.ratio = 1
	st2.min_first = 120
	st2.min_second = 20
	ts_split_frame(t, r, &st2)
	left3 := r.ctx.nodes[find_id(&r.ctx, "left")]
	testing.expect(t, left3.c_rect.w == 158, "min_second caps first pane at avail-min_second")
}

@(test)
test_v1_split_drag :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	st.ratio = 0.5
	ts_split_frame(t, r, &st)
	idx := find_id(&r.ctx, "split")
	rect := r.ctx.nodes[idx].c_rect
	div := split_divider_rect(&r.ctx, &r.ctx.nodes[idx])
	dx, dy := center_of(div)
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = dx, y = dy, button = 1, serial = 3}))
	testing.expect(t, derr == nil, "split press dispatch")
	testing.expect(t, r.ctx.capture_idx == idx && r.ctx.nodes[idx].pressed, "divider press captures split")
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "captured split keeps col-resize cursor")
	// Drag to x=rect.x+60: ratio (60-3)/178 ~= 0.32.
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = rect.x + 60, y = dy, buttons = 1}))
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "dragging split keeps col-resize cursor off-handle")
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = rect.x + 60, y = dy, button = 1, serial = 3}))
	ts_split_frame(t, r, &st)
	testing.expect(t, st.ratio_changed, "drag reports ratio change")
	testing.expect(t, v1_approx(st.new_ratio, 0.3202), "drag maps pointer to clamped ratio")
	st.ratio = st.new_ratio
	ts_split_frame(t, r, &st)
	testing.expect(t, !st.ratio_changed, "adopted ratio does not refire")
	left := r.ctx.nodes[find_id(&r.ctx, "left")]
	testing.expect(t, left.c_rect.w == 57, "committed first pane follows dragged ratio")
	// Hovering the divider (no capture) shows the resize cursor.
	div2 := split_divider_rect(&r.ctx, &r.ctx.nodes[idx])
	hx, hy := center_of(div2)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = hx, y = hy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "divider hover gives col-resize cursor")
	// Inside a pane the child cursor shows, not resize.
	lx, ly := center_of(r.ctx.nodes[find_id(&r.ctx, "left")].c_rect)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = lx, y = ly}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "inside pane gives child cursor, not resize")
}

@(test)
test_v1_split_cursor_vertical_resize :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	st.ratio = 0.5
	st.vertical = true
	ts_split_frame(t, r, &st)
	idx := find_id(&r.ctx, "split")
	div := split_divider_rect(&r.ctx, &r.ctx.nodes[idx])
	dx, dy := center_of(div)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = dx, y = dy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Row_Resize, "vertical divider hover gives row-resize cursor")
	lx, ly := center_of(r.ctx.nodes[find_id(&r.ctx, "left")].c_rect)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = lx, y = ly}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "inside vertical pane gives child cursor, not resize")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = dx, y = dy}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = dx, y = dy, button = 1, serial = 4}))
	testing.expect(t, cursor_kind(&r.ctx) == .Row_Resize, "pressed vertical divider is row-resize")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = dx, y = div.y - 20, buttons = 1}))
	testing.expect(t, cursor_kind(&r.ctx) == .Row_Resize, "dragging vertical divider keeps row-resize off-handle")
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = dx, y = div.y - 20, button = 1, serial = 4}))
}

@(test)
test_v1_split_keyboard_vertical :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	st.ratio = 0.5
	st.vertical = true
	ts_split_frame(t, r, &st)
	top := r.ctx.nodes[find_id(&r.ctx, "left")]
	bot := r.ctx.nodes[find_id(&r.ctx, "right")]
	testing.expect(t, top.c_rect.h == 89 && bot.c_rect.y == top.c_rect.y + 89 + 6, "vertical split stacks panes with divider")
	idx := find_id(&r.ctx, "split")
	div := split_divider_rect(&r.ctx, &r.ctx.nodes[idx])
	dx, dy := center_of(div)
	click(t, r, dx, dy)
	testing.expect(t, r.ctx.focus_idx == idx, "clicking divider focuses split")
	testing.expect(t, v1_key(t, r, .Down), "down nudges vertical split")
	ts_split_frame(t, r, &st)
	testing.expect(t, st.ratio_changed && v1_approx(st.new_ratio, 0.55), "down nudges ratio by 0.05")
	st.ratio = st.new_ratio
	testing.expect(t, v1_key(t, r, .Up), "up nudges vertical split back")
	ts_split_frame(t, r, &st)
	testing.expect(t, st.ratio_changed && v1_approx(st.new_ratio, 0.5), "up nudges ratio back by 0.05")
	st.ratio = st.new_ratio
	testing.expect(t, !v1_key(t, r, .Right), "right does not drive vertical split")
	// Repeated nudges clamp at 0.95.
	for _ in 0..<12 {
		_ = v1_key(t, r, .Down)
		ts_split_frame(t, r, &st)
		if st.ratio_changed {
			st.ratio = st.new_ratio
		}
	}
	testing.expect(t, v1_approx(st.ratio, 0.95), "ratio clamps at 0.95")
}

@(test)
test_v1_split_keyboard_horizontal_clamp :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	st.ratio = 0.5
	st.min_first = 89
	ts_split_frame(t, r, &st)
	idx := find_id(&r.ctx, "split")
	div := split_divider_rect(&r.ctx, &r.ctx.nodes[idx])
	dx, dy := center_of(div)
	click(t, r, dx, dy)
	testing.expect(t, v1_key(t, r, .Left), "left handled at min boundary")
	ts_split_frame(t, r, &st)
	// avail 178, min 89 -> ratio floor 0.5; nudge cannot move.
	testing.expect(t, !st.ratio_changed && v1_approx(st.new_ratio, 0.5), "min bound blocks keyboard shrink")
	testing.expect(t, v1_key(t, r, .Right), "right handled")
	ts_split_frame(t, r, &st)
	testing.expect(t, v1_approx(st.new_ratio, 0.55), "right nudges horizontal split")
	testing.expect(t, !v1_key(t, r, .Down), "down does not drive horizontal split")
}

ts_icon_frame :: proc(t: ^testing.T, r: ^Rig, st: ^TS_State) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "ts icon begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_ = row(&r.ctx, "row", {gap = 4, pad = 0})
	clicked, _ := icon_button(&r.ctx, "ibtn", canvas.Icon.Settings, "Settings tips", {kind = st.icon_kind, pressed = st.icon_pressed, disabled = st.icon_dis, align = .Start})
	if clicked {
		st.icon_clicks += 1
	}
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "ts icon commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ts icon ack")
	}
}

@(test)
test_v1_icon_button_layout_click_keyboard :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	ts_icon_frame(t, r, &st)
	idx := find_id(&r.ctx, "ibtn")
	rect := r.ctx.nodes[idx].c_rect
	testing.expect(t, rect.w == 24 && rect.h == 24, "icon button is square 24x24 at 1x")
	testing.expect(t, r.ctx.nodes[idx].c_name == "Settings tips", "tooltip stored as accessible name")
	testing.expect(t, r.ctx.nodes[idx].c_icon == canvas.Icon.Settings, "icon glyph stored committed")
	cx, cy := center_of(rect)
	click(t, r, cx, cy)
	ts_icon_frame(t, r, &st)
	testing.expect(t, st.icon_clicks == 1, "click activates icon button once")
	ts_icon_frame(t, r, &st)
	testing.expect(t, st.icon_clicks == 1, "idle frame does not reactivates")
	testing.expect(t, v1_key(t, r, .Space), "space activates focused icon button")
	ts_icon_frame(t, r, &st)
	testing.expect(t, st.icon_clicks == 2, "space fired exactly once")
	testing.expect(t, v1_key(t, r, .Enter), "enter activates focused icon button")
	ts_icon_frame(t, r, &st)
	testing.expect(t, st.icon_clicks == 3, "enter fired exactly once")
}

@(test)
test_v1_icon_button_disabled_and_cursor :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	ts_icon_frame(t, r, &st)
	idx := find_id(&r.ctx, "ibtn")
	rect := r.ctx.nodes[idx].c_rect
	cx, cy := center_of(rect)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "enabled icon button hover is pointer")
	st.icon_dis = true
	ts_icon_frame(t, r, &st)
	click(t, r, cx, cy)
	ts_icon_frame(t, r, &st)
	testing.expect(t, st.icon_clicks == 0, "disabled icon button ignores clicks")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled icon button gives default cursor")
}

@(test)
test_v1_icon_button_paint_kinds :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	st.icon_kind = .Primary
	ts_icon_frame(t, r, &st)
	idx := find_id(&r.ctx, "ibtn")
	rect := r.ctx.nodes[idx].c_rect
	top_mid_x := rect.x + rect.w / 2
	testing.expect(t, px_at(r, top_mid_x, rect.y + 2) == u32(r.theme.accent), "primary icon fill is accent inside top edge")
	st.icon_kind = .Danger
	ts_icon_frame(t, r, &st)
	testing.expect(t, px_at(r, top_mid_x, rect.y) == u32(r.theme.danger_bg), "danger icon top edge is the danger fill")
	st.icon_kind = .Default
	st.icon_pressed = true
	ts_icon_frame(t, r, &st)
	testing.expect(t, px_at(r, rect.x + 12, rect.y + 3) == u32(r.theme.pressed), "pressed opts paint pressed fill")
	st.icon_pressed = false
	st.icon_kind = .Ghost
	ts_icon_frame(t, r, &st)
	testing.expect(t, px_at(r, top_mid_x, rect.y + 2) == u32(r.theme.surface), "ghost icon fill transparent over column surface")
}

@(test)
test_v1_tabs_split_rollback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: TS_State
	ts_tabs_frame(t, r, &st)
	idx := find_id(&r.ctx, "tabs")
	seg, _ := tabs_seg_rect(&r.ctx, &r.ctx.nodes[idx], 2)
	cx, cy := center_of(seg)
	click(t, r, cx, cy)
	// Bad frame after the click: pending selection must survive.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	labels := [3]string{"One", "Two", "Three"}
	_, _, _ = tabs(&r.ctx, "tabs", labels[:], st.active, {align = .Start})
	_ = label(&r.ctx, "dup", "A")
	testing.expect(t, label(&r.ctx, "dup", "B") == nil, "a repeated id is numbered")
	testing.expect(t, label(&r.ctx, "", "") == Ui_Error.Bad_Id, "an empty id fails the frame")
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, !committed && ferr != nil, "bad tabs frame rolls back")
	ts_tabs_frame(t, r, &st)
	testing.expect(t, st.changed && st.new_active == 2, "pending tab fires on next committed frame after rollback")
	// Split rollback likewise preserves a pending ratio.
	st.ratio = 0.5
	ts_split_frame(t, r, &st)
	sidx := find_id(&r.ctx, "split")
	srect := r.ctx.nodes[sidx].c_rect
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = srect.x + 92, y = srect.y + 5, button = 1, serial = 7}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = srect.x + 40, y = srect.y + 5, buttons = 1}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = srect.x + 40, y = srect.y + 5, button = 1, serial = 7}))
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	_ = column(&r.ctx, "root", {pad = 8})
	_, _, _ = split_pane(&r.ctx, "split", st.ratio, {grow = 1})
	_ = label(&r.ctx, "left", "L")
	_ = label(&r.ctx, "right", "R")
	_ = label(&r.ctx, "left", "Dup")
	_ = end(&r.ctx)
	committed2, ferr2 := frame_end(&r.ctx)
	testing.expect(t, !committed2 && ferr2 != nil, "bad split frame rolls back")
	ts_split_frame(t, r, &st)
	testing.expect(t, st.ratio_changed, "pending ratio fires after split rollback")
}

@(test)
test_v1_tabs_split_icon_partial_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	defer rig_free(a)
	b := rig_make(t)
	defer rig_free(b)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {gap = 4, pad = 8})
		labels := [3]string{"One", "Two", "Three"}
		_, _, _ = tabs(&r.ctx, "tabs", labels[:], 1, {align = .Start})
		_, _ = icon_button(&r.ctx, "ibtn", canvas.Icon.Search, "Find", {kind = .Primary, align = .Start})
		_, _, _ = split_pane(&r.ctx, "split", 0.4, {grow = 1})
		_ = label(&r.ctx, "left", "L")
		_ = label(&r.ctx, "right", "R")
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	rig_frame(t, a, draw)
	rig_frame(t, b, draw)
	testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
	draw(a)
	ca, ea := frame_end(&a.ctx)
	testing.expect(t, ca && ea == nil, "incremental tabs/split frame commits")
	if context_needs_ack(&a.ctx) {
		testing.expect(t, context_present_ack(&a.ctx, true) == nil)
	}
	for i in 0..<len(b.pixels) {
		b.pixels[i] = 0xDEADBEEF
	}
	testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil)
	testing.expect(t, context_damage_all(&b.ctx) == nil)
	draw(b)
	cb, eb := frame_end(&b.ctx)
	testing.expect(t, cb && eb == nil, "forced tabs/split frame commits")
	testing.expect(t, context_present_ack(&b.ctx, true) == nil)
	mismatch := 0
	for i in 0..<len(a.pixels) {
		if a.pixels[i] != b.pixels[i] {
			mismatch += 1
		}
	}
	testing.expect(t, mismatch == 0, "tabs/split/icon incremental pixels equal forced-full pixels")
}
