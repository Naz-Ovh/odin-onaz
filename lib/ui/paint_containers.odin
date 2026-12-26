// Painting for v1 containers and controls (container, card,
// group_box, grid, tabs, split_pane, icon_button). Flat
// Precision Compact fills from theme tokens only; all drawing
// is clip-aware via canvas (paint_node sets the clip chain).
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// icon_button_bg is the button fill with the opts.pressed visual: an
// app-set state, not a dispatch press, so it applies over the fade.
icon_button_bg :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	return button_fill(ctx, n, n.c_value && !n.pressed)
}

// container_corners resolves container/card/icon corners in
// device px from the node's rounding mode and rect.
container_corners :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect) -> canvas.Corner_Radii {
	if radius, ok := n.c_style.radius.?; ok {
		return canvas.corners_all(scale_px(ctx, max(0, radius)))
	}
	if n.kind == .Chip {
		return canvas.corners_all(max(0, rect.h / 2))
	}
	if n.kind == .Nav_Row {
		return canvas.corners_all(scale_px(ctx, theme.item_radius_of(ctx.theme)))
	}
	if (n.kind == .Card || n.kind == .Settings_Card) && n.c_rounding == .Default {
		return canvas.corners_all(scale_px(ctx, theme.radius_l_of(ctx.theme)))
	}
	return own_button_corners(ctx, n.c_rounding, n.c_corners, rect)
}

// paint_container_bordered draws fill+border helpers shared by
// container (when bordered/explicit bg) and card.
paint_container_box :: proc(ctx: ^Context, n: ^Node) {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	main := ctx.theme.border
	bottom := ctx.theme.border
	if u32(n.c_style.border) != 0 {
		main = n.c_style.border
		bottom = n.c_style.border
	}
	paint_border_corners(ctx, rect, container_corners(ctx, n, rect), main, bottom)
}

// paint_container paints the bordered box when bordered; the
// fill itself happens in paint_node via widget_bg.
paint_container :: proc(ctx: ^Context, n: ^Node) {
	if n.c_bordered && rect_area(n.c_rect) {
		paint_container_box(ctx, n)
	}
}

// paint_card draws the bordered card box plus optional bold
// header title in the top pad inset.
paint_card :: proc(ctx: ^Context, n: ^Node) -> Error {
	paint_container_box(ctx, n)
	if len(n.c_text) == 0 || n.c_rect.w <= 0 {
		return nil
	}
	style := committed_style(ctx, n, true)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	px := c_pad_x_px(ctx, n)
	py := c_pad_y_px(ctx, n)
	base := n.c_rect.y + py + max(0, style.size_px * 4 / 5)
	_ = line_h
	return draw_text(ctx, n.c_rect.x + px, base, n.c_text, style, ctx.theme.text, max(0, n.c_rect.w - 2 * px))
}

// paint_group_box draws a crisp 1px border and the title label
// in the top pad inset (muted ink).
paint_group_box :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	rad := scale_px(ctx, ctx.theme.radius)
	paint_border(ctx, rect, rad, ctx.theme.border, ctx.theme.border)
	if len(n.c_text) == 0 {
		return nil
	}
	style := committed_style(ctx, n, false)
	px := c_pad_x_px(ctx, n)
	py := c_pad_y_px(ctx, n)
	base := rect.y + py + max(0, style.size_px * 4 / 5)
	return draw_text(ctx, rect.x + px, base, n.c_text, style, ctx.theme.muted, max(0, rect.w - 2 * px))
}

// paint_tabs draws segment hover fills, optional per-item
// icons, segment labels and the 2px accent indicator on the
// active segment (bottom edge, or top in Underline_Top). The
// underline styles draw the active label strong (bold text
// colour); inactive labels stay muted in every style.
paint_tabs :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	count := tabs_count_committed(n)
	pad := cpad_px(ctx, n)
	style := committed_style(ctx, n, false)
	tstyle := tabs_style_committed(n)
	active := clamp(n.c_active, 0, max(0, count - 1))
	indicator_h := min(rect.h, max(1, scale_px(ctx, TAB_BAR)))
	bar_y := rect.y + rect.h - indicator_h
	if tstyle == .Underline_Top {
		bar_y = rect.y
	}
	// The strip line the indicator sits on.
	line_h := min(rect.h, max(1, scale_px(ctx, BORDER_W)))
	line_y := rect.y if tstyle == .Underline_Top else rect.y + rect.h - line_h
	dl.fill_rect(ctx.dl, {rect.x, line_y, rect.w, line_h}, ctx.theme.border)
	var_err: Error = nil
	for i: i32 = 0; i < count; i += 1 {
		seg, ok := tabs_seg_rect(ctx, n, i)
		if !ok || seg.w <= 0 {
			continue
		}
		label := tabs_label_at(n.c_text, i)
		is_active := i == active && count > 0
		seg_hovered := n.hovered && ctx.ptr_valid && rect_contains(seg, ctx.ptr_x, ctx.ptr_y)
		base: i32
		if ctx.text.cap_height != nil {
			text_y := rect.y + indicator_h if tstyle == .Underline_Top else rect.y
			base = text_baseline(ctx.text, text_y, rect.h - indicator_h, style, true)
		} else {
			_, _, plain_h := ctx.text.metrics(ctx.text.ctx, style)
			base = seg.y + style.size_px * 4 / 5 + max(0, (rect.h - plain_h) / 2)
		}
		col := ctx.theme.text if seg_hovered else ctx.theme.muted
		if n.c_disabled {
			col = ctx.theme.disabled
		} else if is_active {
			col = theme.accent_ink_of(ctx.theme)
		}
		tx := seg.x + pad
		ref := tab_icon_at(n.c_ph, i)
		slot := icon_slot_w(ctx, ref, TAB_ICON_SIZE)
		if slot > 0 {
			icon_size := scale_px(ctx, TAB_ICON_SIZE)
			iy := seg.y + max(0, (seg.h - icon_size) / 2)
			record_icon_ref(ctx.dl, ref, tx, iy, icon_size, col)
			tx += slot
		}
		avail := max(0, seg.x + seg.w - pad - tx)
		if err := draw_text(ctx, tx, base, label, style, col, avail); err != nil && var_err == nil {
			var_err = err
		}
		if is_active && count > 0 {
			ind_col := ctx.theme.accent
			if n.c_disabled {
				ind_col = ctx.theme.disabled
			}
			dl.fill_rect(ctx.dl, {seg.x, bar_y, seg.w, indicator_h}, ind_col)
		}
	}
	return var_err
}

// paint_split_pane draws the 1px hairline centred in the
// divider strip (accent while captured/pressed).
paint_split_pane :: proc(ctx: ^Context, n: ^Node) {
	if n.c_disabled || !rect_area(n.c_rect) {
		return
	}
	div := split_divider_rect(ctx, n)
	if div.w <= 0 || div.h <= 0 {
		return
	}
	col := ctx.theme.border
	if n.pressed {
		col = ctx.theme.accent
	} else if n.hovered && ctx.ptr_valid && rect_contains(div, ctx.ptr_x, ctx.ptr_y) {
		col = theme.control_outline_of(ctx.theme)
	}
	bw := max(1, scale_px(ctx, 1))
	if n.c_vertical {
		lh := min(bw, div.h)
		dl.fill_rect(ctx.dl, {div.x, div.y + (div.h - lh) / 2, div.w, lh}, col)
	} else {
		lw := min(bw, div.w)
		dl.fill_rect(ctx.dl, {div.x + (div.w - lw) / 2, div.y, lw, div.h}, col)
	}
}

// paint_icon_button mirrors paint_button's kind fills/borders
// with a centred canvas icon instead of text.
paint_icon_button :: proc(ctx: ^Context, n: ^Node) {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	corners := own_button_corners(ctx, n.c_rounding, n.c_corners, rect)
	eff_pressed := n.pressed || n.c_value
	paint_control_border(ctx, n, corners, eff_pressed)
	col := control_ink(ctx, n)
	if n.c_ghost && n.hovered && !n.c_primary && !n.c_danger {
		col = ctx.theme.text
	}
	size := scale_px(ctx, ICON_SIZE)
	if pad, ok := n.c_style.pad_x.?; ok {
		size = min(rect.w, rect.h) - 2 * scale_px(ctx, max(0, pad))
	}
	size = min(size, min(rect.w, rect.h))
	if size < 1 {
		size = min(rect.w, rect.h)
	}
	if size <= 0 {
		return
	}
	ix := rect.x + (rect.w - size) / 2
	iy := rect.y + (rect.h - size) / 2
	record_icon_ref(ctx.dl, n.c_icon_ref, ix, iy, size, col)
}
