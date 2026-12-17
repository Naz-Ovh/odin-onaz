// Rich-menu painting and geometry helpers for draw_menu:
// content sizing (labels + shortcut hints), row fitting with
// compact separator rows, and row/check/item painting.
// Split from paint.odin to keep each file under the line cap.
package overlay

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// menu_icon_slot is the menu-wide leading-icon column width:
// MENU_ICON_SIZE + MENU_ICON_GAP (scaled) when any row names
// a glyph.
menu_icon_slot :: proc(items: []Menu_Item, sc: i32 = 1000) -> i32 {
	for it in items {
		if !ui.icon_ref_empty(it.icon_ref) {
			return sat_add(spx(sc, MENU_ICON_SIZE), spx(sc, MENU_ICON_GAP))
		}
	}
	return 0
}

// menu_check_col is the fixed leading check column: one
// column for every row when the menu is a Select or any row
// is checkable/radio/checked, else 0. The icon column sits
// after it (paint_rich_item/paint_sub_item), so check marks
// never land in the icon slot and labels align menu-wide.
menu_check_col :: proc(items: []Menu_Item, force: bool, sc: i32, gap: i32) -> i32 {
	if force || items_need_check(items) {
		return sat_add(spx(sc, 16), gap)
	}
	return 0
}

// menu_item_ink resolves a row's label ink (danger wins over
// the default text ink, disabled over both).
menu_item_ink :: proc(it: Menu_Item, th: theme.Theme) -> canvas.Color {
	if it.disabled {
		return th.disabled
	}
	if it.danger {
		t := th
		return theme.danger_of(&t)
	}
	return th.text
}

// menu_content_width is the widest row content: label plus,
// when present, SHORTCUT_GAP and the shortcut hint text.
menu_content_width :: proc(cfg: Config, text: ui.Text_Iface, style: ui.Text_Style, sc: i32 = 1000) -> i32 {
	content_w: i32 = 0
	if len(cfg.menu_items) > 0 {
		for it in cfg.menu_items {
			if it.separator {
				continue
			}
			w := sat_add(measure_w(text, it.label, style), menu_icon_slot(cfg.menu_items, sc))
			hint := it.shortcut
			if len(hint) == 0 && len(it.action) > 0 && cfg.shortcut_ctx != nil {
				hint = ui.shortcut_text_of(cfg.shortcut_ctx, it.action, cfg.shortcut_buf)
			}
			if len(hint) > 0 {
				w = sat_add(w, sat_add(measure_w(text, hint, style), spx(sc, SHORTCUT_GAP)))
			}
			if len(it.children) > 0 {
				w = sat_add(w, spx(sc, 12))
			}
			content_w = max(content_w, w)
		}
		return content_w
	}
	for it in cfg.items {
		content_w = max(content_w, measure_w(text, it, style))
	}
	return content_w
}

// menu_fit_count counts rows from scroll_off (at most max_vis)
// whose cumulative heights fit avail_h; at least one row when
// the menu is non-empty.
menu_fit_count :: proc(s: ^State, max_vis: int, row_h: i32, avail_in: i32) -> int {
	if max_vis <= 0 || s.item_count <= 0 {
		return 0
	}
	avail_h := max(avail_in, row_h)
	acc: i32 = 0
	n := 0
	for n < max_vis {
		idx := s.scroll_off + n
		if idx < 0 || idx >= s.item_count {
			break
		}
		rh := row_height_at(s, idx)
		if n > 0 && sat_add(acc, rh) > avail_h {
			break
		}
		acc = sat_add(acc, rh)
		n += 1
	}
	return max(1, n)
}

// menu_window_fit fits the visible window to avail_h and
// scrolls it onto the highlight, iterating because scrolling
// can move the window onto taller/shorter (separator) rows.
menu_window_fit :: proc(s: ^State, row_h: i32, avail_h: i32) -> int {
	vis := s.item_count
	for _ in 0..<max(1, s.item_count) {
		prev_vis, prev_off := vis, s.scroll_off
		if avail_h > 0 {
			vis = menu_fit_count(s, vis, row_h, avail_h)
		}
		s.visible_n = vis
		ensure_visible(s)
		if vis == prev_vis && s.scroll_off == prev_off {
			break
		}
	}
	s.visible_n = vis
	return vis
}

// menu_panel_height sums the visible row heights plus the 1px
// border top and bottom (one normal row when empty).
menu_panel_height :: proc(s: ^State, row_h: i32) -> i32 {
	if s.item_count <= 0 || s.visible_n <= 0 {
		return sat_add(row_h, 2)
	}
	sum: i32 = 0
	for row in 0..<s.visible_n {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		sum = sat_add(sum, row_height_at(s, idx))
	}
	return sat_add(sum, 2)
}

// menu_total_height sums every row height (the full content
// height the scrollbar thumb ratio is computed from).
menu_total_height :: proc(s: ^State, row_h: i32) -> i32 {
	sum: i32 = 0
	for idx in 0..<s.item_count {
		sum = sat_add(sum, row_height_at(s, idx))
	}
	_ = row_h
	return sum
}

// menu_scroll_px is the pixel offset of row scroll_off.
menu_scroll_px :: proc(s: ^State) -> i32 {
	sum: i32 = 0
	for idx in 0..<s.scroll_off {
		if idx >= s.item_count {
			break
		}
		sum = sat_add(sum, row_height_at(s, idx))
	}
	return sum
}

// menu_off_for_px inverts menu_scroll_px: the first row whose
// cumulative bottom passes target_px.
menu_off_for_px :: proc(s: ^State, target_px: i32) -> int {
	acc: i32 = 0
	for idx in 0..<s.item_count {
		rh := row_height_at(s, idx)
		if sat_add(acc, rh) > target_px {
			return idx
		}
		acc = sat_add(acc, rh)
	}
	return max(0, s.item_count - max(1, s.visible_n))
}

// menu_lane_w is the scrollbar lane width when the content
// overflows the visible window, else 0. Mirrors ui.list: the
// theme lane width, painted track/thumb centred inside it.
menu_lane_w :: proc(total_h: i32, visible_h: i32, th: theme.Theme) -> i32 {
	if total_h <= visible_h || visible_h <= 0 {
		return 0
	}
	w := th.scrollbar_w
	if w <= 0 {
		w = 12
	}
	return w
}

// menu_thumb_geom maps (total, visible, scroll_px) to a thumb
// offset/height inside a visible_h lane (ui.list maths).
menu_thumb_geom :: proc(total_h: i32, visible_h: i32, scroll_px: i32) -> (off: i32, thumb_h: i32, ok: bool) {
	if total_h <= visible_h || visible_h <= 0 {
		return 0, 0, false
	}
	th64 := i64(visible_h) * i64(visible_h) / i64(total_h)
	if th64 < SCROLLBAR_MIN_THUMB {
		th64 = SCROLLBAR_MIN_THUMB
	}
	if th64 > i64(visible_h) {
		th64 = i64(visible_h)
	}
	if th64 < 1 {
		th64 = 1
	}
	travel := i64(visible_h) - th64
	max_px := i64(total_h) - i64(visible_h)
	spx := clamp(i64(scroll_px), 0, max_px)
	off64: i64 = 0
	if max_px > 0 {
		off64 = (travel * spx + max_px / 2) / max_px
	}
	return i32(off64), i32(th64), true
}

// paint_menu_scrollbar paints the slim track/thumb in the
// root lane (right inside the border) and stores the lane and
// thumb rects for input hit-testing. No-op without a lane.
paint_menu_scrollbar :: proc(s: ^State, c: ^canvas.Canvas, th: theme.Theme) {
	s.sb_lane = {}
	s.sb_thumb = {}
	visible_h := max(0, sat_sub(s.bounds_rect.h, 2))
	total_h := menu_total_height(s, s.row_h)
	lane_w := spx(s.scale, menu_lane_w(total_h, visible_h, th))
	if lane_w <= 0 || s.bounds_rect.w <= lane_w {
		return
	}
	lane := canvas.Rect{sat_sub(sat_sub(sat_add(s.bounds_rect.x, s.bounds_rect.w), 1), lane_w), sat_add(s.bounds_rect.y, 1), lane_w, visible_h}
	off, thumb_h, ok := menu_thumb_geom(total_h, visible_h, menu_scroll_px(s))
	if !ok {
		return
	}
	paint_w := i32((i64(lane_w) + 1) / 2)
	if paint_w < 1 {
		paint_w = 1
	}
	paint_x := sat_add(lane.x, max(0, (lane_w - paint_w) / 2))
	canvas.fill_rect(c, {paint_x, lane.y, paint_w, lane.h}, th.track)
	thumb := canvas.Rect{paint_x, sat_add(lane.y, off), paint_w, thumb_h}
	canvas.fill_rect(c, thumb, th.thumb)
	s.sb_lane = lane
	s.sb_thumb = {lane.x, thumb.y, lane_w, thumb_h}
}

// paint_sub_scrollbar paints the slim track/thumb in a
// submenu lane (right inside the border), like the root menu.
paint_sub_scrollbar :: proc(f: ^Sub_Frame, c: ^canvas.Canvas, th: theme.Theme, sc: i32 = 1000) {
	visible_h := max(0, sat_sub(f.bounds.h, 2))
	total_h: i32 = 0
	for i in 0..<len(f.items) {
		total_h = sat_add(total_h, sub_row_height(f.items, i, f.row_h, f.sep_h))
	}
	lane_w := spx(sc, menu_lane_w(total_h, visible_h, th))
	if lane_w <= 0 || f.bounds.w <= lane_w {
		return
	}
	scroll_px: i32 = 0
	for i in 0..<f.scroll_off {
		if i >= len(f.items) {
			break
		}
		scroll_px = sat_add(scroll_px, sub_row_height(f.items, i, f.row_h, f.sep_h))
	}
	off, thumb_h, ok := menu_thumb_geom(total_h, visible_h, scroll_px)
	if !ok {
		return
	}
	lane_x := sat_sub(sat_sub(sat_add(f.bounds.x, f.bounds.w), 1), lane_w)
	paint_w := i32((i64(lane_w) + 1) / 2)
	if paint_w < 1 {
		paint_w = 1
	}
	paint_x := sat_add(lane_x, max(0, (lane_w - paint_w) / 2))
	lane_y := sat_add(f.bounds.y, 1)
	canvas.fill_rect(c, {paint_x, lane_y, paint_w, visible_h}, th.track)
	canvas.fill_rect(c, {paint_x, sat_add(lane_y, off), paint_w, thumb_h}, th.thumb)
}

// Rows: highlight (single selection blend) beats hover, armed
// shows pressed. No fill stacking. Disabled rows and
// separators never get a fill.
paint_menu_rows :: proc(s: ^State, c: ^canvas.Canvas, vis: int, row_h: i32, th: theme.Theme) {
	_ = row_h
	cy := s.row0.y
	for row in 0..<vis {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		rh := row_height_at(s, idx)
		if item_selectable(s, idx) {
			rrect := canvas.Rect{s.row0.x, cy, s.row0.w, rh}
			if idx == s.highlight {
				fill := th.selection
				if s.arm == .Item && s.arm_index == idx {
					fill = th.pressed
				}
				canvas.fill_rect(c, rrect, fill)
			} else if (s.arm == .Item && s.arm_index == idx) {
				canvas.fill_rect(c, rrect, th.pressed)
			} else if idx == s.hover_item {
				canvas.fill_rect(c, rrect, th.hover)
			}
		}
		cy = sat_add(cy, rh)
	}
}

paint_menu_check :: proc(s: ^State, c: ^canvas.Canvas, selected: int, vis: int, row_h: i32, pad_h: i32, th: theme.Theme) {
	_ = row_h
	if is_separator_index(s, selected) {
		return
	}
	cy := s.row0.y
	for row in 0..<vis {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		rh := row_height_at(s, idx)
		if idx == selected {
			sc := s.scale
			if sc <= 0 {
				sc = 1000
			}
			box := spx(sc, 16)
			bx := sat_add(s.bounds_rect.x, sat_add(1, pad_h))
			by := sat_add(cy, (rh - box) / 2)
			u := f32(sc) / 1000
			pts := [3][2]f32{
				{f32(bx) + 3.5 * u, f32(by) + 8.5 * u},
				{f32(bx) + 6.5 * u, f32(by) + 11.5 * u},
				{f32(bx) + 12.5 * u, f32(by) + 4.5 * u},
			}
			canvas.stroke_polyline(c, pts[:], f32(max(1, spx(sc, 2))), th.accent)
		}
		cy = sat_add(cy, rh)
	}
}

paint_menu_items :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, vis: int, row_h: i32, check_w: i32, pad_h: i32, ascent: i32, line_h: i32, style: ui.Text_Style) {
	_ = row_h
	cy := s.row0.y
	for row in 0..<vis {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		rh := row_height_at(s, idx)
		if len(s.menu_items) > 0 {
			paint_rich_item(s, c, s.menu_items[idx], text, th, cy, rh, check_w, pad_h, ascent, line_h, style)
		} else {
			base := baseline_in(cy, rh, ascent, line_h)
			tx := sat_add(s.row0.x, sat_add(pad_h, check_w))
			mw := max(0, sat_add(s.row0.w, -pad_h - pad_h - check_w))
			draw_line_ellipsized(c, text, cfg.items[idx], tx, base, style, th.text, mw)
		}
		cy = sat_add(cy, rh)
	}
}

// paint_rich_item paints one Menu_Item row at (row0.x, cy):
// a border rule centred in a separator row, otherwise the
// label (disabled ink when disabled) plus, when set, the
// shortcut hint right-aligned muted (disabled when disabled).
paint_rich_item :: proc(s: ^State, c: ^canvas.Canvas, it: Menu_Item, text: ui.Text_Iface, th: theme.Theme, cy: i32, rh: i32, check_w: i32, pad_h: i32, ascent: i32, line_h: i32, style: ui.Text_Style) {
	if it.separator {
		x1 := sat_add(s.row0.x, pad_h)
		x2 := sat_sub(sat_add(s.row0.x, s.row0.w), pad_h)
		if x2 > x1 {
			canvas.fill_rect(c, {x1, sat_add(cy, rh / 2), sat_sub(x2, x1), 1}, th.border)
		}
		return
	}
	sc := s.scale
	if sc <= 0 {
		sc = 1000
	}
	if it.checked && check_w > 0 {
		paint_check_mark(c, s.bounds_rect.x, cy, rh, pad_h, it.radio, th, sc)
	}
	ink := menu_item_ink(it, th)
	base := baseline_in(cy, rh, ascent, line_h)
	slot := menu_icon_slot(s.menu_items, sc)
	tx := sat_add(s.row0.x, sat_add(pad_h, sat_add(check_w, slot)))
	if !ui.icon_ref_empty(it.icon_ref) {
		isz := min(spx(sc, MENU_ICON_SIZE), max(1, rh - spx(sc, 6)))
		ix := sat_add(s.row0.x, sat_add(pad_h, check_w))
		ui.draw_icon_ref(c, it.icon_ref, ix, sat_add(cy, (rh - isz) / 2), isz, ink)
	}
	arrow_w: i32 = spx(sc, 12) if len(it.children) > 0 else 0
	mw := max(0, sat_sub(sat_sub(sat_sub(s.row0.w, pad_h), sat_add(pad_h, sat_add(check_w, slot))), arrow_w))
	hint := it.shortcut
	if len(hint) == 0 && len(it.action) > 0 && s.shortcut_ctx != nil {
		hint = ui.shortcut_text_of(s.shortcut_ctx, it.action, s.shortcut_buf)
	}
	sw: i32 = 0
	if len(hint) > 0 {
		sw = measure_w(text, hint, style)
		mw = max(0, mw - sw - spx(sc, SHORTCUT_GAP))
	}
	draw_line_ellipsized(c, text, it.label, tx, base, style, ink, mw)
	if sw > 0 {
		hint_col := menu_item_ink(it, th) if it.danger else (th.disabled if it.disabled else th.muted)
		sx := sat_sub(sat_sub(sat_sub(sat_add(s.row0.x, s.row0.w), pad_h), arrow_w), sw)
		draw_line_ellipsized(c, text, hint, sx, base, style, hint_col, sw)
	}
	if arrow_w > 0 {
		ax := sat_sub(sat_sub(sat_add(s.row0.x, s.row0.w), pad_h), spx(sc, 8))
		mid := sat_add(cy, rh / 2)
		dy := f32(spx(sc, 4))
		dx := f32(spx(sc, 6))
		lw := f32(max(1, spx(sc, 2)))
		canvas.stroke_line(c, f32(ax), f32(mid) - dy, f32(ax) + dx, f32(mid), lw, ink)
		canvas.stroke_line(c, f32(ax) + dx, f32(mid), f32(ax), f32(mid) + dy, lw, ink)
	}
}

