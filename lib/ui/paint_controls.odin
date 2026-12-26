// Painting for the v1 controls (toggle, radio, slider,
// separator). Flat Precision Compact fills derived from theme
// tokens only; the spacer paints nothing. All drawing is
// clip-aware via canvas because paint_node sets the clip chain.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// toggle_track_geom returns the pill track rect inside n: the
// 32x16 logical pill at the pad inset, clamped to the rect and
// vertically centred, plus its corner radius (half the height).
toggle_track_geom :: proc(ctx: ^Context, n: ^Node) -> (track: canvas.Rect, radius: i32) {
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	avail_w := max(0, rect.w - 2 * pad)
	tw := min(scale_px(ctx, 32), avail_w)
	th := min(scale_px(ctx, 16), max(0, rect.h))
	if tw < 1 && avail_w > 0 {
		tw = 1
	}
	if th < 1 && rect.h > 0 {
		th = 1
	}
	track = {rect.x + pad, rect.y + (rect.h - th) / 2, tw, th}
	radius = th / 2
	return
}

paint_toggle :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	track, radius := toggle_track_geom(ctx, n)
	if track.w > 0 && track.h > 0 {
		bw := max(1, scale_px(ctx, 1))
		switch_t := anim_value_t(ctx, n)
		fill: canvas.Color
		if n.c_disabled {
			fill = disabled_bg_of(ctx)
			dl.fill_rounded_rect(ctx.dl, track, radius, fill)
			paint_border(ctx, track, radius, ctx.theme.border, ctx.theme.border)
		} else {
			off_fill := anim_state_color(ctx, n, ctx.theme.surface, ctx.theme.hover, ctx.theme.pressed)
			on_fill := anim_state_color(ctx, n, ctx.theme.accent, tint(ctx.theme.accent, 10), shade(ctx.theme.accent, 85, 100))
			fill = blend_color(off_fill, on_fill, switch_t)
			dl.fill_rounded_rect(ctx.dl, track, radius, fill)
			outline := theme.control_outline_of(ctx.theme)
			main_col := blend_color(outline, on_fill, switch_t)
			bottom_col := blend_color(outline, shade(on_fill, 7, 10), switch_t)
			paint_border(ctx, track, radius, main_col, bottom_col)
		}
		// Knob: track height less a 2 logical px inset per side,
		// parked left when off and right when on.
		inset := scale_px(ctx, 2)
		knob_d := track.h - 2 * inset
		if knob_d < 1 {
			knob_d = 1
		}
		if knob_d > track.w {
			knob_d = track.w
		}
		kx_left := f32(track.x + inset)
		kx_right := f32(track.x + track.w - inset - knob_d)
		kx := kx_left + (kx_right - kx_left) * anim_value_t(ctx, n)
		kcx := kx + f32(knob_d) / 2
		kcy := f32(track.y) + f32(track.h) / 2
		kr := f32(knob_d) / 2
		knob_fill := ctx.theme.surface
		if n.c_disabled {
			knob_fill = ctx.theme.disabled
		} else {
			knob_fill = blend_color(ctx.theme.surface, ctx.theme.accent_text, anim_value_t(ctx, n))
		}
		dl.fill_circle(ctx.dl, kcx, kcy, kr, knob_fill)
		stroke_r := kr - f32(bw) / 2
		if stroke_r > 0 {
			stroke_col := theme.control_outline_of(ctx.theme)
			if n.c_disabled {
				stroke_col = ctx.theme.border
			}
			dl.stroke_circle(ctx.dl, kcx, kcy, stroke_r, f32(bw), stroke_col)
		}
	}
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	gap_v := scale_px(ctx, ctx.theme.gap)
	tx := track.x + track.w + gap_v
	base := baseline_for(ctx, rect, style)
	return draw_text(ctx, tx, base, n.c_text, style, label_color(ctx, n), max(0, rect.x + rect.w - pad - tx))
}

// radio_geom returns the outer circle centre/radius for n: a
// 16 logical px circle at the pad inset, vertically centred,
// clamped to the rect height.
radio_geom :: proc(ctx: ^Context, n: ^Node) -> (cx: f32, cy: f32, r: f32, bx: i32, d: i32) {
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	d = min(scale_px(ctx, 16), max(0, rect.h))
	if d < 1 && rect.h > 0 {
		d = 1
	}
	bx = rect.x + pad
	by := rect.y + (rect.h - d) / 2
	cx = f32(bx) + f32(d) / 2
	cy = f32(by) + f32(d) / 2
	r = f32(d) / 2
	return
}

paint_radio :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	cx, cy, r, bx, d := radio_geom(ctx, n)
	if d > 0 {
		bw := max(1, scale_px(ctx, 1))
		fill := ctx.theme.surface
		on_t := anim_value_t(ctx, n)
		if n.c_disabled {
			fill = disabled_bg_of(ctx)
		} else if n.pressed {
			fill = ctx.theme.pressed
		} else if n.hovered {
			fill = ctx.theme.hover
		}
		dl.fill_circle(ctx.dl, cx, cy, r, fill)
		stroke_col := theme.control_outline_of(ctx.theme)
		if n.c_disabled {
			stroke_col = ctx.theme.border
		} else {
			stroke_col = blend_color(stroke_col, ctx.theme.accent, on_t)
		}
		stroke_r := r - f32(bw) / 2
		if stroke_r > 0 {
			dl.stroke_circle(ctx.dl, cx, cy, stroke_r, f32(bw), stroke_col)
		}
		if on_t > 0 {
			dot_r := f32(scale_px(ctx, 4))
			if dot_r >= r {
				dot_r = r / 2
			}
			if dot_r > 0 {
				dot_col := blend_color(fill, ctx.theme.accent, on_t)
				if n.c_disabled {
					dot_col = ctx.theme.disabled
				}
				dl.fill_circle(ctx.dl, cx, cy, dot_r, dot_col)
			}
		}
	}
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	gap_v := scale_px(ctx, ctx.theme.gap)
	tx := bx + d + gap_v
	base := baseline_for(ctx, rect, style)
	return draw_text(ctx, tx, base, n.c_text, style, label_color(ctx, n), max(0, rect.x + rect.w - pad - tx))
}

paint_slider :: proc(ctx: ^Context, n: ^Node) {
	g, ok := slider_geom(ctx, n)
	if !ok {
		return
	}
	if g.track.w > 0 && g.track.h > 0 {
		radius := min(scale_px(ctx, ctx.theme.radius), g.track.h / 2)
		dl.fill_rounded_rect(ctx.dl, g.track, radius, ctx.theme.track)
		filled := ctx.theme.accent
		if n.c_disabled {
			filled = ctx.theme.disabled
		}
		fw := i32(g.frac * f32(g.track.w) + 0.5)
		if fw > 0 {
			fr := g.track
			fr.w = fw
			dl.fill_rounded_rect(ctx.dl, fr, radius, filled)
		}
	}
	if g.thumb_r > 0 {
		bw := max(1, scale_px(ctx, 1))
		thumb_fill := ctx.theme.surface
		if n.c_disabled {
			thumb_fill = disabled_bg_of(ctx)
		} else if n.pressed {
			thumb_fill = ctx.theme.pressed
		} else if n.hovered {
			thumb_fill = ctx.theme.hover
		}
		dl.fill_circle(ctx.dl, g.thumb_cx, g.thumb_cy, g.thumb_r, thumb_fill)
		stroke_r := g.thumb_r - f32(bw) / 2
		if stroke_r > 0 {
			stroke_col := theme.control_outline_of(ctx.theme)
			if n.c_disabled {
				stroke_col = ctx.theme.border
			}
			dl.stroke_circle(ctx.dl, g.thumb_cx, g.thumb_cy, stroke_r, f32(bw), stroke_col)
		}
	}
}

// paint_separator draws one crisp 1px theme.border line through
// the centre of the rect (the whole rect when the thin axis is
// already 1 device px); the rest of the rect stays transparent.
paint_separator :: proc(ctx: ^Context, n: ^Node) {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	col := ctx.theme.border
	if u32(n.c_style.border) != 0 {
		col = n.c_style.border
	}
	bw := max(1, scale_px(ctx, 1))
	if n.c_vertical {
		lw := min(bw, rect.w)
		dl.fill_rect(ctx.dl, {rect.x + (rect.w - lw) / 2, rect.y, lw, rect.h}, col)
	} else {
		lh := min(bw, rect.h)
		dl.fill_rect(ctx.dl, {rect.x, rect.y + (rect.h - lh) / 2, rect.w, lh}, col)
	}
}

// paint_label_wrap draws a wrapped label line by line, centred
// vertically in its rect (the measure height already includes
// the half-pad insets). An ellipsized last line gets its glyph.
paint_label_wrap :: proc(ctx: ^Context, n: ^Node) -> Error {
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	ascent, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	if line_h <= 0 {
		return nil
	}
	inner_w := max(0, n.c_rect.w - 2 * pad)
	opts := Para_Opts{max_w = inner_w, max_lines = n.c_cols, align = Align(n.c_gap_y), ellipsis = n.c_gap_x & LABEL_ELLIPSIS != 0}
	buf: [MAX_PARA_LINES]Para_Line
	count := para_layout(ctx, n.c_text, style, opts, buf[:])
	lines := buf[:min(count, len(buf))]
	total_h := sat_i32(i64(len(lines)) * i64(line_h))
	top := n.c_rect.y + max(0, (n.c_rect.h - total_h) / 2)
	color := label_color(ctx, n)
	var_err: Error = nil
	for l, i in lines {
		baseline := top + i32(i) * line_h + ascent
		x := n.c_rect.x + pad + l.x
		seg := n.c_text[l.start:l.end]
		if e := draw_text(ctx, x, baseline, seg, style, color, max_w(inner_w - l.x)); e != nil && var_err == nil {
			var_err = e
		}
		if l.ellipsized {
			ew_x := x + l.width
			if e := draw_text(ctx, ew_x, baseline, "…", style, color, max_w(inner_w - l.x - l.width)); e != nil && var_err == nil {
				var_err = e
			}
		}
	}
	return var_err
}

max_w :: proc(v: i32) -> i32 {
	return max(0, v)
}

paint_label_single :: proc(ctx: ^Context, n: ^Node) -> Error {
	style := committed_style(ctx, n, false)
	pad := cpad_px(ctx, n)
	inner_w := max(0, n.c_rect.w - 2 * pad)
	if inner_w <= 0 || len(n.c_text) == 0 {
		return nil
	}
	color := label_color(ctx, n)
	align := Align(n.c_gap_y)
	base := baseline_for(ctx, n.c_rect, style)
	tw := wrap_measure(ctx, n.c_text, style)
	if n.c_gap_x & LABEL_ELLIPSIS != 0 && tw > inner_w {
		buf: [2]Para_Line
		opts := Para_Opts{max_w = inner_w, max_lines = 1, align = align, ellipsis = true}
		count := para_layout(ctx, n.c_text, style, opts, buf[:])
		if count > 0 {
			l := buf[0]
			x := n.c_rect.x + pad + l.x
			seg := n.c_text[l.start:l.end]
			err := draw_text(ctx, x, base, seg, style, color, max_w(inner_w - l.x))
			if l.ellipsized {
				e2 := draw_text(ctx, x + l.width, base, "…", style, color, max_w(inner_w - l.x - l.width))
				if err == nil {
					err = e2
				}
			}
			return err
		}
	}
	x := n.c_rect.x + pad + para_align_x(align, inner_w, tw)
	return draw_text(ctx, x, base, n.c_text, style, color, inner_w)
}

paint_text_node :: proc(ctx: ^Context, n: ^Node, text: string, bold: bool, color: canvas.Color) -> Error {
	style := committed_style(ctx, n, bold)
	pad := cpad_px(ctx, n)
	base := baseline_for(ctx, n.c_rect, style)
	return draw_text(ctx, n.c_rect.x + pad, base, text, style, color, max(0, n.c_rect.w - 2 * pad))
}
