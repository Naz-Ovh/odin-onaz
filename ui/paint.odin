// Painting committed nodes into the host canvas, clipped per damage
// rect. Partial repaint requires the backing buffer to still hold
// the previous frame, or an explicit context_damage_all (see README).
package ui

import "onaz:canvas"

cpad_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	v := n.c_pad
	if v < 0 {
		v = ctx.theme.pad
	}
	return scale_px(ctx, v)
}

record_failed :: proc(ctx: ^Context, r: canvas.Rect) {
	if ctx.failed_n < FAILED_RECTS_MAX {
		ctx.failed[ctx.failed_n] = r
		ctx.failed_n += 1
	} else {
		ctx.failed_over = true
	}
}

// paint_frame paints every damage rect and arms the ack gate.
// Returns the first paint error (nil when clean).
paint_frame :: proc(ctx: ^Context) -> Error {
	rects := canvas.damage_rects(&ctx.damage)
	if len(rects) == 0 {
		ctx.needs_ack = false
		return nil
	}
	ctx.failed_n = 0
	ctx.failed_over = false
	first: Error = nil
	for r in rects {
		canvas.set_clip(&ctx.surface, r)
		clear_rect_pixels(ctx, r)
		if perr := paint_node(ctx, 0); perr != nil {
			record_failed(ctx, r)
			if first == nil {
				first = perr
			}
		}
	}
	canvas.reset_clip(&ctx.surface)
	ctx.needs_ack = true
	return first
}

// clear_rect_pixels writes the theme bg directly (no blending), so
// the backdrop under every blended widget fill is deterministic
// regardless of the buffer's previous contents.
clear_rect_pixels :: proc(ctx: ^Context, r: canvas.Rect) {
	col := u32(ctx.theme.bg)
	for yy in 0..<r.h {
		y := r.y + yy
		if y < 0 || y >= ctx.surface.height {
			continue
		}
		base := y * ctx.surface.stride
		for xx in 0..<r.w {
			x := r.x + xx
			if x < 0 || x >= ctx.surface.width {
				continue
			}
			idx := base + x
			if idx >= 0 && int(idx) < len(ctx.surface.pixels) {
				ctx.surface.pixels[idx] = col
			}
		}
	}
}

paint_node :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	if !n.c_visible && idx != 0 {
		return nil
	}
	c := &ctx.surface
	saved_clip := c.clip
	if idx != 0 {
		c.clip = rect_inter(saved_clip, n.c_clip)
	}
	rect := n.c_rect
	bg := widget_bg(ctx, n)
	if rect_area(rect) {
		canvas.fill_rect(c, rect, bg)
	}
	first := paint_widget(ctx, idx)
	for ch := n.c_first; ch >= 0; ch = ctx.nodes[ch].c_next {
		if e := paint_node(ctx, ch); e != nil && first == nil {
			first = e
		}
	}
	if n.kind == .Scroll_Area {
		if e := paint_scrollbar(ctx, n); e != nil && first == nil {
			first = e
		}
	}
	if idx == ctx.focus_idx && n.generation == ctx.focus_gen && focusable_kind(n.kind) {
		// Inset ring: fully inside rect, so focus gain/loss damage
		// (the rect itself) always covers it.
		ring := scale_px(ctx, ctx.theme.focus_ring_w)
		if rect.w > 2 * ring && rect.h > 2 * ring {
			inset := canvas.Rect{rect.x + ring, rect.y + ring, rect.w - 2 * ring, rect.h - 2 * ring}
			canvas.stroke_rounded_rect(c, inset, scale_px(ctx, ctx.theme.radius), max(1, ring), ctx.theme.focus)
		}
	}
	c.clip = saved_clip
	return first
}

widget_bg :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	switch n.kind {
	case .Root:
		return ctx.theme.bg
	case .Label:
		return ctx.theme.surface
	case .Button:
		if n.c_disabled {
			return ctx.theme.disabled
		}
		if n.c_primary {
			return ctx.theme.accent
		}
		if n.c_ghost {
			return ctx.theme.surface
		}
		if n.pressed {
			return ctx.theme.pressed
		}
		if n.hovered {
			return ctx.theme.hover
		}
		return ctx.theme.surface
	case .Checkbox, .Progress, .Text_Field, .Column, .Row, .Scroll_Area:
		return ctx.theme.surface
	}
	return ctx.theme.bg
}

paint_widget :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	switch n.kind {
	case .Root, .Column, .Row, .Scroll_Area:
		return nil
	case .Label:
		return paint_text_node(ctx, n, n.c_text, false, label_color(ctx, n))
	case .Button:
		return paint_button(ctx, n)
	case .Checkbox:
		return paint_checkbox(ctx, n)
	case .Progress:
		paint_progress(ctx, n)
		return nil
	case .Text_Field:
		return paint_text_field(ctx, idx)
	}
	return nil
}

label_color :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	if n.c_disabled {
		return ctx.theme.disabled
	}
	if n.c_muted {
		return ctx.theme.muted
	}
	return ctx.theme.text
}

baseline_for :: proc(ctx: ^Context, rect: canvas.Rect, style: Text_Style) -> i32 {
	ascent, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	return rect.y + ascent + max(0, (rect.h - line_h) / 2)
}

draw_text :: proc(ctx: ^Context, x: i32, baseline: i32, text: string, style: Text_Style, color: canvas.Color, max_w: i32) -> Error {
	if len(text) == 0 || max_w <= 0 {
		return nil
	}
	_, err := ctx.text.draw(ctx.text.ctx, &ctx.surface, x, baseline, text, style, color, max_w)
	if err != nil {
		return Ui_Error.Text_Failed
	}
	return nil
}

paint_text_node :: proc(ctx: ^Context, n: ^Node, text: string, bold: bool, color: canvas.Color) -> Error {
	style := text_style(ctx, bold)
	pad := cpad_px(ctx, n)
	base := baseline_for(ctx, n.c_rect, style)
	return draw_text(ctx, n.c_rect.x + pad, base, text, style, color, max(0, n.c_rect.w - 2 * pad))
}

paint_button :: proc(ctx: ^Context, n: ^Node) -> Error {
	c := &ctx.surface
	radius := scale_px(ctx, ctx.theme.radius)
	if !n.c_ghost && !n.c_primary {
		canvas.stroke_rounded_rect(c, n.c_rect, radius, max(1, scale_px(ctx, 1)), ctx.theme.border)
	}
	color := ctx.theme.text
	if n.c_primary {
		color = ctx.theme.accent_text
	}
	if n.c_disabled {
		color = ctx.theme.disabled
	}
	return paint_text_node(ctx, n, n.c_text, n.c_primary, color)
}

paint_checkbox :: proc(ctx: ^Context, n: ^Node) -> Error {
	c := &ctx.surface
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	box := scale_px(ctx, 16)
	gap := scale_px(ctx, ctx.theme.gap)
	bx := rect.x + pad
	by := rect.y + (rect.h - box) / 2
	brect := canvas.Rect{bx, by, box, box}
	if n.c_disabled {
		canvas.fill_rect(c, brect, ctx.theme.disabled)
	} else {
		if n.c_value {
			canvas.fill_rounded_rect(c, brect, scale_px(ctx, ctx.theme.radius) / 2, ctx.theme.accent)
		} else {
			canvas.stroke_rounded_rect(c, brect, scale_px(ctx, ctx.theme.radius) / 2, max(1, scale_px(ctx, 1)), ctx.theme.border)
		}
	}
	if n.c_value && !n.c_disabled {
		s := f32(ctx.scale)
		pts := [3][2]f32{
			{f32(bx) + 2 * s / 1000, f32(by) + 8 * s / 1000},
			{f32(bx) + 6 * s / 1000, f32(by) + 12 * s / 1000},
			{f32(bx) + 13 * s / 1000, f32(by) + 4 * s / 1000},
		}
		canvas.stroke_polyline(c, pts[:], f32(max(1, scale_px(ctx, 2))), ctx.theme.accent_text)
	}
	style := text_style(ctx, false)
	tx := bx + box + gap
	base := baseline_for(ctx, rect, style)
	color := label_color(ctx, n)
	return draw_text(ctx, tx, base, n.c_text, style, color, max(0, rect.x + rect.w - pad - tx))
}

paint_progress :: proc(ctx: ^Context, n: ^Node) {
	c := &ctx.surface
	radius := scale_px(ctx, ctx.theme.radius)
	canvas.fill_rounded_rect(c, n.c_rect, radius, ctx.theme.track)
	fw := i32(f32(n.c_rect.w) * n.c_frac)
	if fw > 0 {
		fr := n.c_rect
		fr.w = fw
		canvas.fill_rounded_rect(c, fr, radius, ctx.theme.accent)
	}
}

paint_text_field :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	c := &ctx.surface
	rect := n.c_rect
	radius := scale_px(ctx, ctx.theme.radius)
	canvas.stroke_rounded_rect(c, rect, radius, max(1, scale_px(ctx, 1)), ctx.theme.border)
	pad := cpad_px(ctx, n)
	style := text_style(ctx, false)
	ascent, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	base := rect.y + ascent + max(0, (rect.h - line_h) / 2)
	text := committed_text(ctx, n)
	max_w := max(0, rect.w - 2 * pad)
	color := ctx.theme.text
	if n.c_disabled {
		color = ctx.theme.disabled
	}
	lo := min(n.caret, n.anchor)
	hi := max(n.caret, n.anchor)
	if lo != hi {
		x0 := text_x_for(ctx, rect, pad, text, lo, style)
		x1 := text_x_for(ctx, rect, pad, text, hi, style)
		if x1 > x0 {
			canvas.fill_rect(c, {x0, rect.y + max(0, (rect.h - line_h) / 2), x1 - x0, line_h}, ctx.theme.selection)
		}
	}
	err := draw_text(ctx, rect.x + pad, base, text, style, color, max_w)
	if idx == ctx.focus_idx && n.generation == ctx.focus_gen && !n.c_disabled {
		cx := text_x_for(ctx, rect, pad, text, n.caret, style)
		top := base - ascent
		canvas.fill_rect(c, {cx, top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.text)
	}
	return err
}

text_x_for :: proc(ctx: ^Context, rect: canvas.Rect, pad: i32, text: string, off: i32, style: Text_Style) -> i32 {
	off_c := clamp(off, 0, i32(len(text)))
	w, _, err := ctx.text.measure(ctx.text.ctx, text[:off_c], style)
	if err != nil {
		return rect.x + pad
	}
	return rect.x + pad + w
}

paint_scrollbar :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	sw := scale_px(ctx, ctx.theme.scrollbar_w)
	if n.content_h <= rect.h || sw <= 0 || rect.w <= sw {
		return nil
	}
	c := &ctx.surface
	track := canvas.Rect{rect.x + rect.w - sw, rect.y, sw, rect.h}
	canvas.fill_rect(c, track, ctx.theme.track)
	thumb_h := max(scale_px(ctx, 12), i32(i64(rect.h) * i64(rect.h) / i64(n.content_h)))
	max_scroll := max(1, n.content_h - rect.h)
	thumb_y := rect.y + i32(i64(rect.h - thumb_h) * i64(n.scroll_y) / i64(max_scroll))
	canvas.fill_rect(c, {track.x, thumb_y, sw, thumb_h}, ctx.theme.thumb)
	return nil
}

// thumb_rect_of returns the scrollbar thumb for a scroll node.
thumb_rect_of :: proc(ctx: ^Context, n: ^Node) -> (canvas.Rect, bool) {
	rect := n.c_rect
	sw := scale_px(ctx, ctx.theme.scrollbar_w)
	if n.kind != .Scroll_Area || n.content_h <= rect.h || sw <= 0 {
		return {}, false
	}
	thumb_h := max(scale_px(ctx, 12), i32(i64(rect.h) * i64(rect.h) / i64(n.content_h)))
	max_scroll := max(1, n.content_h - rect.h)
	thumb_y := rect.y + i32(i64(rect.h - thumb_h) * i64(n.scroll_y) / i64(max_scroll))
	return {rect.x + rect.w - sw, thumb_y, sw, thumb_h}, true
}
