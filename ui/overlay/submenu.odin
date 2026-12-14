// Submenu levels for overlay menus (U9): frame helpers over
// rich Menu_Item slices, hover-delay scheduling with a safe
// triangle, keyboard/pointer open-close, checkable and radio
// activation, and submenu painting. The root menu keeps its
// existing State fields; each open level is one Sub_Frame.
// Hover timing runs on the host clock: hosts call input_tick
// with a monotonic millisecond value (e.g. from their frame
// loop); the core never reads an OS clock.
package overlay

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// sub_selectable reports whether a rich row may be landed on.
sub_selectable :: proc(items: []Menu_Item, idx: int) -> bool {
	return idx >= 0 && idx < len(items) && !items[idx].disabled && !items[idx].separator
}

sub_first :: proc(items: []Menu_Item) -> int {
	for i in 0..<len(items) {
		if sub_selectable(items, i) {
			return i
		}
	}
	return -1
}

sub_last :: proc(items: []Menu_Item) -> int {
	for i := len(items) - 1; i >= 0; i -= 1 {
		if sub_selectable(items, i) {
			return i
		}
	}
	return -1
}

sub_next :: proc(items: []Menu_Item, from: int, dir: int) -> int {
	if len(items) == 0 {
		return -1
	}
	step := 1 if dir >= 0 else -1
	i := from
	for _ in 0..<len(items) {
		i += step
		if i < 0 {
			i += len(items)
		}
		if i >= len(items) {
			i -= len(items)
		}
		if sub_selectable(items, i) {
			return i
		}
	}
	return -1
}

sub_nearest :: proc(items: []Menu_Item, start: int) -> int {
	if sub_selectable(items, start) {
		return start
	}
	for i := max(start, 0); i < len(items); i += 1 {
		if sub_selectable(items, i) {
			return i
		}
	}
	for i := min(start - 1, len(items) - 1); i >= 0; i -= 1 {
		if sub_selectable(items, i) {
			return i
		}
	}
	return -1
}

sub_row_height :: proc(items: []Menu_Item, idx: int, row_h: i32, sep_h: i32) -> i32 {
	if idx >= 0 && idx < len(items) && items[idx].separator {
		return sep_h if sep_h > 0 else SEPARATOR_HEIGHT
	}
	return row_h
}

sub_ensure_visible :: proc(f: ^Sub_Frame) {
	if f.highlight < 0 || len(f.items) == 0 {
		return
	}
	vis := f.visible_n
	if vis < 1 {
		vis = 1
	}
	if f.highlight < f.scroll_off {
		f.scroll_off = f.highlight
	}
	if f.highlight >= f.scroll_off + vis {
		f.scroll_off = f.highlight - vis + 1
	}
	max_off := len(f.items) - vis
	if max_off < 0 {
		max_off = 0
	}
	f.scroll_off = clamp_int(f.scroll_off, 0, max_off)
}

// frame_items returns the rich items of frame depth (0 = root).
frame_items :: proc(s: ^State, depth: int) -> []Menu_Item {
	if depth <= 0 {
		return s.menu_items
	}
	if depth > SUBMENU_MAX {
		return nil
	}
	return s.subs[depth - 1].items
}

frame_highlight :: proc(s: ^State, depth: int) -> int {
	if depth <= 0 {
		return s.highlight
	}
	return s.subs[depth - 1].highlight
}

frame_set_highlight :: proc(s: ^State, depth: int, v: int) {
	if depth <= 0 {
		s.highlight = v
		ensure_visible(s)
		return
	}
	f := &s.subs[depth - 1]
	f.highlight = v
	sub_ensure_visible(f)
}

frame_bounds :: proc(s: ^State, depth: int) -> (canvas.Rect, bool) {
	if depth <= 0 {
		return s.bounds_rect, s.geom_valid && is_list_kind(s.kind)
	}
	f := &s.subs[depth - 1]
	return f.bounds, f.geom_valid
}

frame_row0 :: proc(s: ^State, depth: int) -> (canvas.Rect, bool) {
	if depth <= 0 {
		return s.row0, s.geom_valid && is_list_kind(s.kind)
	}
	f := &s.subs[depth - 1]
	return f.row0, f.geom_valid
}

// sub_item_at is item_at for one submenu frame.
sub_item_at :: proc(f: ^Sub_Frame, x: i32, y: i32) -> int {
	if !f.geom_valid || f.row0.h <= 0 {
		return -1
	}
	if x < f.row0.x || x >= f.row0.x + f.row0.w {
		return -1
	}
	if y < f.row0.y {
		return -1
	}
	cy := f.row0.y
	for row in 0..<f.visible_n {
		idx := f.scroll_off + row
		if idx < 0 || idx >= len(f.items) {
			return -1
		}
		rh := sub_row_height(f.items, idx, f.row_h, f.sep_h)
		if y >= cy && y < cy + rh {
			return idx if sub_selectable(f.items, idx) else -1
		}
		cy += rh
	}
	return -1
}

frame_item_at :: proc(s: ^State, depth: int, x: i32, y: i32) -> int {
	if depth <= 0 {
		return item_at(s, x, y)
	}
	return sub_item_at(&s.subs[depth - 1], x, y)
}

frame_has_children :: proc(s: ^State, depth: int, idx: int) -> bool {
	items := frame_items(s, depth)
	return idx >= 0 && idx < len(items) && len(items[idx].children) > 0
}

// truncate_submenus closes every level deeper than depth.
truncate_submenus :: proc(s: ^State, depth_in: int) {
	depth := max(depth_in, 0)
	if s.sub_depth > depth {
		s.sub_depth = depth
	}
	s.pend_valid = false
}

// close_submenu closes the deepest level only.
close_submenu :: proc(s: ^State) {
	if s.sub_depth > 0 {
		s.sub_depth -= 1
	}
	s.pend_valid = false
}

// open_submenu opens the highlighted item's children of the
// current deepest frame (no-op without children or at depth cap).
open_submenu :: proc(s: ^State) -> bool {
	if s.sub_depth >= SUBMENU_MAX {
		return false
	}
	depth := s.sub_depth
	idx := frame_highlight(s, depth)
	if !frame_has_children(s, depth, idx) {
		return false
	}
	items := frame_items(s, depth)
	f := &s.subs[s.sub_depth]
	f^ = Sub_Frame{
		items = items[idx].children,
		parent_idx = idx,
		highlight = -1,
		hover = -1,
		arm_idx = -1,
		visible_n = MAX_VISIBLE_ROWS,
	}
	f.highlight = sub_first(f.items)
	s.sub_depth += 1
	s.pend_valid = false
	return true
}

// open_submenu_at truncates to depth, highlights idx there, and
// opens its submenu.
open_submenu_at :: proc(s: ^State, depth: int, idx: int) {
	truncate_submenus(s, depth)
	frame_set_highlight(s, depth, idx)
	open_submenu(s)
}

// schedule_switch arms a hover open (idx >= 0, at depth) or a
// close-deeper-levels switch (idx -1) for SUBMENU_DELAY_MS out.
schedule_switch :: proc(s: ^State, depth: int, idx: int) {
	if s.pend_valid && s.pend_depth == depth && s.pend_idx == idx {
		return // keep the original deadline
	}
	s.pend_valid = true
	s.pend_depth = depth
	s.pend_idx = idx
	s.pend_due = s.last_tick_ms + SUBMENU_DELAY_MS
}

// point_in_triangle tests inclusive containment (i64 crosses).
point_in_triangle :: proc(px, py: i32, ax, ay: i32, bx, by: i32, cx, cy: i32) -> bool {
	cross :: proc(ox, oy: i32, vx, vy: i32) -> i64 {
		return i64(ox) * i64(vy) - i64(oy) * i64(vx)
	}
	d1 := cross(bx - ax, by - ay, px - ax, py - ay)
	d2 := cross(cx - bx, cy - by, px - bx, py - by)
	d3 := cross(ax - cx, ay - cy, px - cx, py - cy)
	neg := d1 < 0 || d2 < 0 || d3 < 0
	pos := d1 > 0 || d2 > 0 || d3 > 0
	return !(neg && pos)
}

// in_safe_triangle reports whether (x, y) lies in the triangle
// from the previous pointer position across the deepest
// submenu's near edge: diagonal travel toward the submenu
// never closes or switches it.
in_safe_triangle :: proc(s: ^State, x: i32, y: i32) -> bool {
	if s.sub_depth <= 0 || !s.ptr_valid {
		return false
	}
	f := &s.subs[s.sub_depth - 1]
	if !f.geom_valid {
		return false
	}
	ex := f.bounds.x
	if f.bounds.x + f.bounds.w/2 < s.ptr_prev_x {
		ex = f.bounds.x + f.bounds.w // flipped to the left side
	}
	ax, ay := s.ptr_prev_x, s.ptr_prev_y
	if ax == x && ay == y {
		return true
	}
	return point_in_triangle(x, y, ax, ay, ex, f.bounds.y, ex, f.bounds.y + f.bounds.h)
}

// input_tick advances hover timing to host monotonic now_ms and
// fires a due hover switch. Call it every frame while open
// (hosts without a clock may pass a frame counter); without
// ticks, keyboard and click submenu paths still work.
input_tick :: proc(s: ^State, now_ms: u64) {
	if s == nil || !s.open {
		return
	}
	s.last_tick_ms = now_ms
	if !s.pend_valid || now_ms < s.pend_due {
		return
	}
	depth, idx := s.pend_depth, s.pend_idx
	s.pend_valid = false
	if depth > s.sub_depth || !s.ptr_valid {
		return
	}
	if idx >= 0 {
		if frame_item_at(s, depth, s.ptr_x, s.ptr_y) == idx {
			open_submenu_at(s, depth, idx)
		}
		return
	}
	if s.sub_depth > depth && !in_safe_triangle(s, s.ptr_x, s.ptr_y) {
		truncate_submenus(s, depth)
	}
}

// advance_frame moves the deepest frame's highlight by dir.
advance_frame :: proc(s: ^State, dir: int) {
	if s.sub_depth <= 0 {
		advance(s, dir)
		return
	}
	f := &s.subs[s.sub_depth - 1]
	if len(f.items) == 0 {
		return
	}
	if f.highlight < 0 {
		f.highlight = sub_first(f.items) if dir >= 0 else sub_last(f.items)
	} else if nxt := sub_next(f.items, f.highlight, dir); nxt >= 0 {
		f.highlight = nxt
	} else {
		f.highlight = -1
	}
	sub_ensure_visible(f)
}

// activate_leaf finishes on a leaf activation at depth: applies
// checkable/radio state in the caller's slice, builds the
// Result path, and closes the overlay.
activate_leaf :: proc(s: ^State, depth: int, idx: int, button: i32, clicks: i32) -> Result {
	checked_now := false
	items := frame_items(s, depth)
	if idx >= 0 && idx < len(items) {
		it := items[idx]
		if it.checkable {
			items[idx].checked = !it.checked
			checked_now = items[idx].checked
		} else if it.radio {
			for &o in items {
				if o.radio && o.group == it.group {
					o.checked = false
				}
			}
			items[idx].checked = true
			checked_now = true
		}
	}
	r := finish(s, true, idx, button, clicks)
	r.path_len = depth + 1
	if r.path_len > RESULT_PATH_MAX {
		r.path_len = RESULT_PATH_MAX
	}
	r.path[0] = s.highlight
	for k in 1..<depth {
		if k < RESULT_PATH_MAX {
			r.path[k] = s.subs[k - 1].highlight
		}
	}
	if depth >= 0 && depth < RESULT_PATH_MAX {
		r.path[depth] = idx
	}
	r.checked = checked_now
	return r
}

// frame_is_open_for reports whether item idx of frame depth is
// the parent of the currently open next level.
frame_is_open_for :: proc(s: ^State, depth: int, idx: int) -> bool {
	return depth >= 0 && depth < SUBMENU_MAX && s.sub_depth > depth && s.subs[depth].parent_idx == idx
}

// ---- submenu painting ----

// items_content_width is menu_content_width over a rich slice.
items_content_width :: proc(s: ^State, items: []Menu_Item, text: ui.Text_Iface, style: ui.Text_Style) -> i32 {
	content_w: i32 = 0
	for it in items {
		if it.separator {
			continue
		}
		sc := s.scale
		if sc <= 0 {
			sc = 1000
		}
		w := sat_add(measure_w(text, it.label, style), menu_icon_slot(items, sc))
		hint := it.shortcut
		if len(hint) == 0 && len(it.action) > 0 && s.shortcut_ctx != nil {
			hint = ui.shortcut_text_of(s.shortcut_ctx, it.action, s.shortcut_buf)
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

// items_need_check reports whether any row wants the check column.
items_need_check :: proc(items: []Menu_Item) -> bool {
	for it in items {
		if it.checkable || it.radio || it.checked {
			return true
		}
	}
	return false
}

sub_fit_count :: proc(f: ^Sub_Frame, max_vis: int, row_h: i32, avail_in: i32) -> int {
	if max_vis <= 0 || len(f.items) == 0 {
		return 0
	}
	avail_h := max(avail_in, row_h)
	acc: i32 = 0
	n := 0
	for n < max_vis {
		idx := f.scroll_off + n
		if idx < 0 || idx >= len(f.items) {
			break
		}
		rh := sub_row_height(f.items, idx, row_h, f.sep_h)
		if n > 0 && sat_add(acc, rh) > avail_h {
			break
		}
		acc = sat_add(acc, rh)
		n += 1
	}
	return max(1, n)
}

sub_panel_height :: proc(f: ^Sub_Frame, row_h: i32) -> i32 {
	if len(f.items) == 0 || f.visible_n <= 0 {
		return sat_add(row_h, 2)
	}
	sum: i32 = 0
	for row in 0..<f.visible_n {
		idx := f.scroll_off + row
		if idx < 0 || idx >= len(f.items) {
			break
		}
		sum = sat_add(sum, sub_row_height(f.items, idx, row_h, f.sep_h))
	}
	return sat_add(sum, 2)
}

// parent_row_top is the y of the parent item row in frame
// depth-1 (the submenu's top anchors there).
parent_row_top :: proc(s: ^State, depth: int) -> i32 {
	pd := depth - 1
	row0, ok := frame_row0(s, pd)
	if !ok {
		if b, bok := frame_bounds(s, pd); bok {
			return b.y
		}
		return 0
	}
	items := frame_items(s, pd)
	pidx := s.subs[depth - 1].parent_idx
	row_h := s.row_h
	sep_h := s.sep_h
	off := s.scroll_off
	if pd > 0 {
		f := &s.subs[pd - 1]
		row_h, sep_h, off = f.row_h, f.sep_h, f.scroll_off
	}
	y := row0.y
	for idx := off; idx < pidx; idx += 1 {
		y = sat_add(y, sub_row_height(items, idx, row_h, sep_h) if len(items) > 0 else row_height_at(s, idx))
	}
	return y
}

// draw_submenus paints every open level above its parent panel.
draw_submenus :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) {
	if s.sub_depth <= 0 {
		return
	}
	sc := s.scale
	if sc <= 0 {
		sc = cfg_scale(cfg)
		s.scale = sc
	}
	style := ui.Text_Style{size_px = spx(sc, th.font_size)}
	ascent, line_h := metrics_of(text, style)
	pad_h := spx(sc, max(8, th.pad))
	pad_v := spx(sc, max(4, th.pad / 2))
	gap := spx(sc, max(0, th.gap))
	row_h := max(spx(sc, 24), line_h + 2 * pad_v)
	radius := spx(sc, max(0, th.radius))
	margin_x := edge_margin_sc(c.width, sc)
	margin_y := edge_margin_sc(c.height, sc)
	for depth in 1..=s.sub_depth {
		f := &s.subs[depth - 1]
		f.row_h = row_h
		f.sep_h = spx(sc, SEPARATOR_HEIGHT)
		check_w := menu_check_col(f.items, false, sc, gap)
		avail_h: i32 = 0
		if c.height > 2 * margin_y {
			avail_h = c.height - 2 * margin_y - 2
		}
		vis := len(f.items)
		for _ in 0..<max(1, len(f.items)) {
			prev_vis, prev_off := vis, f.scroll_off
			if avail_h > 0 {
				vis = sub_fit_count(f, vis, row_h, avail_h)
			}
			f.visible_n = vis
			sub_ensure_visible(f)
			if vis == prev_vis && f.scroll_off == prev_off {
				break
			}
		}
		f.visible_n = vis
		h := sub_panel_height(f, row_h)
		visible_h := max(0, sat_sub(h, 2))
		sub_total: i32 = 0
		for i in 0..<len(f.items) {
			sub_total = sat_add(sub_total, sub_row_height(f.items, i, row_h, f.sep_h))
		}
		lane_w := spx(sc, menu_lane_w(sub_total, visible_h, th))
		content_w := items_content_width(s, f.items, text, style)
		desired_w := sat_add(sat_add(content_w, check_w), sat_add(2 * pad_h, spx(sc, 2)))
		desired_w = max(desired_w, spx(sc, 120))
		desired_w = sat_add(desired_w, lane_w)
		w := desired_w
		if c.width > 2 * margin_x {
			w = min(w, c.width - 2 * margin_x)
		}
		w = max(0, w)
		if lane_w > 0 && w <= lane_w + 2 {
			lane_w = 0
		}
		pb, _ := frame_bounds(s, depth - 1)
		x := sat_add(pb.x, sat_sub(pb.w, 2))
		if sat_add(x, w) > sat_sub(c.width, margin_x) {
			x = sat_sub(pb.x, sat_sub(w, 2))
		}
		x = clamp_axis(x, w, c.width, margin_x)
		y := clamp_axis(parent_row_top(s, depth), h, c.height, margin_y)
		rect := canvas.Rect{x, y, w, h}
		f.bounds = rect
		f.row0 = canvas.Rect{sat_add(rect.x, 1), sat_add(rect.y, 1), max(0, sat_sub(sat_sub(rect.w, 2), lane_w)), row_h}
		f.geom_valid = true
		canvas.fill_rounded_rect(c, rect, radius, th.surface)
		paint_sub_rows(s, f, c, th)
		paint_sub_items(s, f, c, text, th, check_w, pad_h, ascent, line_h, style)
		if lane_w > 0 {
			paint_sub_scrollbar(f, c, th, sc)
		}
		thc := th
		panel_outline := theme.control_outline_of(&thc)
		panel_border(c, rect, radius, panel_outline, panel_outline, th)
	}
}

paint_sub_rows :: proc(s: ^State, f: ^Sub_Frame, c: ^canvas.Canvas, th: theme.Theme) {
	_ = s
	cy := f.row0.y
	for row in 0..<f.visible_n {
		idx := f.scroll_off + row
		if idx < 0 || idx >= len(f.items) {
			break
		}
		rh := sub_row_height(f.items, idx, f.row_h, f.sep_h)
		if sub_selectable(f.items, idx) {
			rrect := canvas.Rect{f.row0.x, cy, f.row0.w, rh}
			if idx == f.highlight {
				fill := th.selection
				if f.armed && f.arm_idx == idx {
					fill = th.pressed
				}
				canvas.fill_rect(c, rrect, fill)
			} else if f.armed && f.arm_idx == idx {
				canvas.fill_rect(c, rrect, th.pressed)
			} else if idx == f.hover {
				canvas.fill_rect(c, rrect, th.hover)
			}
		}
		cy = sat_add(cy, rh)
	}
}

paint_sub_items :: proc(s: ^State, f: ^Sub_Frame, c: ^canvas.Canvas, text: ui.Text_Iface, th: theme.Theme, check_w: i32, pad_h: i32, ascent: i32, line_h: i32, style: ui.Text_Style) {
	cy := f.row0.y
	for row in 0..<f.visible_n {
		idx := f.scroll_off + row
		if idx < 0 || idx >= len(f.items) {
			break
		}
		rh := sub_row_height(f.items, idx, f.row_h, f.sep_h)
		paint_sub_item(s, f, f.items[idx], idx, c, text, th, cy, rh, check_w, pad_h, ascent, line_h, style)
		cy = sat_add(cy, rh)
	}
}

// paint_check_mark draws a check (checkable) or a filled tick
// square (radio) in the check column of a row, at frame
// scale sc (permille; glyph box 16 logical px).
paint_check_mark :: proc(c: ^canvas.Canvas, bounds_x: i32, cy: i32, rh: i32, pad_h: i32, radio: bool, th: theme.Theme, sc: i32 = 1000) {
	box := spx(sc, 16)
	bx := sat_add(bounds_x, sat_add(1, pad_h))
	by := sat_add(cy, (rh - box) / 2)
	if radio {
		canvas.fill_rect(c, {sat_add(bx, spx(sc, 4)), sat_add(by, spx(sc, 5)), spx(sc, 8), spx(sc, 6)}, th.accent)
		return
	}
	u := f32(sc) / 1000
	pts := [3][2]f32{
		{f32(bx) + 3.5 * u, f32(by) + 8.5 * u},
		{f32(bx) + 6.5 * u, f32(by) + 11.5 * u},
		{f32(bx) + 12.5 * u, f32(by) + 4.5 * u},
	}
	canvas.stroke_polyline(c, pts[:], f32(max(1, spx(sc, 2))), th.accent)
}

paint_sub_item :: proc(s: ^State, f: ^Sub_Frame, it: Menu_Item, idx: int, c: ^canvas.Canvas, text: ui.Text_Iface, th: theme.Theme, cy: i32, rh: i32, check_w: i32, pad_h: i32, ascent: i32, line_h: i32, style: ui.Text_Style) {
	if it.separator {
		x1 := sat_add(f.row0.x, pad_h)
		x2 := sat_sub(sat_add(f.row0.x, f.row0.w), pad_h)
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
		paint_check_mark(c, f.bounds.x, cy, rh, pad_h, it.radio, th, sc)
	}
	ink := menu_item_ink(it, th)
	base := baseline_in(cy, rh, ascent, line_h)
	slot := menu_icon_slot(f.items, sc)
	tx := sat_add(f.row0.x, sat_add(pad_h, sat_add(check_w, slot)))
	if !ui.icon_ref_empty(it.icon_ref) {
		isz := min(spx(sc, MENU_ICON_SIZE), max(1, rh - spx(sc, 6)))
		ix := sat_add(f.row0.x, sat_add(pad_h, check_w))
		ui.draw_icon_ref(c, it.icon_ref, ix, sat_add(cy, (rh - isz) / 2), isz, ink)
	}
	arrow_w: i32 = 0
	if len(it.children) > 0 {
		arrow_w = spx(sc, 12)
	}
	mw := max(0, sat_sub(sat_sub(sat_sub(f.row0.w, pad_h), sat_add(pad_h, sat_add(check_w, slot))), arrow_w))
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
		sx := sat_sub(sat_sub(sat_sub(sat_add(f.row0.x, f.row0.w), pad_h), arrow_w), sw)
		draw_line_ellipsized(c, text, hint, sx, base, style, hint_col, sw)
	}
	if arrow_w > 0 {
		ax := sat_sub(sat_sub(sat_add(f.row0.x, f.row0.w), pad_h), spx(sc, 8))
		mid := sat_add(cy, rh / 2)
		dy := f32(spx(sc, 4))
		dx := f32(spx(sc, 6))
		lw := f32(max(1, spx(sc, 2)))
		pts := [2][2]f32{
			{f32(ax), f32(mid) - dy},
			{f32(ax) + dx, f32(mid)},
		}
		canvas.stroke_polyline(c, pts[:], lw, ink)
		canvas.stroke_line(c, f32(ax) + dx, f32(mid), f32(ax), f32(mid) + dy, lw, ink)
	}
	_ = idx
}

// finish closes s and builds the one-shot closing result.
finish :: proc(s: ^State, accepted: bool, index: int, button: i32, clicks: i32) -> Result {
	s.open = false
	s.arm = .None
	s.arm_button = 0
	s.arm_clicks = 0
	s.sub_depth = 0
	s.pend_valid = false
	return Result{closed = true, accepted = accepted, index = index, button = button, clicks = clicks}
}

activate_action :: proc(s: ^State, act: int, button: i32, clicks: i32) -> Result {
	// Popover action 0 is its dismiss action (accepted); Popup
	// action 0 is Cancel, action 1 is Confirm.
	if s.kind == .Popup && act == 0 {
		return finish(s, false, -1, button, clicks)
	}
	return finish(s, true, -1, button, clicks)
}

// is_menu_button reports whether a pointer button may arm and
// activate a menu row or action (primary 1, right 3 — desktop
// menus accept a matched right-click release as a choice).
is_menu_button :: proc(button: i32) -> bool {
	return button == 1 || button == 3
}

// compute_clicks folds a press into the click count, mirroring
// the ui core: counts up on the same button within the default
// double-click time/distance (ui.within_double_click), else 1.
// Hosts passing no timestamps (all zero) always read 1.
compute_clicks :: proc(s: ^State, e: ui.Pointer_Down) -> i32 {
	clicks: i32 = 1
	if s.last_valid && e.button == s.last_button && !(e.time_ms == 0 && s.last_ms == 0) &&
	   ui.within_double_click(s.last_ms, s.last_x, s.last_y, e.time_ms, e.x, e.y, 0, 0) {
		clicks = s.last_count + 1
	}
	s.last_ms = e.time_ms
	s.last_x, s.last_y = e.x, e.y
	s.last_button = e.button
	s.last_count = clicks
	s.last_valid = true
	return clicks
}

handle_key :: proc(s: ^State, e: ui.Key) -> (Result, bool) {
	switch e.code {
	case .Escape:
		if is_list_kind(s.kind) && s.sub_depth > 0 {
			close_submenu(s) // one level per Escape
			return no_result(), false
		}
		return finish(s, false, -1, 0, 1), true
	case .Tab:
		advance(s, -1 if e.shift else 1)
	case .Down:
		advance(s, 1)
	case .Up:
		advance(s, -1)
	case .Home:
		if is_list_kind(s.kind) {
			frame_set_highlight(s, s.sub_depth, frame_first(s))
		} else {
			s.focus_act = 0
		}
	case .End:
		if is_list_kind(s.kind) {
			frame_set_highlight(s, s.sub_depth, frame_last(s))
		} else {
			s.focus_act = action_count(s) - 1
		}
	case .Left:
		if is_list_kind(s.kind) {
			if s.sub_depth > 0 {
				parent := s.subs[s.sub_depth - 1].parent_idx
				close_submenu(s)
				frame_set_highlight(s, s.sub_depth, parent)
			}
		} else {
			s.focus_act = 0
		}
	case .Right:
		if is_list_kind(s.kind) {
			open_submenu(s) // no-op without children at the highlight
		} else {
			s.focus_act = action_count(s) - 1
		}
	case .Enter, .Space:
		if is_list_kind(s.kind) {
			depth := s.sub_depth
			idx := frame_highlight(s, depth)
			if idx >= 0 && frame_has_children(s, depth, idx) {
				open_submenu(s)
			} else if idx >= 0 && frame_selectable(s, depth, idx) {
				return activate_leaf(s, depth, idx, 0, 1), true
			}
		} else {
			return activate_action(s, s.focus_act, 0, 1), true
		}
	case .None, .Backspace, .Delete, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
	}
	return no_result(), false
}

// frame_first/frame_last are the deepest frame's edge rows.
frame_first :: proc(s: ^State) -> int {
	if s.sub_depth <= 0 {
		return first_selectable(s)
	}
	return sub_first(s.subs[s.sub_depth - 1].items)
}

frame_last :: proc(s: ^State) -> int {
	if s.sub_depth <= 0 {
		return last_selectable(s)
	}
	return sub_last(s.subs[s.sub_depth - 1].items)
}

// frame_selectable reports whether idx may activate in depth.
frame_selectable :: proc(s: ^State, depth: int, idx: int) -> bool {
	if depth <= 0 {
		return item_selectable(s, idx)
	}
	return sub_selectable(s.subs[depth - 1].items, idx)
}
