// Painting for the refresh primitives (UIS): chip,
// segmented, select button, nav row, toggle switch and the
// settings card/row texts. Flat fills from theme tokens (with
// the tokens.odin fallbacks); all drawing is clip-aware via
// canvas because paint_node sets the clip chain.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

paint_chip :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	corners := container_corners(ctx, n, rect)
	border_col := theme.line_strong_of(ctx.theme)
	if n.c_value && !n.c_disabled {
		border_col = theme.accent_stroke_of(ctx.theme)
	}
	if n.c_disabled {
		border_col = ctx.theme.border
	}
	if u32(n.c_style.border) != 0 {
		border_col = n.c_style.border
	}
	paint_border_corners(ctx, rect, corners, border_col, border_col)
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	x := rect.x + pad
	base := baseline_for(ctx, rect, style)
	if u32(n.c_bg) != 0 {
		dot_col := n.c_bg
		if n.c_disabled {
			dot_col = ctx.theme.disabled
		}
		d := scale_px(ctx, 8)
		dl.fill_circle(ctx.dl, f32(x) + f32(d) / 2, f32(rect.y) + f32(rect.h) / 2, f32(d) / 2, dot_col)
		x += d + scale_px(ctx, 7)
	}
	ink := ctx.theme.muted
	if n.c_value || u32(n.c_style.ink) != 0 {
		ink = ctx.theme.text
	}
	if n.c_disabled {
		ink = ctx.theme.disabled
	}
	if u32(n.c_style.ink) != 0 && !n.c_disabled {
		ink = n.c_style.ink
	}
	avail := max(0, rect.x + rect.w - pad - x)
	if err := draw_text(ctx, x, base, n.c_text, style, ink, avail); err != nil {
		return err
	}
	if n.c_cols >= 0 {
		buf: [16]u8
		m := count_format(buf[:], n.c_cols)
		cw, _ := measure_w_cached(ctx, string(buf[:m]), style)
		cx := rect.x + rect.w - pad - max(0, cw)
		text_w, _ := measure_w_cached(ctx, n.c_text, style)
		if cx > x + max(0, text_w) {
			ccol := theme.faint_of(ctx.theme)
			if n.c_disabled {
				ccol = ctx.theme.disabled
			}
			_ = draw_text(ctx, cx, base, string(buf[:m]), style, ccol, max(0, rect.x + rect.w - pad - cx))
		}
	}
	return nil
}

paint_segmented :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	corners := container_corners(ctx, n, rect)
	border_col := ctx.theme.border
	if u32(n.c_style.border) != 0 && !n.c_disabled {
		border_col = n.c_style.border
	}
	// Track fill first: the raised active pill below reads
	// against it in both themes (white-on-white was invisible
	// in light when the track stayed transparent).
	track_fill := ctx.theme.pressed
	if u32(track_fill) == 0 {
		track_fill = theme.surface_2_of(ctx.theme)
	}
	if !n.c_disabled {
		dl.fill_rounded_rect(ctx.dl, rect, scale_px(ctx, 9), track_fill)
	}
	paint_border_corners(ctx, rect, corners, border_col, border_col)
	count := tabs_count_committed(n)
	active := n.c_active // -1 = no segment active (no raised pill)
	seg_pad := scale_px(ctx, SEGM_SEG_PAD_X)
	seg_rad := scale_px(ctx, 7)
	var_err: Error = nil
	for i: i32 = 0; i < count; i += 1 {
		seg, ok := segm_seg_rect(ctx, n, i)
		if !ok || seg.w <= 0 || seg.h <= 0 {
			continue
		}
		is_active := i == active && count > 0
		if !n.c_disabled && is_active {
			dl.fill_rounded_rect(ctx.dl, seg, seg_rad, theme.raised_of(ctx.theme))
		} else if !n.c_disabled && n.hovered && ctx.ptr_valid && rect_contains(seg, ctx.ptr_x, ctx.ptr_y) {
			dl.fill_rounded_rect(ctx.dl, seg, seg_rad, ctx.theme.hover)
		}
		style := committed_style(ctx, n, false)
		if is_active && n.c_style.font_weight == 0 {
			style.weight = 600
			style.bold = true
		}
		col := ctx.theme.muted
		if is_active {
			col = ctx.theme.text
		}
		if n.c_disabled {
			col = ctx.theme.disabled
		} else if u32(n.c_style.ink) != 0 && is_active {
			col = n.c_style.ink
		}
		base := baseline_for(ctx, seg, style)
		tx := seg.x + seg_pad
		ref := tab_icon_at(n.c_ph, i)
		slot := icon_slot_w(ctx, ref, TAB_ICON_SIZE)
		if slot > 0 {
			icon_size := scale_px(ctx, TAB_ICON_SIZE)
			iy := seg.y + max(0, (seg.h - icon_size) / 2)
			record_icon_ref(ctx.dl, ref, tx, iy, icon_size, col)
			tx += slot
		}
		avail := max(0, seg.x + seg.w - seg_pad - tx)
		if err := draw_text(ctx, tx, base, tabs_label_at(n.c_text, i), style, col, avail); err != nil && var_err == nil {
			var_err = err
		}
	}
	return var_err
}

record_chevron_down :: proc(l: ^dl.List, x: i32, y: i32, size: i32, color: canvas.Color) {
	if size <= 0 {
		return
	}
	u := f32(size) / 14
	pts := [3][2]f32{{f32(x) + 1 * u, f32(y) + 5 * u}, {f32(x) + 7 * u, f32(y) + 11 * u}, {f32(x) + 13 * u, f32(y) + 5 * u}}
	dl.stroke_polyline(l, pts[:], f32(max(1, scale_i32(size, 2))), color)
}

draw_chevron_down :: proc(c: ^canvas.Canvas, x: i32, y: i32, size: i32, color: canvas.Color) {
	if size <= 0 {
		return
	}
	u := f32(size) / 14
	pts := [3][2]f32{{f32(x) + 1 * u, f32(y) + 5 * u}, {f32(x) + 7 * u, f32(y) + 11 * u}, {f32(x) + 13 * u, f32(y) + 5 * u}}
	canvas.stroke_polyline(c, pts[:], f32(max(1, scale_i32(size, 2))), color)
}

scale_i32 :: proc(v: i32, num: i32) -> i32 {
	w := i64(v) * i64(num) / 14
	if w < 1 {
		return 1
	}
	return i32(w)
}

paint_select_button :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	corners := container_corners(ctx, n, rect)
	border_col := theme.line_strong_of(ctx.theme)
	if u32(n.c_style.border) != 0 && !n.c_disabled {
		border_col = n.c_style.border
	}
	if n.c_disabled {
		border_col = ctx.theme.border
	}
	paint_border_corners(ctx, rect, corners, border_col, border_col)
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	col := ctx.theme.text
	if n.c_disabled {
		col = ctx.theme.disabled
	} else if u32(n.c_style.ink) != 0 {
		col = n.c_style.ink
	}
	chev := scale_px(ctx, 14)
	text_avail := max(0, rect.w - pad - scale_px(ctx, 8) - chev - scale_px(ctx, 8))
	base := baseline_for(ctx, rect, style)
	if err := draw_text(ctx, rect.x + pad, base, n.c_text, style, col, text_avail); err != nil {
		return err
	}
	ccol := theme.faint_of(ctx.theme)
	if n.c_disabled {
		ccol = ctx.theme.disabled
	}
	cx := rect.x + rect.w - scale_px(ctx, 8) - chev
	cy := rect.y + (rect.h - chev) / 2
	record_chevron_down(ctx.dl, cx, cy, chev, ccol)
	return nil
}

paint_nav_row :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	style := committed_style(ctx, n, false)
	if n.c_value && n.c_style.font_weight == 0 {
		style.weight = 600
		style.bold = true
	}
	pad := cpad_px(ctx, n)
	if !n.c_style.has_pad_x {
		pad = scale_px(ctx, 9)
	}
	ink := ctx.theme.muted
	icon_col := ctx.theme.muted
	if n.c_value {
		ink = ctx.theme.text
		icon_col = ctx.theme.text
	}
	if n.c_disabled {
		ink = ctx.theme.disabled
		icon_col = ctx.theme.disabled
	} else if u32(n.c_style.ink) != 0 {
		ink = n.c_style.ink
		icon_col = n.c_style.ink
	}
	x := rect.x + pad
	if n.c_indet {
		size := min(scale_px(ctx, 16), max(0, rect.h - 2 * scale_px(ctx, 2)))
		if size > 0 {
			record_icon_ref(ctx.dl, comm_icon_ref(n), x, rect.y + (rect.h - size) / 2, size, icon_col)
		}
		x += max(0, size) + scale_px(ctx, 9)
	}
	base := baseline_for(ctx, rect, style)
	avail := max(0, rect.x + rect.w - pad - x)
	count_w: i32 = 0
	buf: [16]u8
	m := 0
	if n.c_cols >= 0 {
		m = count_format(buf[:], n.c_cols)
		cw, _ := measure_w_cached(ctx, string(buf[:m]), style)
		count_w = max(0, cw)
		avail = max(0, avail - count_w - scale_px(ctx, 9))
	}
	if err := draw_text(ctx, x, base, n.c_text, style, ink, avail); err != nil {
		return err
	}
	if n.c_cols >= 0 {
		ccol := theme.faint_of(ctx.theme)
		if n.c_disabled {
			ccol = ctx.theme.disabled
		}
		cx := rect.x + rect.w - pad - count_w
		_ = draw_text(ctx, cx, base, string(buf[:m]), style, ccol, count_w)
	}
	return nil
}

paint_toggle_switch :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	pad := cpad_px(ctx, n)
	avail_w := max(0, rect.w - pad)
	track_w := min(scale_px(ctx, 37), avail_w)
	track_h := min(scale_px(ctx, 21), max(0, rect.h))
	if track_w < 1 && avail_w > 0 {
		track_w = 1
	}
	if track_h < 1 && rect.h > 0 {
		track_h = 1
	}
	track := canvas.Rect{rect.x + pad, rect.y + (rect.h - track_h) / 2, track_w, track_h}
	radius := track_h / 2
	if track.w > 0 && track.h > 0 {
		fill: canvas.Color
		if n.c_disabled {
			fill = disabled_bg_of(ctx)
		} else {
			off_fill := anim_state_color(ctx, n, theme.line_strong_of(ctx.theme), tint(theme.line_strong_of(ctx.theme), 10), ctx.theme.pressed)
			on_fill := anim_state_color(ctx, n, ctx.theme.accent, theme.accent_hover_of(ctx.theme), shade(ctx.theme.accent, 85, 100))
			fill = blend_color(off_fill, on_fill, anim_switch_t(ctx, n))
		}
		if u32(n.c_style.bg) != 0 && !n.c_disabled {
			// A style bg fills the node rect in paint_node; the
			// track keeps its state colour over it.
		}
		dl.fill_rounded_rect(ctx.dl, track, radius, fill)
		border_col := fill
		if n.c_disabled || !n.c_value {
			border_col = fill
		}
		paint_border_corners(ctx, track, canvas.corners_all(radius), border_col, shade(border_col, 85, 100))
		knob_d := track.h - scale_px(ctx, 5)
		if knob_d < 1 {
			knob_d = 1
		}
		if knob_d > track.w {
			knob_d = track.w
		}
		kx_left := f32(track.x + scale_px(ctx, 3))
		kx_right := f32(track.x + track.w - scale_px(ctx, 3) - knob_d)
		kx := kx_left + (kx_right - kx_left) * anim_switch_t(ctx, n)
		kcx := kx + f32(knob_d) / 2
		kcy := f32(track.y) + f32(track.h) / 2
		kr := f32(knob_d) / 2
		knob_fill := ctx.theme.surface
		if n.c_disabled {
			knob_fill = ctx.theme.disabled
		} else {
			knob_fill = blend_color(ctx.theme.surface, ctx.theme.accent_text, anim_switch_t(ctx, n))
		}
		dl.fill_circle(ctx.dl, kcx, kcy, kr, knob_fill)
	}
	if len(n.c_text) == 0 {
		return nil
	}
	style := committed_style(ctx, n, false)
	tx := track.x + track.w + scale_px(ctx, ctx.theme.gap)
	base := baseline_for(ctx, rect, style)
	return draw_text(ctx, tx, base, n.c_text, style, label_color(ctx, n), max(0, rect.x + rect.w - pad - tx))
}

paint_settings_card :: proc(ctx: ^Context, n: ^Node) {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	corners := container_corners(ctx, n, rect)
	border_col := ctx.theme.border
	if u32(n.c_style.border) != 0 {
		border_col = n.c_style.border
	}
	paint_border_corners(ctx, rect, corners, border_col, border_bottom_of(ctx))
}

settings_has_next_sibling :: proc(ctx: ^Context, n: ^Node) -> bool {
	for s := n.c_next; s >= 0; s = ctx.nodes[s].c_next {
		if ctx.nodes[s].c_visible {
			return true
		}
	}
	return false
}

paint_settings_row :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	pad := cpad_px(ctx, n)
	vpad := pad
	if n.c_style.has_pad_y {
		vpad = scale_px(ctx, max(0, n.c_style.pad_y))
	}
	tstyle := committed_style(ctx, n, false)
	if n.c_style.font_weight == 0 {
		tstyle.weight = 550
	}
	tasc, _, th := ctx.text.metrics(ctx.text.ctx, tstyle)
	logical := n.c_style.font_size if n.c_style.font_size > 0 else ctx.theme.font_size
	hstyle := tstyle
	hstyle.size_px = scale_px(ctx, max(8, logical - 2))
	hstyle.weight = 0
	hstyle.bold = false
	hh: i32 = 0
	if len(n.c_name) > 0 {
		_, _, hh = ctx.text.metrics(ctx.text.ctx, hstyle)
	}
	block_h := th
	if len(n.c_name) > 0 {
		block_h = sat_add(block_h, sat_add(scale_px(ctx, 1), max(0, hh)))
	}
	content_h := max(0, rect.h - 2 * vpad)
	top := rect.y + vpad + max(0, (content_h - block_h) / 2)
	base := top + tasc
	var_err: Error = nil
	text_avail := max(0, rect.w - 2 * pad)
	if err := draw_text(ctx, rect.x + pad, base, n.c_text, tstyle, label_color(ctx, n), text_avail); err != nil {
		var_err = err
	}
	if len(n.c_name) > 0 {
		// Hint baseline: title block bottom plus hint ascent.
		hasc, _, _ := ctx.text.metrics(ctx.text.ctx, hstyle)
		hbase := top + th + scale_px(ctx, 1) + hasc
		if err := draw_text(ctx, rect.x + pad, hbase, n.c_name, hstyle, ctx.theme.muted, text_avail); err != nil && var_err == nil {
			var_err = err
		}
	}
	if settings_has_next_sibling(ctx, n) {
		bw := max(1, scale_px(ctx, 1))
		dl.fill_rect(ctx.dl, {rect.x, rect.y + rect.h - bw, rect.w, bw}, theme.grid_line_of(ctx.theme))
	}
	return var_err
}
