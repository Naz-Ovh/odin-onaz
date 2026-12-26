// Painting for the HSV color picker, plus the shared Hue
// wheel / rotating SV triangle geometry helpers used by
// color_picker.odin hit-testing. draw() recomputes geometry
// from cfg.bounds (see compute_geom in color_picker.odin),
// stores it in State, and paints a minimalist picker: a
// 1px-antialiased Hue wheel ring, a rotating equilateral SV
// triangle with signed-distance antialiased edges, an
// optional slim rounded Alpha pill over a checkerboard, a
// single current-color preview chip over a checkerboard,
// hex/RGBA text readout, rounded preset swatches in 2 rows,
// and crisp
// double-ring indicators (white ring plus subtle dark
// outline). Style follows theme.Theme tokens where the
// content does not dictate its own colors.
package color_picker

import "core:math"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

CHECKER_CELL :: 6
CHIP_RADIUS :: 4
CHECKER_LIGHT :: canvas.Color(0xff_ff_ff_ff)
CHECKER_DARK :: canvas.Color(0xff_c0_c0_c0)
RETICLE_WHITE :: canvas.Color(0xff_ff_ff_ff)
DARK_OUTLINE :: canvas.Color(0x8c_00_00_00)
FALLBACK_BORDER :: canvas.Color(0xff_80_80_80)
FALLBACK_TEXT :: canvas.Color(0xff_00_00_00)
FALLBACK_MUTED :: canvas.Color(0xff_60_60_60)

// div255u divides a channel product by 255 with rounding,
// for premultiplied compositing (canvas.Color is
// premultiplied ARGB, so coverage scaling and over must
// stay in premultiplied space to avoid dark fringes).
div255u :: proc(x: u32) -> u32 {
	x2 := x + 128
	return (x2 + (x2 >> 8)) >> 8
}

// blend_cov composites src at coverage cov over the pixel
// at (x, y), which the caller has clipped to the canvas.
// Opaque sources at full coverage replace the pixel.
blend_cov :: proc(c: ^canvas.Canvas, x: i32, y: i32, src: canvas.Color, cov: f32) {
	if cov <= 0 || x < 0 || y < 0 || x >= c.width || y >= c.height {
		return
	}
	covc := clamp01(cov)
	s := u32(src)
	idx := int(y) * int(c.stride) + int(x)
	if covc >= 1 && (s >> 24) == 0xff {
		c.pixels[idx] = s
		return
	}
	covb := u32(covc * 255 + 0.5)
	if covb == 0 {
		return
	}
	sa := div255u((s >> 24) * covb)
	if sa == 0 {
		return
	}
	sr := div255u(((s >> 16) & 0xff) * covb)
	sg := div255u(((s >> 8) & 0xff) * covb)
	sb := div255u((s & 0xff) * covb)
	inv := 255 - sa
	d := c.pixels[idx]
	a := sa + div255u((d >> 24) * inv)
	r := sr + div255u(((d >> 16) & 0xff) * inv)
	g := sg + div255u(((d >> 8) & 0xff) * inv)
	b := sb + div255u(((d >> 16) & 0xff) * inv)
	c.pixels[idx] = a << 24 | r << 16 | g << 8 | b
}

// rounded_rect_sd is the signed distance to a rounded rect
// (negative inside); rad is clamped to the smaller half-side.
rounded_rect_sd :: proc(px: f32, py: f32, r: canvas.Rect, rad_in: f32) -> f32 {
	rad := min(rad_in, f32(min(max(r.w, 0), max(r.h, 0))) / 2)
	if rad < 0 {
		rad = 0
	}
	cx := f32(r.x) + f32(r.w) / 2
	cy := f32(r.y) + f32(r.h) / 2
	qx := abs(px - cx) - (f32(r.w) / 2 - rad)
	qy := abs(py - cy) - (f32(r.h) / 2 - rad)
	ox := max(qx, 0)
	oy := max(qy, 0)
	return math.sqrt(ox * ox + oy * oy) + min(max(qx, qy), 0) - rad
}

rounded_cov :: proc(px: f32, py: f32, r: canvas.Rect, rad: f32) -> f32 {
	return clamp01(0.5 - rounded_rect_sd(px, py, r, rad))
}

// seg_dist is the distance from a point to segment ab.
seg_dist :: proc(px: f32, py: f32, a: [2]f32, b: [2]f32) -> f32 {
	dx := b[0] - a[0]
	dy := b[1] - a[1]
	len2 := dx * dx + dy * dy
	t: f32 = 0
	if len2 > 0 {
		t = clamp01(((px - a[0]) * dx + (py - a[1]) * dy) / len2)
	}
	ex := px - (a[0] + t * dx)
	ey := py - (a[1] + t * dy)
	return math.sqrt(ex * ex + ey * ey)
}

checker_at :: proc(x: i32, y: i32, ox: i32, oy: i32, cell: i32 = CHECKER_CELL) -> canvas.Color {
	return CHECKER_LIGHT if ((x - ox) / cell + (y - oy) / cell) % 2 == 0 else CHECKER_DARK
}

visible_rect :: proc(c: ^canvas.Canvas, r: canvas.Rect) -> canvas.Rect {
	return canvas.intersect(canvas.intersect(r, c.clip), canvas.Rect{0, 0, c.width, c.height})
}

// draw paints the picker for s into cfg.bounds on c (by
// value; the pixel slice is shared), stores the hit geometry
// in s, and returns true. It returns false for a nil state,
// a nil text iface, an unusable canvas, or bounds too small
// for any wheel. Per-pixel painting stays inside the canvas
// clip; shape primitives respect the clip as well, so caller
// clipping is always honored. A disabled Config paints a
// dimmed picker (indicators stay crisp on top of the wash).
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
		radp := paint_radius(g.bounds, th, g.scale)
		if radp > 0 {
			canvas.fill_rounded_rect(&cc, g.bounds, radp, th.surface)
		} else {
			canvas.fill_rect(&cc, g.bounds, th.surface)
		}
	}
	paint_hue_wheel(&cc, g)
	paint_tri(&cc, g, cur_hsva.h)
	if g.show_alpha {
		paint_alpha_pill(&cc, g, cur_hsva)
	}
	paint_preview_pill(&cc, g, cur)
	if cfg.show_swatches {
		hover := -1
		if s.ptr_valid {
			hover = preset_at(g, s.ptr_x, s.ptr_y)
		}
		paint_presets_row(&cc, g, cfg, th, cur, hover)
	}
	paint_readout(&cc, g, cfg, text, th, cur)
	if cfg.disabled && u32(th.disabled_bg) >> 24 > 0 {
		wash := fade_color(th.disabled_bg, 0x80)
		radp := paint_radius(g.bounds, th, g.scale)
		if radp > 0 {
			canvas.fill_rounded_rect(&cc, g.bounds, radp, wash)
		} else {
			canvas.fill_rect(&cc, g.bounds, wash)
		}
	}
	if g.show_alpha {
		arad := min(g.alpha.w, g.alpha.h) / 2
		canvas.stroke_rounded_rect(&cc, g.alpha, arad, ui.scale_at(g.scale, ui.BORDER_W), border_of(th))
	}
	paint_preview_border(&cc, g, th)
	outer_border(&cc, g.bounds, th, g.scale)
	paint_hue_thumb(&cc, g, cur_hsva)
	paint_sv_reticle(&cc, g, cur_hsva)
	if g.show_alpha {
		paint_alpha_knob(&cc, g, cur_hsva, cur)
	}
	return true
}

// paint_hue_wheel composites the pure-hue ring pixel by
// pixel: coverage is the difference of the two rim
// coverages, giving a smooth 1px antialiased edge on both
// rims over any background, and the hue at each pixel is
// atan2(dy, dx) mapped into [0, 360).
paint_hue_wheel :: proc(c: ^canvas.Canvas, g: Geom) {
	if g.r_outer <= 0 || g.wheel.w <= 0 || g.wheel.h <= 0 {
		return
	}
	bbox := canvas.Rect{sat_sub(g.wheel.x, 1), sat_sub(g.wheel.y, 1), sat_add(g.wheel.w, 2), sat_add(g.wheel.h, 2)}
	vis := visible_rect(c, bbox)
	if vis.w <= 0 || vis.h <= 0 {
		return
	}
	for y in vis.y ..< vis.y + vis.h {
		dy := f32(y) + 0.5 - g.cy
		for x in vis.x ..< vis.x + vis.w {
			dx := f32(x) + 0.5 - g.cx
			d := math.sqrt(dx * dx + dy * dy)
			cov := clamp01(g.r_outer + 0.5 - d) - clamp01(g.r_inner + 0.5 - d)
			if cov <= 0 {
				continue
			}
			hd := wrap_hue(math.atan2(dy, dx) * RAD2DEG)
			col := hsva_to_color(HSVA{h = hd, s = 1, v = 1, a = 1})
			blend_cov(c, x, y, col, cov)
		}
	}
}

// paint_tri composites the rotating SV triangle pixel by
// pixel: coverage comes from the signed distance to the
// nearest edge (smooth 1px antialiasing), and the color
// inside comes from the exact barycentric weights, so the
// gradient is seamless through the interior.
paint_tri :: proc(c: ^canvas.Canvas, g: Geom, hue_deg: f32) {
	if g.r_tri <= 0 {
		return
	}
	ph, pw, pb := tri_vertices(g, hue_deg)
	min_x := i32(math.floor(min(ph[0], min(pw[0], pb[0])))) - 2
	max_x := i32(math.ceil(max(ph[0], max(pw[0], pb[0])))) + 2
	min_y := i32(math.floor(min(ph[1], min(pw[1], pb[1])))) - 2
	max_y := i32(math.ceil(max(ph[1], max(pw[1], pb[1])))) + 2
	bbox := canvas.Rect{min_x, min_y, sat_sub(max_x, min_x), sat_sub(max_y, min_y)}
	vis := visible_rect(c, bbox)
	if vis.w <= 0 || vis.h <= 0 {
		return
	}
	for y in vis.y ..< vis.y + vis.h {
		py := f32(y) + 0.5
		for x in vis.x ..< vis.x + vis.w {
			px := f32(x) + 0.5
			wh, ww, wb := tri_bary(ph, pw, pb, {px, py})
			inside := wh >= 0 && ww >= 0 && wb >= 0
			d := min(seg_dist(px, py, ph, pw), min(seg_dist(px, py, pw, pb), seg_dist(px, py, pb, ph)))
			sd := d
			if inside {
				sd = -d
			}
			cov := clamp01(0.5 - sd)
			if cov <= 0 {
				continue
			}
			cw_h := clamp01(wh)
			cw_w := clamp01(ww)
			cw_b := clamp01(wb)
			sum := cw_h + cw_w + cw_b
			if sum <= 0 {
				continue
			}
			cw_h /= sum
			cw_w /= sum
			v := clamp01(cw_h + cw_w)
			s: f32 = 0
			if v > 0 {
				s = clamp01(cw_h / v)
			}
			col := hsva_to_color(HSVA{h = hue_deg, s = s, v = v, a = 1})
			blend_cov(c, x, y, col, cov)
		}
	}
}

// paint_alpha_pill paints the slim rounded Alpha pill: a
// fine checkerboard masked to the pill, overlaid with the
// vertical gradient from opaque (top) to transparent
// (bottom) at the current color. The 1px theme border is
// stroked by draw() after the disabled wash.
paint_alpha_pill :: proc(c: ^canvas.Canvas, g: Geom, base: HSVA) {
	if g.alpha.w <= 0 || g.alpha.h <= 0 {
		return
	}
	rad := f32(min(g.alpha.w, g.alpha.h)) / 2
	cell := ui.scale_at(g.scale, CHECKER_CELL)
	bbox := canvas.Rect{sat_sub(g.alpha.x, 1), sat_sub(g.alpha.y, 1), sat_add(g.alpha.w, 2), sat_add(g.alpha.h, 2)}
	vis := visible_rect(c, bbox)
	if vis.w <= 0 || vis.h <= 0 {
		return
	}
	for y in vis.y ..< vis.y + vis.h {
		py := f32(y) + 0.5
		t := clamp01((py - f32(g.alpha.y)) / f32(g.alpha.h))
		col := hsva_to_color(HSVA{h = base.h, s = base.s, v = base.v, a = 1 - t})
		for x in vis.x ..< vis.x + vis.w {
			px := f32(x) + 0.5
			cov := rounded_cov(px, py, g.alpha, rad)
			if cov <= 0 {
				continue
			}
			blend_cov(c, x, y, checker_at(x, y, g.alpha.x, g.alpha.y, cell), cov)
			blend_cov(c, x, y, col, cov)
		}
	}
}

// paint_preview_pill paints the single current-color chip:
// the current color over a checkerboard masked to the
// chip's rounded corners, so translucent colors
// read cleanly. The theme border is stroked by
// paint_preview_border.
paint_preview_pill :: proc(c: ^canvas.Canvas, g: Geom, cur: canvas.Color) {
	if g.curr.w <= 0 || g.curr.h <= 0 {
		return
	}
	rad := ui.scale_at(g.scale, CHIP_RADIUS)
	paint_rounded_checker(c, g.curr, rad, ui.scale_at(g.scale, CHECKER_CELL))
	canvas.fill_rounded_rect(c, g.curr, rad, cur)
}

// paint_rounded_checker fills r with the checkerboard
// masked to its rounded corners (radius rad).
paint_rounded_checker :: proc(c: ^canvas.Canvas, r: canvas.Rect, rad: i32, cell: i32 = CHECKER_CELL) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	bbox := canvas.Rect{sat_sub(r.x, 1), sat_sub(r.y, 1), sat_add(r.w, 2), sat_add(r.h, 2)}
	vis := visible_rect(c, bbox)
	for y in vis.y ..< vis.y + vis.h {
		py := f32(y) + 0.5
		for x in vis.x ..< vis.x + vis.w {
			cov := rounded_cov(f32(x) + 0.5, py, r, f32(rad))
			if cov > 0 {
				blend_cov(c, x, y, checker_at(x, y, r.x, r.y, cell), cov)
			}
		}
	}
}

paint_presets_row :: proc(c: ^canvas.Canvas, g: Geom, cfg: Config, th: theme.Theme, cur: canvas.Color, hover: int) {
	n := clamp(g.preset_n, 0, MAX_PRESETS)
	rad := ui.scale_at(g.scale, CHIP_RADIUS)
	cell := ui.scale_at(g.scale, CHECKER_CELL)
	bw := ui.scale_at(g.scale, ui.BORDER_W)
	for i in 0 ..< n {
		r := g.presets[i]
		if r.w <= 0 || r.h <= 0 {
			continue
		}
		col := preset_color_at(cfg, i)
		paint_rounded_checker(c, r, rad, cell)
		canvas.fill_rounded_rect(c, r, rad, col)
		edge := border_of(th)
		if col == cur || i == hover {
			edge = accent_of(th)
		}
		canvas.stroke_rounded_rect(c, r, rad, bw, edge)
	}
}

// paint_thumb draws a minimalist circular indicator: the
// fill disc inside a crisp white ring inside a subtle dark
// outline ring (antialiased canvas circles throughout).
paint_thumb :: proc(c: ^canvas.Canvas, cx: f32, cy: f32, radius: f32, fill: canvas.Color, u: f32 = 1) {
	if radius <= 0 {
		return
	}
	canvas.fill_circle(c, cx, cy, radius + 2 * u, DARK_OUTLINE)
	canvas.fill_circle(c, cx, cy, radius + u, RETICLE_WHITE)
	canvas.fill_circle(c, cx, cy, radius, fill)
}

// paint_hue_thumb centers the thumb on the ring mid-radius
// at the current hue, filled with the pure hue color.
paint_hue_thumb :: proc(c: ^canvas.Canvas, g: Geom, hsva: HSVA) {
	thick := g.r_outer - g.r_inner
	if thick <= 0 || g.r_outer <= 0 {
		return
	}
	u := unit_of(g.scale)
	rad := clamp(thick / 2 - u, 2 * u, 8 * u)
	mid := (g.r_outer + g.r_inner) / 2
	th := hsva.h * DEG2RAD
	cx := g.cx + mid * math.cos(th)
	cy := g.cy + mid * math.sin(th)
	fill := hsva_to_color(HSVA{h = hsva.h, s = 1, v = 1, a = 1})
	paint_thumb(c, cx, cy, rad, fill, u)
}

// paint_sv_reticle centers the reticle on the current SV
// point inside the triangle, filled with the current
// opaque color so it reads over white, black and hues.
paint_sv_reticle :: proc(c: ^canvas.Canvas, g: Geom, hsva: HSVA) {
	if g.r_tri <= 0 {
		return
	}
	p := tri_sv_to_point(g, hsva.h, hsva.s, hsva.v)
	u := unit_of(g.scale)
	rad := 5 * u
	if g.r_tri < 24 * u {
		rad = 3 * u
	}
	fill := hsva_to_color(HSVA{h = hsva.h, s = hsva.s, v = hsva.v, a = 1})
	paint_thumb(c, p[0], p[1], rad, fill, u)
}

// paint_alpha_knob centers the knob on the Alpha pill at
// (1 - a) * height, filled with the current color.
paint_alpha_knob :: proc(c: ^canvas.Canvas, g: Geom, hsva: HSVA, cur: canvas.Color) {
	if g.alpha.w <= 0 || g.alpha.h <= 0 {
		return
	}
	cx := f32(g.alpha.x) + f32(g.alpha.w) / 2
	cy := f32(g.alpha.y) + (1 - clamp01(hsva.a)) * f32(g.alpha.h)
	u := unit_of(g.scale)
	paint_thumb(c, cx, cy, 5 * u, cur, u)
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

paint_radius :: proc(r: canvas.Rect, th: theme.Theme, sc: i32 = 1000) -> i32 {
	rad := ui.scale_at(sc, th.radius)
	half := min(max(0, r.w), max(0, r.h)) / 2
	return min(rad, half)
}

outer_border :: proc(c: ^canvas.Canvas, r: canvas.Rect, th: theme.Theme, sc: i32 = 1000) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	rad := paint_radius(r, th, sc)
	bw := ui.scale_at(sc, ui.BORDER_W)
	main := border_of(th)
	canvas.stroke_rounded_rect(c, r, rad, bw, main)
	bottom := border_bottom_of(th)
	if bottom != main && r.w > 2 * rad + bw {
		y := f32(sat_add(r.y, r.h)) - f32(bw) * 0.5
		x0 := f32(sat_add(r.x, rad))
		x1 := f32(sat_sub(sat_sub(sat_add(r.x, r.w), bw), rad))
		canvas.stroke_line(c, x0, y, x1, y, f32(bw), bottom)
	}
}

// paint_preview_border strokes the single preview chip's
// theme border (matching its fill).
paint_preview_border :: proc(c: ^canvas.Canvas, g: Geom, th: theme.Theme) {
	if g.curr.w <= 0 || g.curr.h <= 0 {
		return
	}
	canvas.stroke_rounded_rect(c, g.curr, ui.scale_at(g.scale, CHIP_RADIUS), ui.scale_at(g.scale, ui.BORDER_W), border_of(th))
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
// pill and the R:G:B:A numeric readout under it, both
// from stack buffers (zero alloc).
paint_readout :: proc(c: ^canvas.Canvas, g: Geom, cfg: Config, text: ui.Text_Iface, th: theme.Theme, cur: canvas.Color) {
	style := ui.Text_Style{size_px = ui.scale_at(g.scale, font_size_of(th))}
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

