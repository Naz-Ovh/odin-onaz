#+build !js
// Context_Menu placement and rich Menu_Item tests (disabled /
// separator / shortcut rows). Shares the rig and fakes in
// overlay_test.odin (same package).
package overlay

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"

rich_items := [5]Menu_Item{
	{label = "Alpha", shortcut = "Ctrl+A"},
	{label = "Beta", shortcut = "Ctrl+B", disabled = true},
	{separator = true},
	{label = "Gamma", shortcut = "Ctrl+G"},
	{label = "Delta"},
}

rich_cfg :: proc(kind: Kind, selected: int) -> Config {
	return Config{kind = kind, anchor = {20, 20, 120, 24}, menu_items = rich_items[:], selected = selected}
}

rich_row_y :: proc(r: ^Rig, idx: int) -> i32 {
	cy := r.st.row0.y
	for i in r.st.scroll_off..<idx {
		cy += row_height_at(&r.st, i)
	}
	return cy
}

rich_row_center :: proc(r: ^Rig, idx: int) -> (i32, i32) {
	rh := row_height_at(&r.st, idx)
	return r.st.row0.x + r.st.row0.w / 2, rich_row_y(r, idx) + rh / 2
}

rich_row_rect :: proc(r: ^Rig, idx: int) -> canvas.Rect {
	return {r.st.row0.x, rich_row_y(r, idx), r.st.row0.w, row_height_at(&r.st, idx)}
}

@(test)
test_context_menu_placement :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{kind = .Context_Menu, anchor = {50, 40, 0, 0}, items = menu_items[:]}
	open(&r.st, cfg)
	testing.expect(t, draw_cfg(r, cfg), "context menu draws")
	b := bounds(&r.st)
	testing.expect(t, b.x == 50 && b.y == 40, "context menu at pointer point, no gap")
	testing.expect(t, b.h == 4 * 24 + 2, "context menu height from items fallback")
	// Right-edge flip only.
	cfg.anchor = {300, 40, 0, 0}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b = bounds(&r.st)
	testing.expect(t, b.x + b.w == 300 && b.y == 40, "right overflow flips left of anchor.x")
	// Bottom-edge flip only.
	cfg.anchor = {50, 230, 0, 0}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b = bounds(&r.st)
	testing.expect(t, b.x == 50 && b.y + b.h == 230, "bottom overflow flips above anchor.y")
	// Bottom-right corner flips left and up.
	cfg.anchor = {310, 230, 0, 0}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b = bounds(&r.st)
	testing.expect(t, b.x + b.w == 310 && b.y + b.h == 230, "corner flips left and up")
	testing.expect(t, b.x >= EDGE_MARGIN && b.y >= EDGE_MARGIN, "flipped menu inside margins")
	// Near top-left the edge margin clamps instead of leaking off-canvas.
	cfg.anchor = {2, 2, 0, 0}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b = bounds(&r.st)
	testing.expect(t, b.x == EDGE_MARGIN && b.y == EDGE_MARGIN, "context menu clamped to edge margin")
}

@(test)
test_context_menu_rich_activation :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := rich_cfg(.Context_Menu, 0)
	cfg.anchor = {60, 50, 0, 0}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	testing.expect(t, b.x == 60 && b.y == 50, "rich context menu at pointer")
	testing.expect(t, b.h == (24 + 24 + SEPARATOR_HEIGHT + 24 + 24) + 2, "rich height counts compact separator")
	_ = send_key(r, .Down)
	testing.expect(t, r.st.highlight == 3, "Down skips disabled and separator")
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted && res.index == 3, "context Enter returns menu_items index")
	// Pointer activation of the same row.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	x3, y3 := rich_row_center(r, 3)
	_ = send_down(r, x3, y3)
	res = send_up(r, x3, y3)
	testing.expect(t, res.closed && res.accepted && res.index == 3, "context click returns menu_items index")
}

@(test)
test_rich_keyboard_skips :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := rich_cfg(.Dropdown, 0)
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.highlight == 0, "starts on first selectable")
	_ = send_key(r, .Down)
	testing.expect(t, r.st.highlight == 3, "Down skips disabled Beta and separator")
	_ = send_key(r, .Down)
	testing.expect(t, r.st.highlight == 4, "Down reaches Delta")
	_ = send_key(r, .Down)
	testing.expect(t, r.st.highlight == 0, "Down wraps to first selectable")
	_ = send_key(r, .Up)
	testing.expect(t, r.st.highlight == 4, "Up wraps to last selectable")
	_ = send_key(r, .Home)
	testing.expect(t, r.st.highlight == 0, "Home goes to first selectable")
	_ = send_key(r, .End)
	testing.expect(t, r.st.highlight == 4, "End goes to last selectable")
	_ = send_key(r, .Tab, true)
	testing.expect(t, r.st.highlight == 3, "Shift+Tab steps back over selectable rows")
	_ = send_key(r, .Tab)
	testing.expect(t, r.st.highlight == 4, "Tab steps forward")
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted && res.index == 4, "Enter accepts last selectable")
	// Selected pointing at disabled/separator lands on the next selectable.
	open(&r.st, rich_cfg(.Dropdown, 1))
	testing.expect(t, r.st.highlight == 3, "disabled selected moves forward to Gamma")
	open(&r.st, rich_cfg(.Dropdown, 2))
	testing.expect(t, r.st.highlight == 3, "separator selected moves forward to Gamma")
	// Trailing ineligible rows: nearest falls back backwards.
	tail := [3]Menu_Item{{label = "Only"}, {separator = true}, {label = "Nope", disabled = true}}
	tail_cfg := Config{kind = .Dropdown, anchor = {20, 20, 120, 24}, menu_items = tail[:], selected = 2}
	open(&r.st, tail_cfg)
	testing.expect(t, r.st.highlight == 0, "no forward selectable falls back to Only")
	close(&r.st)
}

@(test)
test_rich_pointer_cursor_ignores :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := rich_cfg(.Dropdown, 0)
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	// Disabled row: no hover, no highlight move, default cursor, no fill.
	x1, y1 := rich_row_center(r, 1)
	_ = send_move(r, x1, y1)
	testing.expect(t, r.st.hover_item == -1 && r.st.highlight == 0, "hover ignores disabled row")
	testing.expect(t, cursor_kind(&r.st) == ui.Cursor_Kind.Default, "cursor default over disabled")
	testing.expect(t, px_at(r, r.st.row0.x + 2, y1) == u32(r.th.surface), "disabled row has no hover fill")
	// Separator row: same ignoring.
	x2, y2 := rich_row_center(r, 2)
	_ = send_move(r, x2, y2)
	testing.expect(t, r.st.hover_item == -1 && r.st.highlight == 0, "hover ignores separator")
	testing.expect(t, cursor_kind(&r.st) == ui.Cursor_Kind.Default, "cursor default over separator")
	// Enabled row: pointer cursor and highlight follows.
	x3, y3 := rich_row_center(r, 3)
	_ = send_move(r, x3, y3)
	testing.expect(t, cursor_kind(&r.st) == ui.Cursor_Kind.Pointer, "cursor pointer over enabled row")
	testing.expect(t, r.st.highlight == 3, "hover moves highlight to Gamma")
	// Clicks on disabled/separator are consumed, never activate.
	_ = send_move(r, x1, y1)
	_ = send_down(r, x1, y1)
	res := send_up(r, x1, y1)
	testing.expect(t, !res.closed && is_open(&r.st), "disabled click does not activate")
	_ = send_down(r, x2, y2)
	res = send_up(r, x2, y2)
	testing.expect(t, !res.closed && is_open(&r.st), "separator click does not activate")
	// Enabled click still activates its menu_items index.
	_ = send_down(r, x3, y3)
	res = send_up(r, x3, y3)
	testing.expect(t, res.closed && res.accepted && res.index == 3, "enabled click activates Gamma")
}

@(test)
test_rich_paint_separator_disabled_shortcut :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := rich_cfg(.Dropdown, 0)
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	sep_rect := rich_row_rect(r, 2)
	testing.expect(t, sep_rect.h == SEPARATOR_HEIGHT, "separator row is compact")
	testing.expect(t, count_color_in(r, sep_rect, u32(r.th.border)) > 0, "separator paints a border rule")
	testing.expect(t, count_color_in(r, rich_row_rect(r, 0), u32(r.th.muted)) > 0, "enabled shortcut paints muted")
	testing.expect(t, count_color_in(r, rich_row_rect(r, 3), u32(r.th.muted)) > 0, "Gamma shortcut paints muted")
	testing.expect(t, count_color_in(r, rich_row_rect(r, 1), u32(r.th.disabled)) > 0, "disabled label/shortcut paint disabled ink")
	testing.expect(t, count_color_in(r, rich_row_rect(r, 1), u32(r.th.muted)) == 0, "disabled shortcut is not muted")
}

@(test)
test_rich_shortcut_width_sizing :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	long_label := "CopySelectionToClipboard"
	plain := [1]Menu_Item{{label = long_label}}
	hinted := [1]Menu_Item{{label = long_label, shortcut = "Ctrl+C"}}
	cfg_plain := Config{kind = .Dropdown, anchor = {20, 20, 0, 0}, menu_items = plain[:]}
	open(&r.st, cfg_plain)
	_ = draw_cfg(r, cfg_plain)
	w_plain := bounds(&r.st).w
	cfg_hint := Config{kind = .Dropdown, anchor = {20, 20, 0, 0}, menu_items = hinted[:]}
	open(&r.st, cfg_hint)
	_ = draw_cfg(r, cfg_hint)
	w_hint := bounds(&r.st).w
	// Fake text: "Ctrl+C" is 6 chars * 6px, plus SHORTCUT_GAP.
	testing.expect(t, w_hint == w_plain + 6 * 6 + SHORTCUT_GAP, "shortcut width widens the menu")
	testing.expect(t, w_hint > 120, "hinted menu exceeds the 120px minimum")
}

@(test)
test_rich_all_disabled :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	items := [3]Menu_Item{
		{label = "Alpha", disabled = true},
		{separator = true},
		{label = "Beta", disabled = true},
	}
	cfg := Config{kind = .Dropdown, anchor = {20, 20, 120, 24}, menu_items = items[:]}
	open(&r.st, cfg)
	testing.expect(t, r.st.highlight == -1, "all ineligible: highlight is -1")
	_ = draw_cfg(r, cfg)
	testing.expect(t, bounds(&r.st).h == (24 + SEPARATOR_HEIGHT + 24) + 2, "all-disabled menu still draws sized panel")
	_ = send_key(r, .Down)
	testing.expect(t, r.st.highlight == -1, "Down stays -1 when nothing selectable")
	_ = send_key(r, .Up)
	_ = send_key(r, .Home)
	_ = send_key(r, .End)
	_ = send_key(r, .Tab)
	testing.expect(t, r.st.highlight == -1, "Up/Home/End/Tab stay -1")
	res := send_key(r, .Enter)
	testing.expect(t, !res.closed && is_open(&r.st), "Enter does nothing when nothing selectable")
	res = send_key(r, .Space)
	testing.expect(t, !res.closed && is_open(&r.st), "Space does nothing when nothing selectable")
	x0, y0 := rich_row_center(r, 0)
	_ = send_move(r, x0, y0)
	testing.expect(t, cursor_kind(&r.st) == ui.Cursor_Kind.Default, "cursor default over all-disabled rows")
	_ = send_down(r, x0, y0)
	res = send_up(r, x0, y0)
	testing.expect(t, !res.closed && is_open(&r.st), "click does nothing when nothing selectable")
	res = send_key(r, .Escape)
	testing.expect(t, res.closed && !res.accepted, "Escape still closes all-disabled menu")
}

@(test)
test_rich_select_checkmark :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := rich_cfg(.Select, 3)
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	testing.expect(t, count_color_in(r, rich_row_rect(r, 3), u32(r.th.accent)) > 0, "check accent on selected Gamma row")
	testing.expect(t, count_color_in(r, rich_row_rect(r, 0), u32(r.th.accent)) == 0, "no check accent on Alpha row")
	_ = send_key(r, .Down)
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted && res.index == 4, "rich Select returns new menu_items index")
}

@(test)
test_context_menu_right_click_selects :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := rich_cfg(.Context_Menu, 0)
	cfg.anchor = {60, 50, 0, 0}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	x3, y3 := rich_row_center(r, 3)
	// Matched right-button down/up selects, like a desktop menu.
	_ = send_down_btn(r, x3, y3, 3, 1000)
	res := send_up_btn(r, x3, y3, 3, 1010)
	testing.expect(t, res.closed && res.accepted && res.index == 3, "right-click release selects Gamma")
	testing.expect(t, res.button == 3 && res.clicks == 1, "result reports the right button, one click")
	// A mismatched release (right down, primary up) never selects.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_down_btn(r, x3, y3, 3, 2000)
	res = send_up_btn(r, x3, y3, 1, 2010)
	testing.expect(t, !res.closed && is_open(&r.st), "mismatched release does not select")
	// The matching primary pair still selects afterwards.
	_ = send_down_btn(r, x3, y3, 1, 2100)
	res = send_up_btn(r, x3, y3, 1, 2110)
	testing.expect(t, res.closed && res.accepted && res.index == 3 && res.button == 1, "primary click still selects")
	// Dropdowns accept the right release too.
	open(&r.st, rich_cfg(.Dropdown, 0))
	_ = draw_cfg(r, rich_cfg(.Dropdown, 0))
	x0, y0 := rich_row_center(r, 0)
	_ = send_down_btn(r, x0, y0, 3, 3000)
	res = send_up_btn(r, x0, y0, 3, 3010)
	testing.expect(t, res.closed && res.accepted && res.index == 0 && res.button == 3, "dropdown right-click selects Alpha")
}
@(test)
test_pola_overlay_scale_scales_metrics :: proc(t: ^testing.T) {
	r := rig_make(t, 640, 480)
	defer rig_free(r)
	cfg := rich_cfg(.Context_Menu, 0)
	cfg.anchor = {20, 20, 120, 24}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	base_h := bounds(&r.st).h
	base_row_h := r.st.row0.h
	testing.expect(t, base_row_h == 24, "1x row height is the shipped 24px")
	cfg.scale = 1800
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.row0.h == 43, "180% row height scales like base widgets")
	testing.expect(t, r.st.sep_h == 16, "180% separator height scales (9 -> 16)")
	testing.expect(t, bounds(&r.st).h > base_h, "180% panel grows with scaled rows")
	testing.expect(t, r.st.row_h == r.st.row0.h, "stored row height matches drawn rows")
}

pola_check_items :: proc() -> [3]Menu_Item {
	return [3]Menu_Item{
		{label = "Icon row", icon_ref = ui.icon_ref_builtin(.Trash)},
		{label = "Download in order", checkable = true, checked = false},
		{label = "Seed when finished", checkable = true, checked = true},
	}
}

@(test)
test_pola_menu_check_column_separate_from_icon :: proc(t: ^testing.T) {
	r := rig_make(t, 640, 480)
	defer rig_free(r)
	// One fixed check column (16 + gap 6) for every row, then
	// the icon slot (16 + 8) after it.
	items := pola_check_items()
	testing.expect(t, menu_check_col(items[:], false, 1000, 6) == 22, "fixed check column width")
	testing.expect(t, menu_icon_slot(items[:], 1000) == 24, "icon slot after the check column")
	testing.expect(t, menu_check_col(items[:], false, 1800, 11) == 40, "check column scales")
	cfg := Config{kind = .Context_Menu, anchor = {20, 20, 0, 0}, menu_items = items[:], selected = 0}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	// Checked row (index 2): accent check pixels live in the
	// check column (left of the icon column), never in the
	// icon slot; the unchecked checkable row has none there.
	row_y := r.st.row0.y + 2 * r.st.row0.h
	check_zone := canvas.Rect{r.st.bounds_rect.x + 1, row_y, 30, r.st.row0.h}
	icon_zone := canvas.Rect{check_zone.x + check_zone.w, row_y, 30, r.st.row0.h}
	accent := u32(r.th.accent)
	testing.expect(t, count_color_in(r, check_zone, accent) > 0, "check mark paints in the check column")
	testing.expect(t, count_color_in(r, icon_zone, accent) == 0, "no check mark in the icon column")
	row1_y := r.st.row0.y + r.st.row0.h
	testing.expect(t, count_color_in(r, canvas.Rect{r.st.bounds_rect.x + 1, row1_y, 30, r.st.row0.h}, accent) == 0, "unchecked checkable row paints no check")
	// Panel width covers check column + icon slot + widest label.
	content_w := menu_content_width(cfg, iface_of(r), ui.Text_Style{size_px = r.th.font_size}, 1000)
	need := content_w + 22 + 16 + 2
	testing.expect(t, r.st.bounds_rect.w >= need, "panel width fits check column, icon slot and labels")
}
