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
// column for every row when any row
// is checkable/radio/checked, else 0. The icon column sits
// after it (paint_rich_item/paint_sub_item), so check marks
// never land in the icon slot and labels align menu-wide.
menu_check_col :: proc(items: []Menu_Item, sc: i32, gap: i32) -> i32 {
	if items_need_check(items) {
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

// menu_panel_height sums the visible row heights plus the border and
// padding above and below (one normal row when empty).
menu_panel_height :: proc(s: ^State, row_h: i32) -> i32 {
	frame := 2 * menu_inset(s.scale if s.scale > 0 else 1000)
	if s.item_count <= 0 || s.visible_n <= 0 {
		return sat_add(row_h, frame)
	}
	sum: i32 = 0
	for row in 0..<s.visible_n {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		sum = sat_add(sum, row_height_at(s, idx))
	}
	return sat_add(sum, frame)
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
menu_thumb_geom :: proc(total_h: i32, visible_h: i32, scroll_px: i32, min_thumb: i32 = SCROLLBAR_MIN_THUMB) -> (off: i32, thumb_h: i32, ok: bool) {
	if total_h <= visible_h || visible_h <= 0 {
		return 0, 0, false
	}
	th64 := i64(visible_h) * i64(visible_h) / i64(total_h)
	if th64 < i64(min_thumb) {
		th64 = i64(min_thumb)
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

// Scroll_Thumb is the scrollbar of one menu frame: the grab lane, the
// thumb hit rect and the thumb as painted.
Scroll_Thumb :: struct {
	lane, hit, paint: canvas.Rect,
}

// scroll_thumb places the scrollbar inside the padding of bounds.
scroll_thumb :: proc(bounds: canvas.Rect, total_h, scroll_px: i32, th: theme.Theme, sc: i32) -> (t: Scroll_Thumb, ok: bool) {
	inset := menu_inset(sc if sc > 0 else 1000)
	visible_h := max(0, sat_sub(bounds.h, 2 * inset))
	lane_w := spx(sc, menu_lane_w(total_h, visible_h, th))
	if lane_w <= 0 || bounds.w <= lane_w {
		return
	}
	off, thumb_h := menu_thumb_geom(total_h, visible_h, scroll_px, spx(sc, SCROLLBAR_MIN_THUMB)) or_return
	t.lane = {sat_sub(sat_sub(sat_add(bounds.x, bounds.w), spx(sc, ui.BORDER_W)), lane_w), sat_add(bounds.y, inset), lane_w, visible_h}
	paint_w := max(1, i32((i64(lane_w) + 1) / 2))
	paint_x := sat_add(t.lane.x, max(0, (lane_w - paint_w) / 2))
	t.paint = {paint_x, sat_add(t.lane.y, off), paint_w, thumb_h}
	t.hit = {t.lane.x, t.paint.y, lane_w, thumb_h}
	return t, true
}

// sub_scroll is the content and scrolled heights of a submenu frame.
sub_scroll :: proc(f: ^Sub_Frame) -> (total_h, scroll_px: i32) {
	for i in 0..<len(f.items) {
		h := sub_row_height(f.items, i, f.row_h, f.sep_h)
		total_h = sat_add(total_h, h)
		if i < f.scroll_off {
			scroll_px = sat_add(scroll_px, h)
		}
	}
	return
}

// paint_menu_scrollbar paints the root thumb and stores the lane and
// thumb rects for input hit-testing. No-op without a lane.
paint_menu_scrollbar :: proc(s: ^State, c: ^canvas.Canvas, th: theme.Theme) {
	t, ok := scroll_thumb(s.bounds_rect, menu_total_height(s, s.row_h), menu_scroll_px(s), th, s.scale)
	s.sb_lane, s.sb_thumb = t.lane, t.hit
	if ok {
		canvas.fill_rounded_rect(c, t.paint, t.paint.w / 2, th.thumb)
	}
}

// paint_sub_scrollbar paints a submenu thumb, like the root menu.
paint_sub_scrollbar :: proc(f: ^Sub_Frame, c: ^canvas.Canvas, th: theme.Theme, sc: i32 = 1000) {
	total_h, scroll_px := sub_scroll(f)
	if t, ok := scroll_thumb(f.bounds, total_h, scroll_px, th, sc); ok {
		canvas.fill_rounded_rect(c, t.paint, t.paint.w / 2, th.thumb)
	}
}

// Rows: one rounded fill per row, chosen by row_fill. Disabled rows and
// separators never get a fill.
paint_menu_rows :: proc(s: ^State, c: ^canvas.Canvas, vis: int, chosen: int, m: Menu_Look, th: theme.Theme) {
	cy := s.row0.y
	for row in 0..<vis {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		rh := row_height_at(s, idx)
		if item_selectable(s, idx) {
			if fill, ok := menu_row_fill(s, m, th, idx, chosen); ok {
				canvas.fill_rounded_rect(c, {s.row0.x, cy, s.row0.w, rh}, m.item_radius, fill)
			}
		}
		cy = sat_add(cy, rh)
	}
}

paint_menu_items :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, vis: int, check_w: i32, m: Menu_Look) {
	cy := s.row0.y
	for row in 0..<vis {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		rh := row_height_at(s, idx)
		if len(s.menu_items) > 0 {
			paint_rich_item(s, c, s.menu_items[idx], text, th, cy, rh, check_w, m, idx == chosen_row(s, cfg))
		} else {
			base := baseline_in(cy, rh, m.ascent, m.line_h)
			tx := sat_add(s.row0.x, sat_add(m.pad_h, check_w))
			mw := max(0, sat_add(s.row0.w, -m.pad_h - m.pad_h - check_w))
			ink := chosen_ink(th.text, th) if idx == chosen_row(s, cfg) else th.text
			draw_line_ellipsized(c, text, cfg.items[idx], tx, base, m.style, ink, mw)
		}
		cy = sat_add(cy, rh)
	}
}

// paint_rich_item paints one Menu_Item row at (row0.x, cy):
// a border rule centred in a separator row, otherwise the
// label (disabled ink when disabled) plus, when set, the
// shortcut hint right-aligned muted (disabled when disabled).
paint_rich_item :: proc(s: ^State, c: ^canvas.Canvas, it: Menu_Item, text: ui.Text_Iface, th: theme.Theme, cy: i32, rh: i32, check_w: i32, m: Menu_Look, chosen: bool) {
	pad_h, ascent, line_h, style := m.pad_h, m.ascent, m.line_h, m.style
	if it.separator {
		x1 := sat_add(s.row0.x, pad_h)
		x2 := sat_sub(sat_add(s.row0.x, s.row0.w), pad_h)
		if x2 > x1 {
			canvas.fill_rect(c, {x1, sat_add(cy, rh / 2), sat_sub(x2, x1), spx(s.scale, ui.BORDER_W)}, th.border)
		}
		return
	}
	sc := s.scale
	if sc <= 0 {
		sc = 1000
	}
	if it.checked && check_w > 0 {
		paint_check_mark(c, s.row0.x, cy, rh, pad_h, it.radio, th, sc)
	}
	ink := menu_item_ink(it, th)
	if chosen {
		ink = chosen_ink(ink, th)
	}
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

