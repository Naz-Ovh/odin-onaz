#+build !js
// Submenus (U9): keyboard open/close one level at a time,
// hover delay with input_tick, safe-triangle suppression,
// click-to-open parents, checkable toggle and radio groups.
package overlay

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"

sub_items := [3]Menu_Item{
	{label = "Leaf"},
	{label = "Parent"},
	{label = "Tail"},
}
sub_children := [2]Menu_Item{
	{label = "Child A"},
	{label = "Child B"},
}

sub_open :: proc(r: ^Rig, items: []Menu_Item) -> bool {
	open(&r.st, Config{kind = .Context_Menu, anchor = {20, 20, 0, 0}, menu_items = items})
	return draw_cfg(r, Config{kind = .Context_Menu, anchor = {20, 20, 0, 0}, menu_items = items})
}

@(test)
test_submenu_keyboard_open_escape_levels :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	sub_children[0].label = "Child A"
	sub_items[1].children = sub_children[:]
	sub_open(r, sub_items[:])
	// Highlight starts on Leaf (0); Down -> Parent (1).
	res := send_key(r, .Down)
	testing.expect(t, !res.closed && r.st.highlight == 1, "down to parent")
	res = send_key(r, .Right)
	testing.expect(t, !res.closed && r.st.sub_depth == 1, "arrow-right opens submenu")
	testing.expect(t, r.st.subs[0].highlight == 0, "submenu highlights first child")
	res = send_key(r, .Down)
	testing.expect(t, r.st.subs[0].highlight == 1, "down moves in submenu")
	res = send_key(r, .Escape)
	testing.expect(t, !res.closed && is_open(&r.st) && r.st.sub_depth == 0, "escape closes one level only")
	testing.expect(t, r.st.highlight == 1, "focus back on parent item")
	res = send_key(r, .Escape)
	testing.expect(t, res.closed && !res.accepted, "second escape dismisses")
}

@(test)
test_submenu_keyboard_activate_leaf_path :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	sub_items[1].children = sub_children[:]
	sub_open(r, sub_items[:])
	_ = send_key(r, .Down)
	_ = send_key(r, .Right)
	_ = send_key(r, .Down)
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted, "leaf activates")
	testing.expect(t, res.index == 1 && res.path_len == 2, "leaf index and path length")
	testing.expect(t, res.path[0] == 1 && res.path[1] == 1, "path is parent then leaf")
	// Arrow-left closes back out without activating.
	sub_open(r, sub_items[:])
	_ = send_key(r, .Down)
	_ = send_key(r, .Enter)
	testing.expect(t, r.st.sub_depth == 1, "enter on parent opens (no activation)")
	res = send_key(r, .Left)
	testing.expect(t, !res.closed && r.st.sub_depth == 0 && r.st.highlight == 1, "arrow-left closes to parent")
}

@(test)
test_submenu_hover_delay_and_safe_triangle :: proc(t: ^testing.T) {
	r := rig_make(t, 480, 240)
	defer rig_free(r)
	sub_items[1].children = sub_children[:]
	sub_open(r, sub_items[:])
	b := bounds(&r.st)
	testing.expect(t, b.w > 0, "root geometry drawn")
	row_h := r.st.row_h
	px := b.x + b.w/2
	py0 := r.st.row0.y + 2
	py1 := r.st.row0.y + row_h + 2
	// Hover the parent row: switch is scheduled, not immediate.
	input_tick(&r.st, 1000)
	_ = send_move(r, px, py1)
	testing.expect(t, r.st.sub_depth == 0 && r.st.pend_valid, "hover schedules, does not open instantly")
	input_tick(&r.st, 1100)
	testing.expect(t, r.st.sub_depth == 0, "before the delay elapses still closed")
	input_tick(&r.st, 1000 + SUBMENU_DELAY_MS + 1)
	testing.expect(t, r.st.sub_depth == 1, "after the delay the submenu opens")
	// Repaint so submenu geometry exists, then travel diagonally
	// from the parent toward the submenu corner over the Leaf
	// row: inside the safe triangle, nothing is scheduled.
	cfg := Config{kind = .Context_Menu, anchor = {20, 20, 0, 0}, menu_items = sub_items[:]}
	testing.expect(t, draw_cfg(r, cfg), "redraw with submenu")
	sb := r.st.subs[0].bounds
	testing.expect(t, sb.w > 0 && sb.x >= b.x + b.w - 4, "submenu sits right of parent")
	_ = send_move(r, px, py1) // back over parent (already open for it)
	// Diagonal into the Tail row near the root's right edge is
	// inside the safe triangle (apex at the parent, base the
	// submenu's left edge): no switch is scheduled.
	tail_y := r.st.row0.y + 2*row_h + 2
	_ = send_move(r, b.x + b.w - 6, tail_y)
	testing.expect(t, !r.st.pend_valid, "safe triangle suppresses the switch")
	_ = sb
	// Move clearly onto Leaf, outside the triangle: close is
	// scheduled and fires after the delay.
	_ = send_move(r, b.x + 4, py0)
	testing.expect(t, r.st.pend_valid, "sibling hover schedules close")
	input_tick(&r.st, r.st.last_tick_ms + SUBMENU_DELAY_MS + 1)
	testing.expect(t, r.st.sub_depth == 0, "delayed close returns to root")
}

@(test)
test_submenu_click_parent_opens_leaf_activates :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	sub_items[1].children = sub_children[:]
	sub_open(r, sub_items[:])
	b := bounds(&r.st)
	px := b.x + b.w/2
	py1 := r.st.row0.y + r.st.row_h + 2
	_ = input(&r.st, ui.Event(ui.Pointer_Down{x = px, y = py1, button = 1}))
	testing.expect(t, r.st.sub_depth == 1 && is_open(&r.st), "click on parent opens submenu")
	_ = input(&r.st, ui.Event(ui.Pointer_Up{x = px, y = py1, button = 1}))
	testing.expect(t, is_open(&r.st), "release on parent does not activate")
	// Click a child leaf: down arms, up activates with path.
	testing.expect(t, draw_cfg(r, Config{kind = .Context_Menu, anchor = {20, 20, 0, 0}, menu_items = sub_items[:]}), "redraw")
	sb := r.st.subs[0].bounds
	cx := sb.x + sb.w/2
	cy := r.st.subs[0].row0.y + 2
	_ = input(&r.st, ui.Event(ui.Pointer_Down{x = cx, y = cy, button = 1}))
	res := input(&r.st, ui.Event(ui.Pointer_Up{x = cx, y = cy, button = 1}))
	testing.expect(t, res.closed && res.accepted && res.path_len == 2 && res.path[1] == 0, "child click activates leaf")
}

@(test)
test_checkable_toggle_and_radio_group :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	items := [3]Menu_Item{
		{label = "Wrap", checkable = true, checked = false},
		{label = "Tabs", radio = true, group = 1, checked = true},
		{label = "Spaces", radio = true, group = 1, checked = false},
	}
	sub_open(r, items[:])
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.checked && items[0].checked, "checkable toggles on activation")
	sub_open(r, items[:])
	_ = send_key(r, .Down)
	_ = send_key(r, .Down)
	res = send_key(r, .Enter)
	testing.expect(t, res.closed && res.checked, "radio activates checked")
	testing.expect(t, items[2].checked && !items[1].checked, "radio group exclusivity")
	testing.expect(t, items[0].checked, "other group untouched")
	// Toggling the checkable back off.
	sub_open(r, items[:])
	res = send_key(r, .Enter)
	testing.expect(t, res.closed && !res.checked && !items[0].checked, "checkable toggles off")
}

@(test)
test_submenu_outside_click_dismisses_all :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	sub_items[1].children = sub_children[:]
	sub_open(r, sub_items[:])
	_ = send_key(r, .Down)
	_ = send_key(r, .Right)
	testing.expect(t, r.st.sub_depth == 1, "submenu open")
	res := input(&r.st, ui.Event(ui.Pointer_Down{x = 300, y = 220, button = 1}))
	testing.expect(t, res.closed && !res.accepted && r.st.sub_depth == 0, "outside click dismisses everything")
	_ = canvas.Rect{}
}
