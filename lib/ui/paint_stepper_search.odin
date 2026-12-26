// Painting for stepper and search_field (UIM M8/M10).
// Both fill their own rounded surface here (widget_bg stays
// transparent for them), so corner radii match their borders.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// paint_stepper draws the pill, zone glyphs and centred value.
paint_stepper :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	dec, inc := stepper_zones(ctx, n)
	rad := scale_px(ctx, theme.radius_m_of(ctx.theme))
	fill := ctx.theme.surface
	if n.c_disabled {
		fill = disabled_bg_of(ctx)
	} else if n.pressed {
		fill = ctx.theme.pressed
	} else if n.hovered && ctx.ptr_valid && (rect_contains(dec, ctx.ptr_x, ctx.ptr_y) || rect_contains(inc, ctx.ptr_x, ctx.ptr_y)) {
		fill = tint(ctx.theme.surface, 0)
	}
	if u32(n.c_style.bg) != 0 && !n.c_disabled {
		fill = n.c_style.bg
	}
	dl.fill_rounded_rect(ctx.dl, rect, rad, fill)
	border_col := theme.line_strong_of(ctx.theme)
	if u32(n.c_style.border) != 0 && !n.c_disabled {
		border_col = n.c_style.border
	}
	if n.c_disabled {
		border_col = ctx.theme.border
	}
	paint_border_corners(ctx, rect, canvas.corners_all(rad), border_col, border_col)
	stepper_paint_zone_hover(ctx, n, dec)
	stepper_paint_zone_hover(ctx, n, inc)
	stepper_paint_glyph(ctx, n, dec, false)
	stepper_paint_glyph(ctx, n, inc, true)
	buf: [16]u8
	m := count_format(buf[:], n.c_active)
	style := committed_style(ctx, n, false)
	tw, _ := measure_w_cached(ctx, string(buf[:m]), style)
	tx := rect.x + dec.w + max(0, (rect.w - dec.w - inc.w - max(0, tw)) / 2)
	base := baseline_for(ctx, rect, style)
	col := ctx.theme.text
	if n.c_disabled {
		col = ctx.theme.disabled
	} else if u32(n.c_style.ink) != 0 {
		col = n.c_style.ink
	}
	avail := max(0, inc.x - tx)
	return draw_text(ctx, tx, base, string(buf[:m]), style, col, avail)
}

// stepper_paint_zone_hover fills a hovered/pressed end zone.
stepper_paint_zone_hover :: proc(ctx: ^Context, n: ^Node, zone: canvas.Rect) {
	if n.c_disabled || zone.w <= 0 || zone.h <= 0 {
		return
	}
	inside := n.hovered && ctx.ptr_valid && rect_contains(zone, ctx.ptr_x, ctx.ptr_y)
	if n.pressed && inside {
		dl.fill_rounded_rect(ctx.dl, zone, scale_px(ctx, theme.radius_s_of(ctx.theme)), ctx.theme.pressed)
	} else if inside {
		dl.fill_rounded_rect(ctx.dl, zone, scale_px(ctx, theme.radius_s_of(ctx.theme)), ctx.theme.hover)
	}
}

// stepper_paint_glyph draws the minus (inc=false) or plus glyph.
stepper_paint_glyph :: proc(ctx: ^Context, n: ^Node, zone: canvas.Rect, inc: bool) {
	if zone.w <= 2 || zone.h <= 2 {
		return
	}
	at_bound := (inc && n.c_active >= n.c_gap_x) || (!inc && n.c_active <= n.c_cols)
	col := ctx.theme.muted
	if n.c_disabled || at_bound {
		col = theme.faint_of(ctx.theme)
	}
	if n.c_disabled {
		col = ctx.theme.disabled
	}
	cx := f32(zone.x) + f32(zone.w) / 2
	cy := f32(zone.y) + f32(zone.h) / 2
	half := min(f32(zone.w), f32(zone.h)) / 4
	w := f32(max(1, scale_px(ctx, 2)))
	dl.stroke_line(ctx.dl, cx - half, cy, cx + half, cy, w, col)
	if inc {
		dl.stroke_line(ctx.dl, cx, cy - half, cx, cy + half, w, col)
	}
}

// paint_search_field mirrors paint_text_field plus the hint
// chip (empty) or clear glyph (non-empty) at the right inset.
paint_search_field :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	rect := n.c_rect
	rad := scale_px(ctx, theme.radius_m_of(ctx.theme))
	focused := idx == ctx.focus_idx && n.generation == ctx.focus_gen && !n.c_disabled
	fill := ctx.theme.surface
	if n.c_disabled {
		fill = disabled_bg_of(ctx)
	} else if u32(n.c_style.bg) != 0 {
		fill = n.c_style.bg
	}
	dl.fill_rounded_rect(ctx.dl, rect, rad, fill)
	if n.c_invalid && !n.c_disabled {
		main := danger_border_of(ctx)
		paint_border_corners(ctx, rect, canvas.corners_all(rad), main, shade(main, 85, 100))
	} else if focused {
		paint_border_corners(ctx, rect, canvas.corners_all(rad), ctx.theme.focus, ctx.theme.focus)
	} else if n.c_disabled {
		paint_border_corners(ctx, rect, canvas.corners_all(rad), ctx.theme.border, ctx.theme.border)
	} else {
		main := theme.line_strong_of(ctx.theme)
		paint_border_corners(ctx, rect, canvas.corners_all(rad), main, main)
	}
	pad := cpad_px(ctx, n)
	style := committed_style(ctx, n, false)
	ascent, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	base := rect.y + ascent + max(0, (rect.h - line_h) / 2)
	reserve := search_right_w(ctx, n)
	if reserve > 0 {
		reserve += scale_px(ctx, 6)
	}
	slot := icon_slot_w(ctx, n.c_icon_ref, 16)
	max_w := max(0, rect.w - 2 * pad - slot - reserve)
	if slot > 0 {
		isize := min(scale_px(ctx, 14), rect.h)
		if isize > 0 {
			icol := ctx.theme.disabled if n.c_disabled else theme.faint_of(ctx.theme)
			record_icon_ref(ctx.dl, n.c_icon_ref, rect.x + pad, rect.y + (rect.h - isize) / 2, isize, icol)
		}
	}
	text := committed_text(ctx, n)
	color := ctx.theme.text
	if n.c_disabled {
		color = ctx.theme.disabled
	}
	display_text := text
	if len(display_text) == 0 {
		display_text = n.c_ph
		if !n.c_disabled {
			color = ctx.theme.muted
		}
	}
	lo := min(n.caret, n.anchor)
	hi := max(n.caret, n.anchor)
	err := search_paint_selection(ctx, n, rect, pad, lo, hi, line_h, focused)
	if err2 := draw_text(ctx, rect.x + pad + slot, base, display_text, style, color, max_w); err2 != nil && err == nil {
		err = err2
	}
	if focused {
		cx := text_x_for_field(ctx, n, rect, pad, n.caret, style)
		top := base - ascent
		dl.fill_rect(ctx.dl, {cx, top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.focus)
	}
	search_paint_adornment(ctx, n)
	return err
}

// search_paint_selection highlights the caret selection range.
search_paint_selection :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect, pad: i32, lo: i32, hi: i32, line_h: i32, focused: bool) -> Error {
	if !focused || lo == hi {
		return nil
	}
	style := committed_style(ctx, n, false)
	x0 := text_x_for_field(ctx, n, rect, pad, lo, style)
	x1 := text_x_for_field(ctx, n, rect, pad, hi, style)
	if x1 <= x0 {
		return nil
	}
	bw := max(1, scale_px(ctx, 1))
	interior := canvas.Rect{rect.x + bw, rect.y + bw, max(0, rect.w - 2 * bw), max(0, rect.h - 2 * bw)}
	sel := rect_inter({x0, rect.y + max(0, (rect.h - line_h) / 2), x1 - x0, line_h}, interior)
	if rect_area(sel) {
		dl.fill_rect(ctx.dl, sel, ctx.theme.selection)
	}
	return nil
}

// search_paint_adornment paints the hint chip or clear glyph.
search_paint_adornment :: proc(ctx: ^Context, n: ^Node) {
	if crect, ok := search_clear_rect(ctx, n); ok {
		col := theme.faint_of(ctx.theme)
		if n.c_disabled {
			col = ctx.theme.disabled
		} else if n.hovered && ctx.ptr_valid && rect_contains(crect, ctx.ptr_x, ctx.ptr_y) {
			dl.fill_circle(ctx.dl, f32(crect.x) + f32(crect.w) / 2, f32(crect.y) + f32(crect.h) / 2, f32(crect.w) / 2, ctx.theme.hover)
			col = ctx.theme.text
		}
		inset := f32(crect.w) / 4
		x0 := f32(crect.x) + inset
		y0 := f32(crect.y) + inset
		x1 := f32(crect.x + crect.w) - inset
		y1 := f32(crect.y + crect.h) - inset
		w := f32(max(1, scale_px(ctx, 2)))
		dl.stroke_line(ctx.dl, x0, y0, x1, y1, w, col)
		dl.stroke_line(ctx.dl, x0, y1, x1, y0, w, col)
		return
	}
	if hrect, ok := search_hint_rect(ctx, n); ok {
		rad := scale_px(ctx, theme.radius_s_of(ctx.theme))
		dl.fill_rounded_rect(ctx.dl, hrect, rad, theme.surface_2_of(ctx.theme))
		main := theme.line_strong_of(ctx.theme)
		paint_border_corners(ctx, hrect, canvas.corners_all(rad), main, main)
		style := committed_style(ctx, n, false)
		style.size_px = scale_px(ctx, 10)
		style.weight = 600
		style.bold = true
		tw, _ := measure_w_cached(ctx, n.c_hint, style)
		tx := hrect.x + max(0, (hrect.w - max(0, tw)) / 2)
		asc, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
		base := hrect.y + asc + max(0, (hrect.h - line_h) / 2)
		col := theme.faint_of(ctx.theme)
		if n.c_disabled {
			col = ctx.theme.disabled
		}
		_ = draw_text(ctx, tx, base, n.c_hint, style, col, max(0, hrect.x + hrect.w - tx))
	}
}