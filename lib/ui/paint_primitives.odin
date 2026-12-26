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
	if u32(n.c_style.border) != 0 && !n.c_disabled {
		paint_border_corners(ctx, rect, corners, n.c_style.border, n.c_style.border)
	}
	count := tabs_count_committed(n)
	active := n.c_active // -1 = no segment active (no raised pill)
	seg_pad := scale_px(ctx, SEGM_SEG_PAD_X)
	seg_rad := scale_px(ctx, max(0, ctx.theme.radius - 1))
	var_err: Error = nil
	for i: i32 = 0; i < count; i += 1 {
		seg, ok := segm_seg_rect(ctx, n, i)
		if !ok || seg.w <= 0 || seg.h <= 0 {
			continue
		}
		is_active := i == active && count > 0
		if !n.c_disabled && is_active {
			if u32(ctx.theme.shadow_tab) != 0 {
				record_shadow(ctx.dl, seg, seg_rad, scale_px(ctx, SHADOW_LIFT_Y), scale_px(ctx, SHADOW_LIFT_BLUR), ctx.theme.shadow_tab)
			}
			dl.fill_rounded_rect(ctx.dl, seg, seg_rad, theme.raised_of(ctx.theme))
		} else if !n.c_disabled && n.hovered && ctx.ptr_valid && rect_contains(seg, ctx.ptr_x, ctx.ptr_y) {
			dl.fill_rounded_rect(ctx.dl, seg, seg_rad, theme.hover_weak_of(ctx.theme))
		}
		style := committed_style(ctx, n, false)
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
	if u32(n.c_style.border) != 0 {
		border_col = n.c_style.border
	}
	paint_border_corners(ctx, rect, corners, border_col, border_col)
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	col := ctx.theme.text
	if u32(n.c_style.ink) != 0 {
		col = n.c_style.ink
	}
	chev := scale_px(ctx, SELECT_CHEV)
	right := scale_px(ctx, SELECT_PAD_R + BORDER_W)
	text_avail := max(0, rect.w - pad - scale_px(ctx, BUTTON_ICON_GAP) - chev - right)
	base := baseline_for(ctx, rect, style)
	if err := draw_text(ctx, rect.x + pad, base, n.c_text, style, col, text_avail); err != nil {
		return err
	}
	cx := rect.x + rect.w - right - chev
	cy := rect.y + (rect.h - chev) / 2
	record_chevron_down(ctx.dl, cx, cy, chev, ctx.theme.muted)
	return nil
}

paint_nav_row :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	ink := ctx.theme.text
	if n.c_value {
		ink = theme.accent_ink_of(ctx.theme)
	}
	icon_col := ink
	if n.c_disabled {
		ink = ctx.theme.disabled
		icon_col = ctx.theme.disabled
	} else if u32(n.c_style.ink) != 0 {
		ink = n.c_style.ink
		icon_col = n.c_style.ink
	}
	x := rect.x + pad
	if n.c_indet {
		size := min(scale_px(ctx, ICON_SIZE), max(0, rect.h - 2 * scale_px(ctx, 2)))
		if size > 0 {
			record_icon_ref(ctx.dl, comm_icon_ref(n), x, rect.y + (rect.h - size) / 2, size, icon_col)
		}
		x += max(0, size) + scale_px(ctx, NAV_GAP)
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
		avail = max(0, avail - count_w - scale_px(ctx, NAV_GAP))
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
	track := switch_track(ctx, n)
	paint_switch(ctx, n, track, round_radius(ctx, track.h))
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
	paint_border_corners(ctx, rect, corners, border_col, border_col)
}

// hint_size is the small text under a label, in logical px.
hint_size :: proc(ctx: ^Context, logical: i32) -> i32 {
	return max(8, min(logical, theme.type_muted_of(ctx.theme)))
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
	hstyle.size_px = scale_px(ctx, hint_size(ctx, logical))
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
	// Half a pixel rounds down, toward where glyphs sit in their line.
	top := rect.y + vpad + max(0, (content_h - block_h + 1) / 2)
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
