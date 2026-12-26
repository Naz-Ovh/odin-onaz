// Display-list recording for root menus and submenus, mirroring
// draw_menu (paint.odin), paint_menu.odin and draw_submenus (submenu.odin).
package overlay

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import "onaz:ui/motion"
import theme "onaz:ui/theme"

@(private="package")
record_menu :: proc(s: ^State, l: ^dl.List, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, now_ns: u64) -> bool {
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
	s.row_h = row_h
	s.sep_h = spx(sc, SEPARATOR_HEIGHT)
	radius := spx(sc, max(0, th.radius))
	check_w := menu_check_col(s.menu_items, s.kind == .Select, sc, gap)
	margin_x := edge_margin_sc(c.width, sc)
	margin_y := edge_margin_sc(c.height, sc)
	avail_h := c.height - 2 * margin_y - 2 if c.height > 2 * margin_y else i32(0)
	if s.highlight >= 0 {
		s.highlight = clamp_int(s.highlight, 0, max(0, s.item_count - 1))
		if !item_selectable(s, s.highlight) {
			s.highlight = nearest_selectable(s, s.highlight)
		}
	}
	vis := menu_window_fit(s, row_h, avail_h)
	h := menu_panel_height(s, row_h)
	visible_h := max(0, sat_sub(h, 2))
	lane_w := spx(sc, menu_lane_w(menu_total_height(s, row_h), visible_h, th))
	content_w := menu_content_width(cfg, text, style, sc)
	desired_w := sat_add(sat_add(content_w, check_w), sat_add(2 * pad_h, spx(sc, 2)))
	desired_w = max(desired_w, max(max(0, s.anchor.w), spx(sc, 120)))
	desired_w = sat_add(desired_w, lane_w)
	w := min(desired_w, c.width - 2 * margin_x) if c.width > 2 * margin_x else c.width
	w = max(0, w)
	if lane_w > 0 && w <= lane_w + 2 {
		lane_w = 0
	}
	x, y := place_menu_origin(s, c, w, h, margin_x, margin_y, sc)
	rect := canvas.Rect{x, y, w, h}
	s.bounds_rect = rect
	s.row0 = canvas.Rect{sat_add(rect.x, 1), sat_add(rect.y, 1), max(0, sat_sub(sat_sub(rect.w, 2), lane_w)), row_h}
	s.geom_valid = true
	group := ui.panel_begin(l, rect, motion.appear_step(&s.appear, th.motion.mid, motion.MID_MS, -spx(sc, OPEN_RISE), now_ns))
	dl.fill_rounded_rect(l, rect, radius, th.surface)
	record_menu_rows(s, l, vis, th)
	if s.kind == .Select && cfg.selected >= 0 && cfg.selected < s.item_count {
		record_menu_check(s, l, cfg.selected, vis, pad_h, th)
	}
	record_menu_items(s, l, cfg, text, th, vis, check_w, pad_h, ascent, line_h, style)
	if lane_w > 0 {
		record_menu_scrollbar(s, l, th)
	} else {
		s.sb_lane = {}
		s.sb_thumb = {}
	}
	thc := th
	panel_outline := theme.control_outline_of(&thc)
	record_panel_border(l, rect, radius, panel_outline, panel_outline)
	ui.panel_end(l, group)
	record_submenus(s, l, c, cfg, text, th, now_ns)
	return true
}

@(private="file")
place_menu_origin :: proc(s: ^State, c: ^canvas.Canvas, w, h, margin_x, margin_y, sc: i32) -> (x, y: i32) {
	if s.kind == .Context_Menu {
		x = s.anchor.x
		if sat_add(x, w) > sat_sub(c.width, margin_x) {
			x = sat_sub(s.anchor.x, w)
		}
		y = s.anchor.y
		if sat_add(y, h) > sat_sub(c.height, margin_y) {
			y = sat_sub(s.anchor.y, h)
		}
		return clamp_axis(x, w, c.width, margin_x), clamp_axis(y, h, c.height, margin_y)
	}
	return clamp_axis(s.anchor.x, w, c.width, margin_x), anchored_y(s.anchor, h, c.height, margin_y, spx(sc, MENU_GAP))
}

@(private="file")
record_menu_scrollbar :: proc(s: ^State, l: ^dl.List, th: theme.Theme) {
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
	paint_w := max(1, i32((i64(lane_w) + 1) / 2))
	paint_x := sat_add(lane.x, max(0, (lane_w - paint_w) / 2))
	dl.fill_rect(l, {paint_x, lane.y, paint_w, lane.h}, th.track)
	thumb := canvas.Rect{paint_x, sat_add(lane.y, off), paint_w, thumb_h}
	dl.fill_rect(l, thumb, th.thumb)
	s.sb_lane = lane
	s.sb_thumb = {lane.x, thumb.y, lane_w, thumb_h}
}

@(private="file")
record_menu_rows :: proc(s: ^State, l: ^dl.List, vis: int, th: theme.Theme) {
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
				fill := th.pressed if s.arm == .Item && s.arm_index == idx else th.selection
				dl.fill_rect(l, rrect, fill)
			} else if s.arm == .Item && s.arm_index == idx {
				dl.fill_rect(l, rrect, th.pressed)
			} else if idx == s.hover_item {
				dl.fill_rect(l, rrect, th.hover)
			}
		}
		cy = sat_add(cy, rh)
	}
}

@(private="file")
record_menu_check :: proc(s: ^State, l: ^dl.List, selected: int, vis: int, pad_h: i32, th: theme.Theme) {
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
			sc := s.scale if s.scale > 0 else 1000
			box := spx(sc, 16)
			bx := sat_add(s.bounds_rect.x, sat_add(1, pad_h))
			by := sat_add(cy, (rh - box) / 2)
			u := f32(sc) / 1000
			pts := [3][2]f32{
				{f32(bx) + 3.5 * u, f32(by) + 8.5 * u},
				{f32(bx) + 6.5 * u, f32(by) + 11.5 * u},
				{f32(bx) + 12.5 * u, f32(by) + 4.5 * u},
			}
			dl.stroke_polyline(l, pts[:], f32(max(1, spx(sc, 2))), th.accent)
		}
		cy = sat_add(cy, rh)
	}
}

@(private="file")
record_menu_items :: proc(s: ^State, l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme, vis: int, check_w, pad_h, ascent, line_h: i32, style: ui.Text_Style) {
	cy := s.row0.y
	for row in 0..<vis {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			break
		}
		rh := row_height_at(s, idx)
		if len(s.menu_items) > 0 {
			record_menu_item_row(s, l, s.bounds_rect.x, s.row0, s.menu_items, s.menu_items[idx], text, th, cy, rh, check_w, pad_h, ascent, line_h, style, false)
		} else {
			base := baseline_in(cy, rh, ascent, line_h)
			tx := sat_add(s.row0.x, sat_add(pad_h, check_w))
			mw := max(0, sat_add(s.row0.w, -pad_h - pad_h - check_w))
			record_line_ellipsized(l, text, cfg.items[idx], tx, base, style, th.text, mw)
		}
		cy = sat_add(cy, rh)
	}
}

@(private="file")
record_check_mark :: proc(l: ^dl.List, bounds_x, cy, rh, pad_h: i32, radio: bool, th: theme.Theme, sc: i32) {
	box := spx(sc, 16)
	bx := sat_add(bounds_x, sat_add(1, pad_h))
	by := sat_add(cy, (rh - box) / 2)
	if radio {
		dl.fill_rect(l, {sat_add(bx, spx(sc, 4)), sat_add(by, spx(sc, 5)), spx(sc, 8), spx(sc, 6)}, th.accent)
		return
	}
	u := f32(sc) / 1000
	pts := [3][2]f32{
		{f32(bx) + 3.5 * u, f32(by) + 8.5 * u},
		{f32(bx) + 6.5 * u, f32(by) + 11.5 * u},
		{f32(bx) + 12.5 * u, f32(by) + 4.5 * u},
	}
	dl.stroke_polyline(l, pts[:], f32(max(1, spx(sc, 2))), th.accent)
}

@(private="file")
record_menu_item_row :: proc(s: ^State, l: ^dl.List, bounds_x: i32, row0: canvas.Rect, items: []Menu_Item, it: Menu_Item, text: ui.Text_Iface, th: theme.Theme, cy, rh, check_w, pad_h, ascent, line_h: i32, style: ui.Text_Style, is_sub: bool) {
	if it.separator {
		x1 := sat_add(row0.x, pad_h)
		x2 := sat_sub(sat_add(row0.x, row0.w), pad_h)
		if x2 > x1 {
			dl.fill_rect(l, {x1, sat_add(cy, rh / 2), sat_sub(x2, x1), 1}, th.border)
		}
		return
	}
	sc := s.scale if s.scale > 0 else 1000
	if it.checked && check_w > 0 {
		record_check_mark(l, bounds_x, cy, rh, pad_h, it.radio, th, sc)
	}
	ink := menu_item_ink(it, th)
	base := baseline_in(cy, rh, ascent, line_h)
	slot := menu_icon_slot(items, sc)
	tx := sat_add(row0.x, sat_add(pad_h, sat_add(check_w, slot)))
	if !ui.icon_ref_empty(it.icon_ref) {
		isz := min(spx(sc, MENU_ICON_SIZE), max(1, rh - spx(sc, 6)))
		ix := sat_add(row0.x, sat_add(pad_h, check_w))
		ui.record_icon_ref(l, it.icon_ref, ix, sat_add(cy, (rh - isz) / 2), isz, ink)
	}
	arrow_w: i32 = spx(sc, 12) if len(it.children) > 0 else 0
	mw := max(0, sat_sub(sat_sub(sat_sub(row0.w, pad_h), sat_add(pad_h, sat_add(check_w, slot))), arrow_w))
	hint := it.shortcut
	if len(hint) == 0 && len(it.action) > 0 && s.shortcut_ctx != nil {
		hint = ui.shortcut_text_of(s.shortcut_ctx, it.action, s.shortcut_buf)
	}
	sw: i32 = 0
	if len(hint) > 0 {
		sw = measure_w(text, hint, style)
		mw = max(0, mw - sw - spx(sc, SHORTCUT_GAP))
	}
	record_line_ellipsized(l, text, it.label, tx, base, style, ink, mw)
	if sw > 0 {
		hint_col := menu_item_ink(it, th) if it.danger else (th.disabled if it.disabled else th.muted)
		sx := sat_sub(sat_sub(sat_sub(sat_add(row0.x, row0.w), pad_h), arrow_w), sw)
		record_line_ellipsized(l, text, hint, sx, base, style, hint_col, sw)
	}
	if arrow_w > 0 {
		ax := sat_sub(sat_sub(sat_add(row0.x, row0.w), pad_h), spx(sc, 8))
		mid := sat_add(cy, rh / 2)
		dy := f32(spx(sc, 4))
		dx := f32(spx(sc, 6))
		lw := f32(max(1, spx(sc, 2)))
		if is_sub {
			pts := [2][2]f32{{f32(ax), f32(mid) - dy}, {f32(ax) + dx, f32(mid)}}
			dl.stroke_polyline(l, pts[:], lw, ink)
			dl.stroke_line(l, f32(ax) + dx, f32(mid), f32(ax), f32(mid) + dy, lw, ink)
		} else {
			dl.stroke_line(l, f32(ax), f32(mid) - dy, f32(ax) + dx, f32(mid), lw, ink)
			dl.stroke_line(l, f32(ax) + dx, f32(mid), f32(ax), f32(mid) + dy, lw, ink)
		}
	}
}

@(private="file")
record_submenus :: proc(s: ^State, l: ^dl.List, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, now_ns: u64) {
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
		avail_h := c.height - 2 * margin_y - 2 if c.height > 2 * margin_y else i32(0)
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
		desired_w := max(sat_add(sat_add(content_w, check_w), sat_add(2 * pad_h, spx(sc, 2))), spx(sc, 120))
		desired_w = sat_add(desired_w, lane_w)
		w := max(0, min(desired_w, c.width - 2 * margin_x) if c.width > 2 * margin_x else desired_w)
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
		group := ui.panel_begin(l, rect, motion.appear_step(&f.appear, th.motion.mid, motion.MID_MS, -spx(sc, OPEN_RISE), now_ns))
		dl.fill_rounded_rect(l, rect, radius, th.surface)
		record_sub_rows(f, l, th)
		cy := f.row0.y
		for row in 0..<f.visible_n {
			idx := f.scroll_off + row
			if idx < 0 || idx >= len(f.items) {
				break
			}
			rh := sub_row_height(f.items, idx, f.row_h, f.sep_h)
			record_menu_item_row(s, l, f.bounds.x, f.row0, f.items, f.items[idx], text, th, cy, rh, check_w, pad_h, ascent, line_h, style, true)
			cy = sat_add(cy, rh)
		}
		if lane_w > 0 {
			record_sub_scrollbar(f, l, th, sc)
		}
		thc := th
		panel_outline := theme.control_outline_of(&thc)
		record_panel_border(l, rect, radius, panel_outline, panel_outline)
		ui.panel_end(l, group)
	}
}

@(private="file")
record_sub_rows :: proc(f: ^Sub_Frame, l: ^dl.List, th: theme.Theme) {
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
				fill := th.pressed if f.armed && f.arm_idx == idx else th.selection
				dl.fill_rect(l, rrect, fill)
			} else if f.armed && f.arm_idx == idx {
				dl.fill_rect(l, rrect, th.pressed)
			} else if idx == f.hover {
				dl.fill_rect(l, rrect, th.hover)
			}
		}
		cy = sat_add(cy, rh)
	}
}

@(private="file")
record_sub_scrollbar :: proc(f: ^Sub_Frame, l: ^dl.List, th: theme.Theme, sc: i32) {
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
	paint_w := max(1, i32((i64(lane_w) + 1) / 2))
	paint_x := sat_add(lane_x, max(0, (lane_w - paint_w) / 2))
	lane_y := sat_add(f.bounds.y, 1)
	dl.fill_rect(l, {paint_x, lane_y, paint_w, visible_h}, th.track)
	dl.fill_rect(l, {paint_x, sat_add(lane_y, off), paint_w, thumb_h}, th.thumb)
}
