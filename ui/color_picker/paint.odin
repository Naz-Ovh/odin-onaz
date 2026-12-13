// Painting for the HSV color picker. draw() recomputes
// geometry from cfg.bounds (see compute_geom in
// color_picker.odin), stores it in State, and paints a flat
// Precision Compact picker clipped by the caller canvas
// clip: pixel-by-pixel SV gradient square, vertical Hue
// spectrum bar, Alpha checkerboard plus gradient bar, split
// current/previous preview swatch over a checkerboard,
// hex/RGBA text readout, preset swatches, crisp 1px borders,
// a dark+light double-ring SV reticle and bar indicators.
// Style follows theme.Theme tokens where the content does not
// dictate its own colors (SV/Hue/checkerboard are the
// picker's own colors in both themes).
package color_picker

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

CHECKER_CELL :: 6
CHECKER_LIGHT :: canvas.Color(0xff_ff_ff_ff)
CHECKER_DARK :: canvas.Color(0xff_c0_c0_c0)
RETICLE_BLACK :: canvas.Color(0xff_00_00_00)
RETICLE_WHITE :: canvas.Color(0xff_ff_ff_ff)
FALLBACK_BORDER :: canvas.Color(0xff_80_80_80)
FALLBACK_TEXT :: canvas.Color(0xff_00_00_00)
FALLBACK_MUTED :: canvas.Color(0xff_60_60_60)

// draw paints the picker for s into cfg.bounds on c (by
// value; the pixel slice is shared), stores the hit geometry
// in s, and returns true. It returns false for a nil state,
// a nil text iface, an unusable canvas, or bounds too small
// for any SV square. The SV square is written pixel by pixel
// inside the canvas clip; bars, checkerboards and swatches
// composite through canvas.fill_rect, so caller clipping is
// always respected. A disabled Config paints a dimmed picker.
draw :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if c.width <= 0 || c.height <= 0 || c.stride <= 0 || len(c.pixels) == 0 {
		return false
	}
	if i64(len(c.pixels)) < i64(c.stride) * i64(c.height) {
		return false
	}
	g := compute_geom(cfg)
	if !g.valid {
		s.geom_valid = false
		return false
	}
	s.geom = g
	s.geom_valid = true
	cc := c
	cur_hsva := normalize_hsva(s.hsva)
	cur := hsva_to_color(cur_hsva)
	if u32(th.surface) >> 24 > 0 {
		canvas.fill_rect(&cc, g.bounds, th.surface)
	}
	paint_sv_square(&cc, g, cur_hsva.h)
	paint_hue_bar(&cc, g)
	if g.show_alpha {
		paint_alpha_bar(&cc, g, cur_hsva)
	}
	paint_preview_swatch(&cc, g, cur, s.original)
	if cfg.show_swatches {
		paint_presets_row(&cc, g, cfg, th, cur)
	}
	paint_readout(&cc, g, cfg, text, th, cur)
	if cfg.disabled && u32(th.disabled_bg) >> 24 > 0 {
		canvas.fill_rect(&cc, g.bounds, fade_color(th.disabled_bg, 0x80))
	}
	rect_border(&cc, g.sv, border_of(th))
	rect_border(&cc, g.hue, border_of(th))
	if g.show_alpha {
		rect_border(&cc, g.alpha, border_of(th))
	}
	paint_preview_border(&cc, g, th)
	outer_border(&cc, g.bounds, th)
	paint_reticle(&cc, g.sv, cur_hsva)
	paint_bar_indicator(&cc, g.hue, cur_hsva.h / 360)
	if g.show_alpha {
		paint_bar_indicator(&cc, g.alpha, 1 - cur_hsva.a)
	}
	return true
}

font_size_of :: proc(th: theme.Theme) -> i32 {
	return th.font_size if th.font_size > 0 else 13
}

border_of :: proc(th: theme.Theme) -> canvas.Color {
	return th.border if u32(th.border) >> 24 > 0 else FALLBACK_BORDER
}

border_bottom_of :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.border_bottom) != 0 {
		return th.border_bottom
	}
	if u32(th.border) >> 24 > 0 {
		return th.border
	}
	return FALLBACK_BORDER
}

text_color_of :: proc(th: theme.Theme) -> canvas.Color {
	return th.text if u32(th.text) >> 24 > 0 else FALLBACK_TEXT
}

muted_color_of :: proc(th: theme.Theme) -> canvas.Color {
	return th.muted if u32(th.muted) >> 24 > 0 else FALLBACK_MUTED
}

accent_of :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.accent) >> 24 > 0 {
		return th.accent
	}
	return border_of(th)
}

// fade_color repaints c at the given straight alpha (the
// disabled wash), un-premultiplying first.
fade_color :: proc(c: canvas.Color, a: u8) -> canvas.Color {
	r, g, b, _ := straight_rgba8(c)
	return canvas.rgba(r, g, b, a)
}

paint_radius :: proc(r: canvas.Rect, th: theme.Theme) -> i32 {
	rad := max(0, th.radius)
	half := min(max(0, r.w), max(0, r.h)) / 2
	return min(rad, half)
}

rect_border :: proc(c: ^canvas.Canvas, r: canvas.Rect, color: canvas.Color) {
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	canvas.stroke_rounded_rect(c, r, 0, 1, color)
}

outer_border :: proc(c: ^canvas.Canvas, r: canvas.Rect, th: theme.Theme) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	rad := paint_radius(r, th)
	main := border_of(th)
	canvas.stroke_rounded_rect(c, r, rad, 1, main)
	bottom := border_bottom_of(th)
	if bottom != main && r.w > 2 * rad + 1 {
		y := f32(sat_add(r.y, r.h)) - 0.5
		x0 := f32(sat_add(r.x, rad))
		x1 := f32(sat_sub(sat_sub(sat_add(r.x, r.w), 1), rad))
		canvas.stroke_line(c, x0, y, x1, y, 1, bottom)
	}
}

visible_rect :: proc(c: ^canvas.Canvas, r: canvas.Rect) -> canvas.Rect {
	return canvas.intersect(canvas.intersect(r, c.clip), canvas.Rect{0, 0, c.width, c.height})
}

metrics_of :: proc(text: ui.Text_Iface, style: ui.Text_Style) -> (ascent: i32, line_h: i32) {
	if text.metrics == nil {
		fs := style.size_px if style.size_px > 0 else 13
		return fs * 4 / 5, fs * 6 / 5
	}
	a, _, l := text.metrics(text.ctx, style)
	return max(0, a), max(0, l)
}

baseline_in :: proc(y: i32, h: i32, ascent: i32, line_h: i32) -> i32 {
	return sat_add(y, sat_add(ascent, max(0, (h - line_h) / 2)))
}

draw_line :: proc(c: ^canvas.Canvas, text: ui.Text_Iface, str: string, x: i32, baseline: i32, style: ui.Text_Style, color: canvas.Color, max_w: i32) {
	if len(str) == 0 || max_w <= 0 || text.draw == nil {
		return
	}
	_, _ = text.draw(text.ctx, c, x, baseline, str, style, color, max_w)
}

// paint_sv_square writes the opaque SV gradient directly,
// one pixel at a time inside the clip: s grows left to
// right, v falls top to bottom, at the current hue.
paint_sv_square :: proc(c: ^canvas.Canvas, g: Geom, h: f32) {
	vis := visible_rect(c, g.sv)
	if vis.w <= 0 || vis.h <= 0 || g.sv.w <= 0 || g.sv.h <= 0 {
		return
	}
	for y in vis.y ..< vis.y + vis.h {
		v := 1 - (f32(y - g.sv.y) + 0.5) / f32(g.sv.h)
		row := int(y) * int(c.stride)
		for x in vis.x ..< vis.x + vis.w {
			s := (f32(x - g.sv.x) + 0.5) / f32(g.sv.w)
			col := hsva_to_color(HSVA{h = h, s = clamp01(s), v = clamp01(v), a = 1})
			c.pixels[row + int(x)] = u32(col)
		}
	}
}

// paint_hue_bar fills one spectrum row per pixel row: hue
// sweeps 0..360 top to bottom at full saturation/value.
paint_hue_bar :: proc(c: ^canvas.Canvas, g: Geom) {
	vis := visible_rect(c, g.hue)
	if vis.w <= 0 || vis.h <= 0 || g.hue.h <= 0 {
		return
	}
	for y in vis.y ..< vis.y + vis.h {
		t := (f32(y - g.hue.y) + 0.5) / f32(g.hue.h)
		col := hsva_to_color(HSVA{h = wrap_hue(t * 360), s = 1, v = 1, a = 1})
		canvas.fill_rect(c, canvas.Rect{vis.x, y, vis.w, 1}, col)
	}
}

// paint_checkerboard fills r with a crisp light/dark checker
// (cell phase anchored at r origin), clipped by fill_rect.
paint_checkerboard :: proc(c: ^canvas.Canvas, r: canvas.Rect) {
	vis := visible_rect(c, r)
	if vis.w <= 0 || vis.h <= 0 {
		return
	}
	for yy := vis.y; yy < vis.y + vis.h; yy += CHECKER_CELL {
		row := (yy - r.y) / CHECKER_CELL
		for xx := vis.x; xx < vis.x + vis.w; xx += CHECKER_CELL {
			col := (xx - r.x) / CHECKER_CELL
			tone := CHECKER_LIGHT if (row + col) % 2 == 0 else CHECKER_DARK
			cw := min(CHECKER_CELL, sat_add(r.x, r.w) - xx)
			ch := min(CHECKER_CELL, sat_add(r.y, r.h) - yy)
			canvas.fill_rect(c, canvas.Rect{xx, yy, cw, ch}, tone)
		}
	}
}

// paint_alpha_bar paints the checkerboard, then one
// composited gradient row per pixel row: alpha falls from
// 1 at the top to 0 at the bottom at the current color.
paint_alpha_bar :: proc(c: ^canvas.Canvas, g: Geom, base: HSVA) {
	paint_checkerboard(c, g.alpha)
	vis := visible_rect(c, g.alpha)
	if vis.w <= 0 || vis.h <= 0 || g.alpha.h <= 0 {
		return
	}
	for y in vis.y ..< vis.y + vis.h {
		t := (f32(y - g.alpha.y) + 0.5) / f32(g.alpha.h)
		col := hsva_to_color(HSVA{h = base.h, s = base.s, v = base.v, a = clamp01(1 - t)})
		canvas.fill_rect(c, canvas.Rect{vis.x, y, vis.w, 1}, col)
	}
}

paint_preview_swatch :: proc(c: ^canvas.Canvas, g: Geom, cur: canvas.Color, orig: canvas.Color) {
	combined := canvas.Rect{g.curr.x, g.curr.y, sat_add(g.curr.w, g.prev.w), g.curr.h}
	paint_checkerboard(c, combined)
	canvas.fill_rect(c, g.curr, cur)
	canvas.fill_rect(c, g.prev, orig)
}

paint_preview_border :: proc(c: ^canvas.Canvas, g: Geom, th: theme.Theme) {
	combined := canvas.Rect{g.curr.x, g.curr.y, sat_add(g.curr.w, g.prev.w), g.curr.h}
	rect_border(c, combined, border_of(th))
	if g.prev.w > 0 && g.prev.h > 0 {
		canvas.fill_rect(c, canvas.Rect{g.prev.x, g.prev.y, 1, g.prev.h}, border_of(th))
	}
}

paint_presets_row :: proc(c: ^canvas.Canvas, g: Geom, cfg: Config, th: theme.Theme, cur: canvas.Color) {
	n := clamp(g.preset_n, 0, MAX_PRESETS)
	for i in 0 ..< n {
		r := g.presets[i]
		if r.w <= 0 || r.h <= 0 {
			continue
		}
		col := preset_color_at(cfg, i)
		paint_checkerboard(c, r)
		canvas.fill_rect(c, r, col)
		edge := accent_of(th) if col == cur else border_of(th)
		rect_border(c, r, edge)
	}
}

append_str :: proc(buf: []u8, n: int, s: string) -> int {
	m := n
	for i in 0 ..< len(s) {
		if m >= len(buf) {
			return m
		}
		buf[m] = s[i]
		m += 1
	}
	return m
}

append_dec :: proc(buf: []u8, n: int, v: u32) -> int {
	tmp: [10]u8
	t := 0
	x := v
	if x == 0 {
		tmp[0] = '0'
		t = 1
	} else {
		for x > 0 {
			tmp[t] = u8(48 + x % 10)
			x /= 10
			t += 1
		}
	}
	m := n
	for i in 0 ..< t {
		if m >= len(buf) {
			return m
		}
		buf[m] = tmp[t - 1 - i]
		m += 1
	}
	return m
}

// paint_readout paints the hex string right of the preview
// swatch and the R:G:B:A numeric readout under it, both
// from stack buffers (zero alloc).
paint_readout :: proc(c: ^canvas.Canvas, g: Geom, cfg: Config, text: ui.Text_Iface, th: theme.Theme, cur: canvas.Color) {
	style := ui.Text_Style{size_px = font_size_of(th)}
	ascent, line_h := metrics_of(text, style)
	hexbuf: [9]u8
	hexs := format_hex(cur, cfg.show_alpha, hexbuf[:])
	if g.hex_rect.w > 0 && g.hex_rect.h > 0 && len(hexs) > 0 {
		base := baseline_in(g.hex_rect.y, g.hex_rect.h, ascent, line_h)
		draw_line(c, text, hexs, g.hex_rect.x, base, style, text_color_of(th), g.hex_rect.w)
	}
	if g.rgba_rect.w > 0 && g.rgba_rect.h > 0 {
		r8, g8, b8, a8 := straight_rgba8(cur)
		buf: [40]u8
		n := append_str(buf[:], 0, "R:")
		n = append_dec(buf[:], n, u32(r8))
		n = append_str(buf[:], n, " G:")
		n = append_dec(buf[:], n, u32(g8))
		n = append_str(buf[:], n, " B:")
		n = append_dec(buf[:], n, u32(b8))
		n = append_str(buf[:], n, " A:")
		n = append_dec(buf[:], n, u32(a8))
		base := baseline_in(g.rgba_rect.y, g.rgba_rect.h, ascent, line_h)
		draw_line(c, text, string(buf[:n]), g.rgba_rect.x, base, style, muted_color_of(th), g.rgba_rect.w)
	}
}

// paint_reticle strokes the double ring: a 3px black ring
// under a 1px white ring at the same radius, so the marker
// stays visible over both white and black SV regions.
paint_reticle :: proc(c: ^canvas.Canvas, sv: canvas.Rect, hsva: HSVA) {
	if sv.w <= 0 || sv.h <= 0 {
		return
	}
	cx := f32(sv.x) + hsva.s * f32(sv.w)
	cy := f32(sv.y) + (1 - hsva.v) * f32(sv.h)
	canvas.stroke_circle(c, cx, cy, 6, 3, RETICLE_BLACK)
	canvas.stroke_circle(c, cx, cy, 6, 1, RETICLE_WHITE)
}

// paint_bar_indicator draws a white tick with a black core
// across a vertical bar at fraction t (0 top, 1 bottom),
// extending 2px past either edge into the gaps.
paint_bar_indicator :: proc(c: ^canvas.Canvas, bar: canvas.Rect, t: f32) {
	if bar.w <= 0 || bar.h <= 0 {
		return
	}
	yi := bar.y + i32(clamp01(t) * f32(bar.h - 1) + 0.5)
	yi = clamp(yi, bar.y, sat_add(bar.y, bar.h) - 1)
	tick := canvas.Rect{sat_sub(bar.x, 2), sat_sub(yi, 1), sat_add(bar.w, 4), 3}
	canvas.fill_rect(c, tick, RETICLE_WHITE)
	canvas.fill_rect(c, canvas.Rect{tick.x, yi, tick.w, 1}, RETICLE_BLACK)
}
