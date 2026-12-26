// The Hue wheel, rotating SV triangle and Alpha pill shapes: their
// radii, the colour mapping inside the triangle and hit tests.
package color_picker

import "core:math"
import "onaz:gfx/canvas"

// unit_of is one logical px in device px at permille scale sc.
unit_of :: proc(sc: i32) -> f32 {
	return f32(sc) / 1000 if sc > 0 else 1
}

// wheel_radii derives the ring and triangle radii from the
// wheel side: outer inset 1px for antialiasing, ring
// thickness about 15% of the outer radius (at least 10px
// when there is room, at most 40%), and the SV triangle
// inset from the inner rim by a small breathing gap.
wheel_radii :: proc(side: i32, sc: i32 = 1000) -> (outer, inner, tri: f32) {
	if side <= 0 {
		return
	}
	u := unit_of(sc)
	outer = f32(side) / 2 - u
	if outer < 0 {
		outer = 0
	}
	thick := outer * 0.15
	if outer >= 34 * u {
		thick = max(thick, 10 * u)
	}
	thick = min(thick, outer * 0.4)
	inner = outer - thick
	if inner < 0 {
		inner = 0
	}
	gap := clamp(outer * 0.06, u, 5 * u)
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
	u := unit_of(g.scale)
	return d >= g.r_inner - u && d <= g.r_outer + u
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
