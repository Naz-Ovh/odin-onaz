// Painting for virtualized list/table (ui/list_table.odin).
// Only rows in the visible range invoke the caller callbacks,
// with a stack [256]u8 scratch buffer: zero heap steady state.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

lt_cell_pad :: proc(ctx: ^Context) -> i32 {
	return max(1, scale_px(ctx, 10))
}

// lt_scrollbar_geom is scrollbar_geom for List/Table: the lane
// spans the scrollable body (below the sticky table header),
// the painted track/thumb are the slim centred rects.
lt_scrollbar_geom :: proc(ctx: ^Context, idx: i32) -> (Scrollbar_Geom, bool) {
	g: Scrollbar_Geom
	if idx <= 0 || int(idx) >= len(ctx.nodes) {
		return g, false
	}
	n := &ctx.nodes[idx]
	if n.kind != .List && n.kind != .Table && n.kind != .Tree_View {
		return g, false
	}
	rect := n.c_rect
	body_top := lt_body_top(ctx, n)
	body_h := lt_body_h(ctx, n)
	content := lt_rows_px(ctx, n.c_cols, n.c_min_first)
	if !n.used || n.staged_new || !n.c_visible || n.c_disabled || rect.w <= 0 || body_h <= 0 || content <= body_h {
		return g, false
	}
	sw := scale_px(ctx, ctx.theme.scrollbar_w)
	if sw <= 0 || rect.w <= sw {
		return g, false
	}
	max_scroll64 := i64(content) - i64(body_h)
	thumb_h64 := i64(body_h) * i64(body_h) / i64(content)
	if min_thumb := i64(scale_px(ctx, 12)); thumb_h64 < min_thumb {
		thumb_h64 = min_thumb
	}
	if thumb_h64 > i64(body_h) {
		thumb_h64 = i64(body_h)
	}
	if thumb_h64 < 1 {
		thumb_h64 = 1
	}
	thumb_h := i32(thumb_h64)
	travel64 := i64(body_h) - thumb_h64
	scroll64 := clamp(i64(n.scroll_y), 0, max_scroll64)
	thumb_off := i32((travel64 * scroll64 + max_scroll64 / 2) / max_scroll64)
	lane_x := sat_i32(i64(rect.x) + i64(rect.w) - i64(sw))
	paint_w := scrollbar_thumb_w(ctx, sw)
	paint_x := sat_i32(i64(lane_x) + i64(sw - paint_w) / 2)
	thumb_y := sat_i32(i64(body_top) + i64(thumb_off))
	g.lane = {lane_x, body_top, sw, body_h}
	g.track = {paint_x, body_top, paint_w, body_h}
	g.thumb = {paint_x, thumb_y, paint_w, thumb_h}
	g.thumb_lane = {lane_x, thumb_y, sw, thumb_h}
	g.travel = i32(travel64)
	g.max_scroll = i32(max_scroll64)
	visible := rect_inter(rect, rect_inter(n.c_clip, ancestor_clip_of(ctx, lt_index_of(ctx, n))))
	g.hit_lane = rect_inter(g.lane, visible)
	return g, true
}

lt_lane_w :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if g, ok := lt_scrollbar_geom(ctx, lt_index_of(ctx, n)); ok {
		return g.lane.w
	}
	return 0
}

lt_hover_row :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.c_disabled || !n.hovered || !ctx.ptr_valid {
		return -1
	}
	row := lt_row_at(ctx, n, ctx.ptr_x, ctx.ptr_y)
	if row >= 0 && row != n.c_active {
		return row
	}
	return -1
}

lt_text_x :: proc(ctx: ^Context, cell: canvas.Rect, text: string, style: Text_Style, align: Table_Align, pad: i32) -> i32 {
	if align == .Left {
		return cell.x + pad
	}
	tw, err := measure_w_cached(ctx, text, style)
	if err != nil {
		return cell.x + pad
	}
	if align == .Center {
		return cell.x + max(pad, (cell.w - tw) / 2)
	}
	return cell.x + cell.w - pad - tw
}

lt_draw_cell :: proc(ctx: ^Context, cell: canvas.Rect, text: string, style: Text_Style, color: canvas.Color, align: Table_Align) -> Error {
	if len(text) == 0 || cell.w <= 0 || cell.h <= 0 {
		return nil
	}
	pad := lt_cell_pad(ctx)
	tx := lt_text_x(ctx, cell, text, style, align, pad)
	base := baseline_for(ctx, cell, style)
	return draw_text(ctx, tx, base, text, style, color, max(0, cell.x + cell.w - pad - tx))
}

lt_row_rect :: proc(ctx: ^Context, n: ^Node, row: i32) -> canvas.Rect {
	row_h := lt_row_h_dev(ctx, n)
	top := sat_add(lt_body_top(ctx, n), sat_i32(i64(row) * i64(row_h) - i64(lt_eff_scroll(ctx, n))))
	w := max(0, n.c_rect.w - lt_lane_w(ctx, n))
	if n.kind == .Table {
		w = max(w, h_content_w(ctx, n)) // a fill reaches the frame, not only the last column
	}
	x := sat_i32(i64(n.c_rect.x) - i64(h_eff_scroll(ctx, n)))
	return {x, top, w, row_h}
}

// lt_sel_fill is the cursor-row fill: opts.style.bg when set
// (a translucent value washes over the surface), else the
// theme's selected-row tint.
lt_sel_fill :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	if u32(n.c_style.bg) != 0 {
		return n.c_style.bg
	}
	return theme.accent_sel_of(ctx.theme)
}

// lt_sel_ink resolves cursor-row ink over the normal ink: an
// explicit style.ink wins, else the normal ink stays.
lt_sel_ink :: proc(ctx: ^Context, n: ^Node, normal: canvas.Color) -> canvas.Color {
	if u32(n.c_style.ink) != 0 {
		return n.c_style.ink
	}
	return normal
}

lt_paint_row_bg :: proc(ctx: ^Context, n: ^Node, row: i32, rect: canvas.Rect) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	// Extra selected rows paint the selection tint underneath;
	// the cursor row (n.c_active; -1 = no selection) paints its
	// own fill over any tint.
	if sel_contains(n.c_sel, int(row)) && n.c_sel.contains != nil && !n.c_disabled && row != n.c_active {
		dl.fill_rect(ctx.dl, rect, ctx.theme.selection)
	}
	if row == n.c_active && !n.c_disabled {
		dl.fill_rect(ctx.dl, rect, lt_sel_fill(ctx, n))
		if u32(n.c_style.border) != 0 {
			// Left accent marker (style.border), pinned to the
			// visible left edge so horizontal scrolling cannot
			// carry it off-screen.
			mw := n.c_mark_w
			if mw <= 0 {
				mw = 3
			}
			w := min(scale_px(ctx, mw), rect.w)
			if w > 0 {
				mx := rect.x
				left := n.c_rect.x + (max(1, scale_px(ctx, BORDER_W)) if lt_framed(n) else 0)
				if mx < left {
					mx = left
				}
				dl.fill_rect(ctx.dl, {mx, rect.y, w, rect.h}, n.c_style.border)
			}
		}
	} else if row == lt_hover_row(ctx, n) {
		dl.fill_rect(ctx.dl, rect, theme.hover_weak_of(ctx.theme))
	}
}

lt_row_color :: proc(ctx: ^Context, n: ^Node, row: i32) -> canvas.Color {
	if n.c_disabled {
		return ctx.theme.disabled
	}
	if row == n.c_active {
		return lt_sel_ink(ctx, n, ctx.theme.text)
	}
	return ctx.theme.text
}

// lt_framed reports whether a list or table draws a frame; a flat table
// has none.
lt_framed :: #force_inline proc(n: ^Node) -> bool {
	return !(n.kind == .Table && n.c_bordered)
}

// lt_corner_inset is how far below the frame top (and above its bottom)
// a square fill, one border in from the sides, stays inside a corner of
// radius rad.
lt_corner_inset :: proc(rad, bw: i32) -> i32 {
	inset := bw
	across := i64(2 * (rad - bw) - 1)
	for inset < rad {
		down := i64(2 * (rad - inset) - 1)
		if across * across + down * down <= 4 * i64(rad) * i64(rad) {
			break
		}
		inset += 1
	}
	return inset
}

paint_list_table :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	if !dl.push_clip(ctx.dl, rect) {
		return Ui_Error.Bad_Input
	}
	defer { _ = dl.pop_clip(ctx.dl) }
	rad := min(scale_px(ctx, ctx.theme.radius), min(rect.w, rect.h) / 2)
	if radius, ok := n.c_style.radius.?; ok {
		rad = min(scale_px(ctx, max(0, radius)), min(rect.w, rect.h) / 2)
	}
	framed := lt_framed(n)
	bw := max(1, scale_px(ctx, BORDER_W))
	// The frame goes first and every fill stays inside it: a command over
	// the whole box after the rows would turn off the scroll blit.
	if framed {
		paint_border(ctx, rect, rad, ctx.theme.border, ctx.theme.border)
	}
	var_err: Error = nil
	if n.kind == .Table {
		if e := paint_table_header(ctx, n, rad); e != nil {
			var_err = e
		}
	}
	body_w := rect.w if n.kind == .Table else max(0, rect.w - lt_lane_w(ctx, n))
	body_rect := canvas.Rect{rect.x, lt_body_top(ctx, n), body_w, lt_body_h(ctx, n)}
	// Row fills stay inside the frame and its corners.
	inner := rect
	if framed {
		inner = inset_rect_xy(rect, bw, lt_corner_inset(rad, bw))
		body_rect = rect_inter(body_rect, inner)
		if !dl.push_clip(ctx.dl, inner) {
			return Ui_Error.Bad_Input
		}
	}
	want_layer := rect_area(body_rect) && (n.kind == .Table || i64(body_rect.w) * i64(body_rect.h) * 4 < 8 * 1024 * 1024)
	layer_pushed := false
	if want_layer {
		layer_pushed = dl.push_layer_screen(
			ctx.dl,
			scroll_layer_key(idx, n.generation),
			body_rect,
			{-h_eff_scroll(ctx, n), -lt_eff_scroll(ctx, n)},
		)
	}
	if e := paint_lt_rows(ctx, n); e != nil && var_err == nil {
		var_err = e
	}
	if layer_pushed {
		_ = dl.pop_layer(ctx.dl)
	}
	if framed {
		_ = dl.pop_clip(ctx.dl)
	}
	if g, ok := lt_scrollbar_geom(ctx, idx); ok {
		paint_thumb(ctx, g.thumb)
	}
	paint_h_scrollbar(ctx, idx)
	return var_err
}

paint_lt_rows :: proc(ctx: ^Context, n: ^Node) -> Error {
	first, last := lt_visible_range(ctx, n)
	style := committed_style(ctx, n, false)
	buf: [256]u8
	var_err: Error = nil
	for row in first..<last {
		rrect := lt_row_rect(ctx, n, row)
		lt_paint_row_bg(ctx, n, row, rrect)
		text := ""
		if n.kind == .Table {
			if e := paint_table_row_cells(ctx, n, row, rrect, style, &buf); e != nil && var_err == nil {
				var_err = e
			}
			if rrect.h > 0 && rrect.w > 0 {
				bw := max(1, scale_px(ctx, 1))
				dl.fill_rect(ctx.dl, {rrect.x, rrect.y + rrect.h - bw, rrect.w, bw}, theme.grid_line_of(ctx.theme))
			}
			continue
		}
		if n.c_get_row != nil {
			text = n.c_get_row(n.c_user, int(row), buf[:])
		}
		if e := lt_draw_cell(ctx, rrect, text, style, lt_row_color(ctx, n, row), .Left); e != nil && var_err == nil {
			var_err = e
		}
	}
	return var_err
}

paint_table_row_cells :: proc(ctx: ^Context, n: ^Node, row: i32, rrect: canvas.Rect, style: Text_Style, buf: ^[256]u8) -> Error {
	if n.c_get_rich != nil {
		return lt_paint_rich_row_cells(ctx, n, row, rrect, buf)
	}
	var_err: Error = nil
	count := lt_col_count_c(n)
	for col: i32 = 0; col < count; col += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, col)
		if !ok {
			continue
		}
		cell := canvas.Rect{cx, rrect.y, cw, rrect.h}
		text := ""
		if n.c_get_cell != nil {
			text = n.c_get_cell(n.c_user, int(row), int(col), buf[:])
		}
		align := n.c_table_cols[col].align
		if e := lt_draw_cell(ctx, cell, text, style, lt_row_color(ctx, n, row), align); e != nil && var_err == nil {
			var_err = e
		}
	}
	return var_err
}

paint_table_header :: proc(ctx: ^Context, n: ^Node, rad: i32) -> Error {
	rect := n.c_rect
	hh := lt_header_h(ctx)
	if hh <= 0 || rect.w <= 0 {
		return nil
	}
	flat := n.c_bordered
	bw := max(1, scale_px(ctx, BORDER_W))
	// The header spans the scrollbar lane too, up to the frame.
	header := canvas.Rect{rect.x, rect.y, rect.w, hh}
	if lt_framed(n) {
		header = {rect.x + bw, rect.y + bw, max(0, rect.w - 2 * bw), max(0, hh - bw)}
		inner := max(0, rad - bw)
		dl.fill_rounded_rect_corners(ctx.dl, header, {tl = inner, tr = inner}, ctx.theme.surface)
	} else {
		dl.fill_rect(ctx.dl, header, ctx.theme.surface)
	}
	dl.fill_rect(ctx.dl, {header.x, rect.y + hh - bw, header.w, bw}, theme.grid_line_of(ctx.theme))
	style := text_style(ctx, false)
	style.size_px = max(1, scale_px(ctx, theme.type_muted_of(ctx.theme)))
	style.weight = 500
	pad := lt_cell_pad(ctx)
	var_err: Error = nil
	count := lt_col_count_c(n)
	for col: i32 = 0; col < count; col += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, col)
		if !ok || cw <= 0 {
			continue
		}
		cell := canvas.Rect{cx, rect.y, cw, hh}
		coldef := n.c_table_cols[col]
		title := coldef.title
		colr := ctx.theme.muted
		if n.c_disabled {
			colr = ctx.theme.disabled
		}
		if e := lt_draw_cell(ctx, cell, title, style, colr, coldef.align); e != nil && var_err == nil {
			var_err = e
		}
		if col == n.c_gap_x && n.c_gap_x >= 0 {
			arrow := "^" if !n.c_value else "v"
			tw, _ := measure_w_cached(ctx, title, style)
			cell_w := cw
			tx := lt_text_x(ctx, cell, title, style, coldef.align, pad)
			ax := tx + tw + scale_px(ctx, 4)
			max_x := cell.x + cell_w - pad - scale_px(ctx, 6)
			if ax < max_x {
				base := baseline_for(ctx, cell, style)
				if e := draw_text(ctx, ax, base, arrow, style, colr, max(0, max_x - ax)); e != nil && var_err == nil {
					var_err = e
				}
			}
		}
		if !flat && col + 1 < count {
			boundary := sat_add(cx, cw)
			dx := boundary - bw / 2
			dl.fill_rect(ctx.dl, {dx, rect.y, bw, hh}, ctx.theme.border)
		}
	}
	return var_err
}
