// Painting for the v1 controls (toggle, radio, slider,
// separator). Flat Precision Compact fills derived from theme
// tokens only; the spacer paints nothing. All drawing is
// clip-aware via canvas because paint_node sets the clip chain.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// even_inner grows inner by a pixel when needed so it centres in outer
// on whole pixels.
even_inner :: proc(outer, inner: i32) -> i32 {
	return inner + ((outer - inner) & 1)
}

// toggle_track_geom returns the pill track rect inside n: the
// logical pill at the pad inset, clamped to the rect and
// vertically centred, plus its corner radius.
toggle_track_geom :: proc(ctx: ^Context, n: ^Node) -> (track: canvas.Rect, radius: i32) {
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	avail_w := max(0, rect.w - 2 * pad)
	tw := min(scale_px(ctx, TOGGLE_W), avail_w)
	th := min(scale_px(ctx, TOGGLE_H), max(0, rect.h))
	if tw < 1 && avail_w > 0 {
		tw = 1
	}
	if th < 1 && rect.h > 0 {
		th = 1
	}
	track = {rect.x + pad, rect.y + (rect.h - th) / 2, tw, th}
	radius = round_radius(ctx, th)
	return
}

// paint_switch draws the track and knob shared by both toggles.
paint_switch :: proc(ctx: ^Context, n: ^Node, track: canvas.Rect, radius: i32) {
	if track.w <= 0 || track.h <= 0 {
		return
	}
	outline := theme.control_outline_of(ctx.theme)
	hover, press := primary_hover_of(ctx)
	on_fill := anim_state_color(ctx, n, ctx.theme.accent, hover, press)
	dl.fill_rounded_rect(ctx.dl, track, radius, blend_color(outline, on_fill, anim_value_t(ctx, n)))
	// The knob is parked left when off and right when on.
	knob_d := clamp(even_inner(track.h, scale_px(ctx, TOGGLE_KNOB)), 1, max(1, min(track.w, track.h)))
	inset := max(0, (track.h - knob_d) / 2)
	kx_left := f32(track.x + inset)
	kx_right := f32(track.x + track.w - inset - knob_d)
	kx := kx_left + (kx_right - kx_left) * anim_value_t(ctx, n)
	kr := f32(knob_d) / 2
	kcy := f32(track.y + inset) + kr
	if radius > 0 {
		dl.fill_circle(ctx.dl, kx + kr, kcy, kr, ctx.theme.accent_text)
	} else {
		dl.fill_rect(ctx.dl, {i32(kx + 0.5), track.y + inset, knob_d, knob_d}, ctx.theme.accent_text)
	}
}

paint_toggle :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	track, radius := toggle_track_geom(ctx, n)
	paint_switch(ctx, n, track, radius)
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
	d = min(scale_px(ctx, CHECK_SIZE), max(0, rect.h))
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
		bw := max(1, scale_px(ctx, BORDER_W))
		on_t := anim_value_t(ctx, n)
		fill := theme.field_bg_of(ctx.theme)
		if n.pressed {
			fill = ctx.theme.pressed
		} else if n.hovered {
			fill = ctx.theme.hover
		}
		fill = blend_color(fill, ctx.theme.accent, on_t)
		dl.fill_circle(ctx.dl, cx, cy, r, fill)
		line := blend_color(theme.control_outline_of(ctx.theme), ctx.theme.accent, on_t)
		stroke_r := r - f32(bw) / 2
		if stroke_r > 0 {
			dl.stroke_circle(ctx.dl, cx, cy, stroke_r, f32(bw), line)
		}
		if on_t > 0 {
			dot := even_inner(d, scale_px(ctx, OPTION_DOT))
			if dot >= d {
				dot = d / 2
			}
			if dot > 0 {
				dl.fill_circle(ctx.dl, cx, cy, f32(dot) / 2, blend_color(fill, ctx.theme.accent_text, on_t))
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
		radius := round_radius(ctx, g.track.h)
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
		bw := max(1, scale_px(ctx, BORDER_W))
		thumb_fill := ctx.theme.accent_text
		if n.c_disabled {
			thumb_fill = disabled_bg_of(ctx)
		} else if n.pressed {
			thumb_fill = ctx.theme.pressed
		} else if n.hovered {
			thumb_fill = ctx.theme.hover
		}
		if u32(ctx.theme.shadow_tab) != 0 {
			side := i32(g.thumb_r * 2)
			box := canvas.Rect{i32(g.thumb_cx - g.thumb_r + 0.5), i32(g.thumb_cy - g.thumb_r + 0.5), side, side}
			record_shadow(ctx.dl, box, side / 2, scale_px(ctx, SHADOW_LIFT_Y), scale_px(ctx, SHADOW_KNOB_BLUR), ctx.theme.shadow_tab)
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
		// A label of one line sits like the controls beside it.
		if len(lines) == 1 {
			baseline = baseline_for(ctx, n.c_rect, style)
		}
		x := n.c_rect.x + pad + l.x
		seg := n.c_text[l.start:l.end]
		// Right-to-left lines end on the left: the ellipsis goes there.
		ew_x := x + l.width
		room := max_w(inner_w - l.x)
		if rtl := text_is_rtl(seg); rtl {
			// A right-aligned line has no spare width, and the engine
			// must not cut one that shapes a pixel wider than its layout.
			room = inner_w
			if l.ellipsized {
				ew_x = x
				x += text_w_or(ctx, "…", style)
			}
		}
		if e := draw_text(ctx, x, baseline, seg, style, color, room); e != nil && var_err == nil {
			var_err = e
		}
		if l.ellipsized {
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
	// The text engine cuts a right-to-left line on the correct side itself.
	if n.c_gap_x & LABEL_ELLIPSIS != 0 && tw > inner_w && !text_is_rtl(n.c_text) {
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
