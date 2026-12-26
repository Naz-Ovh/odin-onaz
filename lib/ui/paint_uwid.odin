// Painting for the U11 widgets (combo_box, tree_view,
// collapsing_header). Number input reuses paint_text_field.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import "onaz:ui/motion"
import theme "onaz:ui/theme"

// ---- combo box ----

paint_combo_box :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	rad := scale_px(ctx, theme.radius_m_of(ctx.theme))
	focused := idx == ctx.focus_idx && n.generation == ctx.focus_gen && !n.c_disabled
	fill := ctx.theme.surface
	if n.c_disabled {
		fill = disabled_bg_of(ctx)
	} else if u32(n.c_style.bg) != 0 {
		fill = n.c_style.bg
	}
	dl.fill_rounded_rect(ctx.dl, rect, rad, fill)
	if focused {
		paint_border_corners(ctx, rect, canvas.corners_all(rad), ctx.theme.focus, ctx.theme.focus)
	} else if n.c_disabled {
		paint_border_corners(ctx, rect, canvas.corners_all(rad), ctx.theme.border, ctx.theme.border)
	} else {
		main := theme.line_strong_of(ctx.theme)
		paint_border_corners(ctx, rect, canvas.corners_all(rad), main, main)
	}
	pad := cpad_px(ctx, n)
	style := committed_style(ctx, n, false)
	ascent, descent, line_h := ctx.text.metrics(ctx.text.ctx, style)
	base := rect.y + ascent + max(0, (rect.h - line_h) / 2)
	chev := combo_chevron_rect(ctx, n)
	max_w := max(0, rect.w - 2 * pad - chev.w)
	text := committed_text(ctx, n)
	color := ctx.theme.text
	if n.c_disabled {
		color = ctx.theme.disabled
	} else if u32(n.c_style.ink) != 0 {
		color = n.c_style.ink
	}
	err: Error = nil
	lo, hi, ime_active := ime_range(ctx, n)
	if ime_active && !n.c_disabled {
		x := rect.x + pad
		avail := max_w
		if e := draw_text(ctx, x, base, text[:lo], style, color, avail); e != nil && err == nil {
			err = e
		}
		x = sat_add(x, text_w_or(ctx, text[:lo], style))
		pre_w := text_w_or(ctx, ime_text(ctx), style)
		slo, shi := ime_disp_sel(ctx, n)
		_ = shi
		if shi > slo {
			sx0 := sat_add(x, text_w_or(ctx, ime_text(ctx)[:clamp(ctx.ime_cb, 0, i32(ctx.ime_len))], style))
			sx1 := sat_add(x, text_w_or(ctx, ime_text(ctx)[:clamp(ctx.ime_ce, 0, i32(ctx.ime_len))], style))
			if sx1 > sx0 {
				top := rect.y + max(0, (rect.h - line_h) / 2)
				dl.fill_rect(ctx.dl, {sx0, top, sx1 - sx0, line_h}, ctx.theme.selection)
			}
		}
		if e := draw_text(ctx, x, base, ime_text(ctx), style, color, max(0, avail - (x - rect.x - pad))); e != nil && err == nil {
			err = e
		}
		ime_paint_underline(ctx, x, base, descent, pre_w, color)
		x = sat_add(x, pre_w)
		if e := draw_text(ctx, x, base, text[hi:], style, color, max(0, avail - (x - rect.x - pad))); e != nil && err == nil {
			err = e
		}
		if focused {
			cx := text_x_for_ime_caret(ctx, n, rect, pad, style)
			top := base - ascent
			dl.fill_rect(ctx.dl, {cx, top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.focus)
		}
	} else {
		display_text := text
		dcolor := color
		if len(display_text) == 0 {
			display_text = n.c_ph
			if !n.c_disabled {
				dcolor = ctx.theme.muted
			}
		}
		if focused && text != "" {
			slo := min(n.caret, n.anchor)
			shi := max(n.caret, n.anchor)
			if slo != shi {
				x0 := text_x_for_field(ctx, n, rect, pad, slo, style)
				x1 := text_x_for_field(ctx, n, rect, pad, shi, style)
				if x1 > x0 {
					bw := max(1, scale_px(ctx, 1))
					interior := canvas.Rect{rect.x + bw, rect.y + bw, max(0, rect.w - 2 * bw), max(0, rect.h - 2 * bw)}
					sel := rect_inter({x0, rect.y + max(0, (rect.h - line_h) / 2), x1 - x0, line_h}, interior)
					if rect_area(sel) {
						dl.fill_rect(ctx.dl, sel, ctx.theme.selection)
					}
				}
			}
		}
		if e := draw_text(ctx, rect.x + pad, base, display_text, style, dcolor, max_w); e != nil && err == nil {
			err = e
		}
		if focused {
			cx := text_x_for_field(ctx, n, rect, pad, n.caret, style)
			top := base - ascent
			dl.fill_rect(ctx.dl, {cx, top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.focus)
		}
	}
	// Chevron toggle glyph.
	if chev.w > 0 {
		ccol := ctx.theme.muted
		if n.c_disabled {
			ccol = ctx.theme.disabled
		}
		lt_record_chevron(ctx.dl, chev, .Up if n.c_value else .Down, ccol)
	}
	// The dropdown is NOT painted here: paint_combo_popups
	// runs after all nodes (top layer pass in paint_frame).
	return err
}

// paint_combo_popups is the deferred popup-layer pass: every
// open combo's panel records over all base widgets.
paint_combo_popups :: proc(ctx: ^Context) {
	for idx in 1..<len(ctx.nodes) {
		n := &ctx.nodes[idx]
		if !n.used || n.staged_new || n.kind != .Combo_Box || !n.c_value || n.c_disabled || !n.c_visible {
			continue
		}
		style := committed_style(ctx, n, false)
		// The fade starts with the first paint of the list.
		if e := anim_entry_for_node(ctx, n); e != nil && e.start[.Value] == ANIM_UNSHOWN {
			e.start[.Value] = ctx.anim_now_ns
		}
		_ = paint_combo_dropdown(ctx, n, style)
	}
}

rect_union :: proc(a: canvas.Rect, b: canvas.Rect) -> canvas.Rect {
	x0 := min(a.x, b.x)
	y0 := min(a.y, b.y)
	x1 := max(sat_add(a.x, a.w), sat_add(b.x, b.w))
	y1 := max(sat_add(a.y, a.h), sat_add(b.y, b.h))
	return {x0, y0, sat_i32(i64(x1) - i64(x0)), sat_i32(i64(y1) - i64(y0))}
}

text_w_or :: proc(ctx: ^Context, s: string, style: Text_Style) -> i32 {
	w, err := measure_w_cached(ctx, s, style)
	if err != nil {
		return 0
	}
	return max(0, w)
}

paint_combo_dropdown :: proc(ctx: ^Context, n: ^Node, style: Text_Style) -> Error {
	query := committed_text(ctx, n)
	buf_idx: [COMBO_FILTER_CAP]i32
	count := combo_filter_committed(ctx, n, query, buf_idx[:])
	shown := combo_shown_count(ctx, n, count)
	if shown <= 0 {
		return nil
	}
	panel := combo_dropdown_rect(ctx, n, shown)
	group := panel_begin(ctx.dl, panel, motion.pose_of(anim_value_t(ctx, n), -scale_px(ctx, 4)))
	defer panel_end(ctx.dl, group)
	rad := scale_px(ctx, theme.radius_s_of(ctx.theme))
	dl.fill_rounded_rect(ctx.dl, panel, rad, ctx.theme.surface)
	main := theme.line_strong_of(ctx.theme)
	paint_border_corners(ctx, panel, canvas.corners_all(rad), main, main)
	rh := combo_row_h(ctx, n)
	base_pos := combo_window_base(n.c_active, shown, count)
	pad := max(1, scale_px(ctx, 6))
	var_err: Error = nil
	item_buf: [256]u8
	for row_off: i32 = 0; row_off < shown; row_off += 1 {
		pos := base_pos + row_off
		if pos >= count {
			break
		}
		item_idx := buf_idx[pos]
		row_rect := canvas.Rect{panel.x + max(1, scale_px(ctx, 1)), sat_add(sat_add(panel.y, max(1, scale_px(ctx, 1))), sat_i32(i64(row_off) * i64(rh))), max(0, panel.w - 2 * max(1, scale_px(ctx, 1))), rh}
		text := Combo_Item_Fn(n.c_get_row)(n.c_user, int(item_idx), item_buf[:])
		ink := ctx.theme.text
		if pos == n.c_active {
			dl.fill_rect(ctx.dl, row_rect, ctx.theme.accent)
			ink = primary_ink(ctx, ctx.theme.accent)
		}
		tx := row_rect.x + pad
		base := baseline_for(ctx, row_rect, style)
		if e := draw_text(ctx, tx, base, text, style, ink, max(0, row_rect.x + row_rect.w - pad - tx)); e != nil && var_err == nil {
			var_err = e
		}
	}
	return var_err
}

// ---- tree view ----

paint_tree_view :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	dl.fill_rect(ctx.dl, rect, ctx.theme.surface)
	rad := scale_px(ctx, theme.radius_m_of(ctx.theme))
	paint_border_corners(ctx, rect, canvas.corners_all(rad), theme.line_strong_of(ctx.theme), theme.line_strong_of(ctx.theme))
	if g, ok := lt_scrollbar_geom(ctx, idx); ok {
		dl.fill_rect(ctx.dl, g.track, ctx.theme.track)
	}
	first, last := lt_visible_range(ctx, n)
	style := committed_style(ctx, n, false)
	pad := lt_cell_pad(ctx)
	var_err: Error = nil
	buf: [256]u8
	body_rect := canvas.Rect{rect.x, lt_body_top(ctx, n), max(0, rect.w - lt_lane_w(ctx, n)), lt_body_h(ctx, n)}
	layer_pushed := false
	if rect_area(body_rect) {
		layer_pushed = dl.push_layer_screen(ctx.dl, scroll_layer_key(idx, n.generation), body_rect, {-h_eff_scroll(ctx, n), -lt_eff_scroll(ctx, n)})
	}
	for row in first..<last {
		data := tree_row_of(ctx, n, row, buf[:])
		data.checkable = data.checkable || n.c_indet
		rrect := lt_row_rect(ctx, n, row)
		if !rect_area(rect_inter(rrect, rect)) {
			continue
		}
		selected := row == n.c_active
		if selected {
			dl.fill_rect(ctx.dl, rrect, lt_sel_fill(ctx, n))
		} else if n.hovered && !n.c_disabled && row == lt_hover_row(ctx, n) {
			dl.fill_rect(ctx.dl, rrect, ctx.theme.hover)
		}
		ink := ctx.theme.text
		if n.c_disabled {
			ink = ctx.theme.disabled
		} else if selected {
			ink = lt_sel_ink(ctx, n, ctx.theme.text)
		}
		chev_x := sat_add(rrect.x, tree_indent_px(ctx, n, data))
		if data.has_children {
			sz := min(scale_px(ctx, TREE_CHEV), max(0, rrect.h))
			chev := canvas.Rect{chev_x, sat_add(rrect.y, max(0, (rrect.h - sz) / 2)), sz, sz}
			lt_record_chevron(ctx.dl, chev, .Down if data.expanded else .Right, ink)
		}
		if data.checkable {
			box := tree_check_rect(ctx, canvas.Rect{chev_x, rrect.y, rrect.w, rrect.h}, data)
			paint_tree_check(ctx, n, box, data.check, ink)
		}
		tx := tree_text_x(ctx, rrect, n, data)
		base := baseline_for(ctx, rrect, style)
		if e := draw_text(ctx, tx, base, data.label, style, ink, max(0, rrect.x + rrect.w - pad - tx)); e != nil && var_err == nil {
			var_err = e
		}
	}
	if layer_pushed {
		_ = dl.pop_layer(ctx.dl)
	}
	if g, ok := lt_scrollbar_geom(ctx, idx); ok {
		dl.fill_rect(ctx.dl, g.thumb, ctx.theme.thumb)
	}
	return var_err
}

// paint_tree_check paints the tri-state box (the check-cell
// look from list_table_check.odin).
paint_tree_check :: proc(ctx: ^Context, n: ^Node, box: canvas.Rect, state: Check_State, ink: canvas.Color) {
	if box.w <= 0 || box.h <= 0 {
		return
	}
	rad := min(scale_px(ctx, ctx.theme.radius), min(box.w, box.h) / 2)
	if n.c_disabled {
		dl.fill_rounded_rect(ctx.dl, box, rad, disabled_bg_of(ctx))
		paint_border(ctx, box, rad, ctx.theme.border, ctx.theme.border)
	} else if state != .Unchecked {
		dl.fill_rounded_rect(ctx.dl, box, rad, ctx.theme.accent)
		paint_border(ctx, box, rad, ctx.theme.accent, shade(ctx.theme.accent, 7, 10))
	} else {
		dl.fill_rounded_rect(ctx.dl, box, rad, ctx.theme.surface)
		paint_border(ctx, box, rad, border_bottom_of(ctx), border_bottom_of(ctx))
	}
	mark := ink
	if state == .Unchecked {
		return
	}
	// On accent fills the mark is the primary ink, like check cells.
	if !n.c_disabled && state != .Unchecked {
		mark = primary_ink(ctx, ctx.theme.accent)
		if u32(mark) == 0 {
			mark = ctx.theme.text
		}
	}
	bw, bh := f32(box.w), f32(box.h)
	bx, by := f32(box.x), f32(box.y)
	lw := f32(max(1, scale_px(ctx, 2)))
	switch state {
	case .Checked:
		pts := [3][2]f32{{bx + 0.22 * bw, by + 0.53 * bh}, {bx + 0.41 * bw, by + 0.72 * bh}, {bx + 0.78 * bw, by + 0.28 * bh}}
		dl.stroke_polyline(ctx.dl, pts[:], lw, mark)
	case .Partial:
		dl.stroke_line(ctx.dl, bx + 0.22 * bw, by + 0.5 * bh, bx + 0.78 * bw, by + 0.5 * bh, lw, mark)
	case .Unchecked:
	}
}

// ---- collapsing header ----

paint_collapsing_header :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	strip := collapsing_header_strip(ctx, n)
	rad := scale_px(ctx, theme.radius_m_of(ctx.theme))
	fill := ctx.theme.surface
	if !n.c_disabled && (n.pressed || (n.hovered && ctx.ptr_valid && rect_contains(strip, ctx.ptr_x, ctx.ptr_y))) {
		fill = ctx.theme.hover
	}
	if u32(n.c_style.bg) != 0 && !n.c_disabled {
		fill = n.c_style.bg
	}
	if n.c_value {
		// Whole section surface; body children paint over it.
		dl.fill_rounded_rect(ctx.dl, rect, rad, fill)
	} else {
		dl.fill_rounded_rect(ctx.dl, strip, rad, fill)
	}
	main := theme.line_strong_of(ctx.theme)
	if n.c_disabled {
		main = ctx.theme.border
	}
	if n.c_value {
		paint_border_corners(ctx, rect, canvas.corners_all(rad), main, main)
	} else {
		paint_border_corners(ctx, strip, canvas.corners_all(rad), main, main)
	}
	style := committed_style(ctx, n, true)
	pad := cpad_px(ctx, n)
	chev_sz := min(scale_px(ctx, TREE_CHEV), strip.h)
	chev := canvas.Rect{rect.x + pad, rect.y + max(0, (strip.h - chev_sz) / 2), chev_sz, chev_sz}
	ink := ctx.theme.text
	if n.c_disabled {
		ink = ctx.theme.disabled
	} else if u32(n.c_style.ink) != 0 {
		ink = n.c_style.ink
	}
	lt_record_chevron(ctx.dl, chev, .Down if n.c_value else .Right, ink)
	tx := sat_add(chev.x + chev.w, scale_px(ctx, TREE_GAP))
	base := baseline_for(ctx, strip, style)
	return draw_text(ctx, tx, base, n.c_text, style, ink, max(0, rect.x + rect.w - pad - tx))
}

// ---- opening panels ----

// PANEL_LAYER_KEY names the layers of moving panels.
@(private = "file")
PANEL_LAYER_KEY :: u64(0x9a9e_1000_0000_0001)

// Panel_Group is what panel_begin pushed and panel_end has to pop.
Panel_Group :: struct {
	layers: u8,
	faded:  bool,
}

// panel_begin draws what follows, up to panel_end, in pose. rect is the
// panel's final rect. A settled pose pushes nothing.
panel_begin :: proc(l: ^dl.List, rect: canvas.Rect, pose: motion.Pose) -> (g: Panel_Group) {
	if pose.dy != 0 {
		moved := rect_union(rect, {rect.x, sat_add(rect.y, pose.dy), rect.w, rect.h})
		// Two layers: a moving layer at the top level would be taken
		// for a scrolled area and blitted.
		if dl.push_layer(l, PANEL_LAYER_KEY, moved, {}) {
			g.layers = 1
			if dl.push_layer(l, PANEL_LAYER_KEY, moved, {0, pose.dy}) {
				g.layers = 2
			}
		}
	}
	if pose.opacity != 255 {
		g.faded = dl.push_opacity(l, pose.opacity)
	}
	return g
}

// panel_end closes the group of the matching panel_begin.
panel_end :: proc(l: ^dl.List, g: Panel_Group) {
	if g.faded {
		_ = dl.pop_opacity(l)
	}
	for _ in 0 ..< g.layers {
		_ = dl.pop_layer(l)
	}
}
