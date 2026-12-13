// Painting for the HSV color picker, plus the shared Hue
// wheel / rotating SV triangle geometry helpers used by
// color_picker.odin hit-testing. draw() recomputes geometry
// from cfg.bounds (see compute_geom in color_picker.odin),
// stores it in State, and paints a minimalist picker: a
// 1px-antialiased Hue wheel ring, a rotating equilateral SV
// triangle with signed-distance antialiased edges, an
// optional slim rounded Alpha pill over a checkerboard, a
// split current/previous preview pill over a checkerboard,
// hex/RGBA text readout, rounded preset swatches, and crisp
// double-ring indicators (white ring plus subtle dark
// outline). Style follows theme.Theme tokens where the
// content does not dictate its own colors.
package color_picker

import "core:math"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

CHECKER_CELL :: 6
CHECKER_LIGHT :: canvas.Color(0xff_ff_ff_ff)
CHECKER_DARK :: canvas.Color(0xff_c0_c0_c0)
RETICLE_WHITE :: canvas.Color(0xff_ff_ff_ff)
DARK_OUTLINE :: canvas.Color(0x8c_00_00_00)
FALLBACK_BORDER :: canvas.Color(0xff_80_80_80)
FALLBACK_TEXT :: canvas.Color(0xff_00_00_00)
FALLBACK_MUTED :: canvas.Color(0xff_60_60_60)

// wheel_radii derives the ring and triangle radii from the
// wheel side: outer inset 1px for antialiasing, ring
// thickness about 15% of the outer radius (at least 10px
// when there is room, at most 40%), and the SV triangle
// inset from the inner rim by a small breathing gap.
wheel_radii :: proc(side: i32) -> (outer, inner, tri: f32) {
	if side <= 0 {
		return
	}
	outer = f32(side) / 2 - 1
	if outer < 0 {
		outer = 0
	}
	thick := outer * 0.15
	if outer >= 34 {
		thick = max(thick, 10)
	}
	thick = min(thick, outer * 0.4)
	inner = outer - thick
	if inner < 0 {
		inner = 0
	}
	gap := clamp(outer * 0.06, 1, 5)
	tri = inner - gap
	if tri < 0 {
		tri = 0
	}
	return
}

// tri_vertices returns the rotating SV triangle vertices at
// hue_deg: P_H (pure hue) at the hue angle, P_W (white) at
// +120 degrees and P_B (black) at +240 degrees, all on the
// g.r_tri circumcircle. Screen y grows downward, matching
// the atan2(dy, dx) hue mapping of the wheel.
tri_vertices :: proc(g: Geom, hue_deg: f32) -> (ph, pw, pb: [2]f32) {
	th := wrap_hue(hue_deg) * DEG2RAD
	ph = {g.cx + g.r_tri * math.cos(th), g.cy + g.r_tri * math.sin(th)}
	th_w := th + f32(2.0943951023931953)
	pw = {g.cx + g.r_tri * math.cos(th_w), g.cy + g.r_tri * math.sin(th_w)}
	th_b := th + f32(4.1887902047863905)
	pb = {g.cx + g.r_tri * math.cos(th_b), g.cy + g.r_tri * math.sin(th_b)}
	return
}

// tri_bary solves p = wh*ph + ww*pw + wb*pb with the weights
// summing to 1 (exact for any non-degenerate triangle).
tri_bary :: proc(ph: [2]f32, pw: [2]f32, pb: [2]f32, p: [2]f32) -> (wh, ww, wb: f32) {
	ax := ph[0] - pb[0]
	ay := ph[1] - pb[1]
	bx := pw[0] - pb[0]
	by := pw[1] - pb[1]
	det := ax * by - ay * bx
	if det == 0 {
		return 1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0
	}
	px := p[0] - pb[0]
	py := p[1] - pb[1]
	wh = (px * by - py * bx) / det
	ww = (ax * py - ay * px) / det
	wb = 1 - wh - ww
	return
}

// tri_sv_to_point maps (s, v) to a point: the barycentric
// weights are w_h = s*v, w_w = (1-s)*v, w_b = 1-v.
tri_sv_to_point :: proc(g: Geom, hue_deg: f32, s: f32, v: f32) -> [2]f32 {
	ph, pw, pb := tri_vertices(g, hue_deg)
	sc := clamp01(s)
	vc := clamp01(v)
	wh := sc * vc
	ww := (1 - sc) * vc
	wb := 1 - vc
	return {
		wh * ph[0] + ww * pw[0] + wb * pb[0],
		wh * ph[1] + ww * pw[1] + wb * pb[1],
	}
}

// closest_on_seg returns the closest point on segment ab to
// p and its squared distance.
closest_on_seg :: proc(p: [2]f32, a: [2]f32, b: [2]f32) -> (q: [2]f32, d2: f32) {
	dx := b[0] - a[0]
	dy := b[1] - a[1]
	len2 := dx * dx + dy * dy
	t: f32 = 0
	if len2 > 0 {
		t = clamp01(((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2)
	}
	q = {a[0] + t * dx, a[1] + t * dy}
	ex := p[0] - q[0]
	ey := p[1] - q[1]
	d2 = ex * ex + ey * ey
	return
}

// clamp_to_tri returns p unchanged when inside the triangle,
// else the closest point on its boundary (nearest edge or
// vertex), so drags outside clamp smoothly along the edges.
clamp_to_tri :: proc(p: [2]f32, ph: [2]f32, pw: [2]f32, pb: [2]f32) -> [2]f32 {
	wh, ww, wb := tri_bary(ph, pw, pb, p)
	if wh >= 0 && ww >= 0 && wb >= 0 {
		return p
	}
	edges := [3][2][2]f32{{ph, pw}, {pw, pb}, {pb, ph}}
	best := ph
	best_d2 := f32(max(f32))
	for e in edges {
		q, d2 := closest_on_seg(p, e[0], e[1])
		if d2 < best_d2 {
			best_d2 = d2
			best = q
		}
	}
	return best
}

// tri_point_to_sv inverts tri_sv_to_point: clamp to the
// triangle, then v = w_h + w_w and s = w_h / v (0 when v is 0).
tri_point_to_sv :: proc(g: Geom, hue_deg: f32, p: [2]f32) -> (s: f32, v: f32) {
	ph, pw, pb := tri_vertices(g, hue_deg)
	cp := clamp_to_tri(p, ph, pw, pb)
	wh, ww, wb := tri_bary(ph, pw, pb, cp)
	_ = wb
	wh = clamp01(wh)
	ww = clamp01(ww)
	v = clamp01(wh + ww)
	if v > 0 {
		s = clamp01(wh / v)
	} else {
		s = 0
	}
	return
}

// tri_hit is true when the pixel center is inside the SV
// triangle at hue_deg (with a small tolerance so vertex
// clicks on a rounded pixel still land).
tri_hit :: proc(g: Geom, hue_deg: f32, x: i32, y: i32) -> bool {
	if g.r_tri <= 0 {
		return false
	}
	ph, pw, pb := tri_vertices(g, hue_deg)
	wh, ww, wb := tri_bary(ph, pw, pb, {f32(x) + 0.5, f32(y) + 0.5})
	tol := f32(-0.02)
	return wh >= tol && ww >= tol && wb >= tol
}

// hue_hit is true when the pixel center lies on the wheel
// ring (within 1px tolerance on each rim).
hue_hit :: proc(g: Geom, x: i32, y: i32) -> bool {
	dx := f32(x) + 0.5 - g.cx
	dy := f32(y) + 0.5 - g.cy
	d := math.sqrt(dx * dx + dy * dy)
	return d >= g.r_inner - 1 && d <= g.r_outer + 1
}

// pill_hit is true when (x, y) lies in the rounded Alpha pill
// rect: inside the rect and, in the corner squares, within
// the end-cap circles of a vertical capsule.
pill_hit :: proc(r: canvas.Rect, x: i32, y: i32) -> bool {
	if !point_in(r, x, y) {
		return false
	}
	rad := f32(min(r.w, r.h)) / 2
	if rad <= 0 {
		return true
	}
	px := f32(x) + 0.5
	py := f32(y) + 0.5
	cx := f32(r.x) + f32(r.w) / 2
	lo := f32(r.y) + rad
	hi := f32(sat_add(r.y, r.h)) - rad
	sy := clamp(py, lo, hi)
	dx := px - cx
	dy := py - sy
	return dx * dx + dy * dy <= rad * rad
}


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

checker_at :: proc(x: i32, y: i32, ox: i32, oy: i32) -> canvas.Color {
	return CHECKER_LIGHT if ((x - ox) / CHECKER_CELL + (y - oy) / CHECKER_CELL) % 2 == 0 else CHECKER_DARK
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
		radp := paint_radius(g.bounds, th)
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
	paint_preview_pill(&cc, g, cur, s.original)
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
		radp := paint_radius(g.bounds, th)
		if radp > 0 {
			canvas.fill_rounded_rect(&cc, g.bounds, radp, wash)
		} else {
			canvas.fill_rect(&cc, g.bounds, wash)
		}
	}
	if g.show_alpha {
		arad := min(g.alpha.w, g.alpha.h) / 2
		canvas.stroke_rounded_rect(&cc, g.alpha, arad, 1, border_of(th))
	}
	paint_preview_border(&cc, g, th)
	outer_border(&cc, g.bounds, th)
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
			blend_cov(c, x, y, checker_at(x, y, g.alpha.x, g.alpha.y), cov)
			blend_cov(c, x, y, col, cov)
		}
	}
}

// paint_preview_pill paints the split preview pill: the
// current color on the left half, the original on the
// right half, both over a checkerboard masked to the
// fully rounded pill, so translucent colors read cleanly.
paint_preview_pill :: proc(c: ^canvas.Canvas, g: Geom, cur: canvas.Color, orig: canvas.Color) {
	combined := canvas.Rect{g.curr.x, g.curr.y, sat_add(g.curr.w, g.prev.w), g.curr.h}
	if combined.w <= 0 || combined.h <= 0 {
		return
	}
	rad := f32(min(combined.w, combined.h)) / 2
	bbox := canvas.Rect{sat_sub(combined.x, 1), sat_sub(combined.y, 1), sat_add(combined.w, 2), sat_add(combined.h, 2)}
	vis := visible_rect(c, bbox)
	if vis.w <= 0 || vis.h <= 0 {
		return
	}
	for y in vis.y ..< vis.y + vis.h {
		py := f32(y) + 0.5
		for x in vis.x ..< vis.x + vis.w {
			px := f32(x) + 0.5
			cov := rounded_cov(px, py, combined, rad)
			if cov <= 0 {
				continue
			}
			blend_cov(c, x, y, checker_at(x, y, combined.x, combined.y), cov)
			col := cur if x < g.prev.x else orig
			blend_cov(c, x, y, col, cov)
		}
	}
}

// paint_rounded_checker fills r with the checkerboard
// masked to its rounded corners (radius rad).
paint_rounded_checker :: proc(c: ^canvas.Canvas, r: canvas.Rect, rad: i32) {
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
				blend_cov(c, x, y, checker_at(x, y, r.x, r.y), cov)
			}
		}
	}
}

paint_presets_row :: proc(c: ^canvas.Canvas, g: Geom, cfg: Config, th: theme.Theme, cur: canvas.Color, hover: int) {
	n := clamp(g.preset_n, 0, MAX_PRESETS)
	for i in 0 ..< n {
		r := g.presets[i]
		if r.w <= 0 || r.h <= 0 {
			continue
		}
		col := preset_color_at(cfg, i)
		paint_rounded_checker(c, r, 4)
		canvas.fill_rounded_rect(c, r, 4, col)
		edge := border_of(th)
		if col == cur || i == hover {
			edge = accent_of(th)
		}
		canvas.stroke_rounded_rect(c, r, 4, 1, edge)
	}
}

// paint_thumb draws a minimalist circular indicator: the
// fill disc inside a crisp white ring inside a subtle dark
// outline ring (antialiased canvas circles throughout).
paint_thumb :: proc(c: ^canvas.Canvas, cx: f32, cy: f32, radius: f32, fill: canvas.Color) {
	if radius <= 0 {
		return
	}
	canvas.fill_circle(c, cx, cy, radius + 2, DARK_OUTLINE)
	canvas.fill_circle(c, cx, cy, radius + 1, RETICLE_WHITE)
	canvas.fill_circle(c, cx, cy, radius, fill)
}

// paint_hue_thumb centers the thumb on the ring mid-radius
// at the current hue, filled with the pure hue color.
paint_hue_thumb :: proc(c: ^canvas.Canvas, g: Geom, hsva: HSVA) {
	thick := g.r_outer - g.r_inner
	if thick <= 0 || g.r_outer <= 0 {
		return
	}
	rad := clamp(thick / 2 - 1, 2, 8)
	mid := (g.r_outer + g.r_inner) / 2
	th := hsva.h * DEG2RAD
	cx := g.cx + mid * math.cos(th)
	cy := g.cy + mid * math.sin(th)
	fill := hsva_to_color(HSVA{h = hsva.h, s = 1, v = 1, a = 1})
	paint_thumb(c, cx, cy, rad, fill)
}

// paint_sv_reticle centers the reticle on the current SV
// point inside the triangle, filled with the current
// opaque color so it reads over white, black and hues.
paint_sv_reticle :: proc(c: ^canvas.Canvas, g: Geom, hsva: HSVA) {
	if g.r_tri <= 0 {
		return
	}
	p := tri_sv_to_point(g, hsva.h, hsva.s, hsva.v)
	rad := f32(5)
	if g.r_tri < 24 {
		rad = 3
	}
	fill := hsva_to_color(HSVA{h = hsva.h, s = hsva.s, v = hsva.v, a = 1})
	paint_thumb(c, p[0], p[1], rad, fill)
}

// paint_alpha_knob centers the knob on the Alpha pill at
// (1 - a) * height, filled with the current color.
paint_alpha_knob :: proc(c: ^canvas.Canvas, g: Geom, hsva: HSVA, cur: canvas.Color) {
	if g.alpha.w <= 0 || g.alpha.h <= 0 {
		return
	}
	cx := f32(g.alpha.x) + f32(g.alpha.w) / 2
	cy := f32(g.alpha.y) + (1 - clamp01(hsva.a)) * f32(g.alpha.h)
	paint_thumb(c, cx, cy, 5, cur)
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

// paint_preview_border strokes the preview pill outline and
// the divider between the current and previous halves.
paint_preview_border :: proc(c: ^canvas.Canvas, g: Geom, th: theme.Theme) {
	combined := canvas.Rect{g.curr.x, g.curr.y, sat_add(g.curr.w, g.prev.w), g.curr.h}
	if combined.w <= 0 || combined.h <= 0 {
		return
	}
	rad := min(combined.w, combined.h) / 2
	border := border_of(th)
	canvas.stroke_rounded_rect(c, combined, rad, 1, border)
	if g.prev.w > 0 && g.prev.h > 4 {
		canvas.fill_rect(c, canvas.Rect{g.prev.x, sat_add(combined.y, 2), 1, combined.h - 4}, border)
	}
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

