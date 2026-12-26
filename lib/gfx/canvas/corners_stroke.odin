// Rounded-rectangle stroke borders and signed-distance helpers for
// onaz:gfx/canvas.
package canvas

import "core:math"
import "core:simd"

// corners_sd_quadrant is the signed distance to a per-corner rounded
// rectangle: the usual rounded-box distance with the radius of the
// quadrant the point lies in. It is exact when every radius fits
// within both half-sides, so no arc crosses a centre line.
@(private)
corners_sd_quadrant :: #force_inline proc(px, py: f32, r: Rect, radii: Corner_Radii) -> f32 {
	hx, hy := f32(r.w) / 2, f32(r.h) / 2
	cx, cy := f32(r.x) + hx, f32(r.y) + hy
	rad: i32
	if px < cx {
		rad = radii.tl
		if py >= cy {
			rad = radii.bl
		}
	} else if py < cy {
		rad = radii.tr
	} else {
		rad = radii.br
	}
	radf := f32(rad)
	qx := abs(px - cx) - (hx - radf)
	qy := abs(py - cy) - (hy - radf)
	ox, oy := max(qx, 0), max(qy, 0)
	return math.sqrt(ox * ox + oy * oy) + min(max(qx, qy), 0) - radf
}

// corners_sd_exact is the signed distance to a per-corner rounded
// rectangle as the distance to its boundary (four edge segments and
// four quarter arcs), signed by an inside test. Used when a radius
// exceeds a half-side and arcs cross a centre line.
@(private)
corners_sd_exact :: proc(lx, ly: f32, r: Rect, radii: Corner_Radii) -> f32 {
	w, h := f32(r.w), f32(r.h)
	inside := lx >= 0 && lx <= w && ly >= 0 && ly <= h
	distance := segment_distance(lx, ly, {f32(radii.tl), 0}, {w - f32(radii.tr), 0})
	distance = min(distance, segment_distance(lx, ly, {w, f32(radii.tr)}, {w, h - f32(radii.br)}))
	distance = min(distance, segment_distance(lx, ly, {w - f32(radii.br), h}, {f32(radii.bl), h}))
	distance = min(distance, segment_distance(lx, ly, {0, h - f32(radii.bl)}, {0, f32(radii.tl)}))
	if radii.tl > 0 {
		dx, dy := lx - f32(radii.tl), ly - f32(radii.tl)
		centre := math.sqrt(dx * dx + dy * dy)
		if dx <= 0 && dy <= 0 {
			distance = min(distance, abs(centre - f32(radii.tl)))
		}
		if lx < f32(radii.tl) && ly < f32(radii.tl) && centre > f32(radii.tl) {
			inside = false
		}
	}
	if radii.tr > 0 {
		cx, cy := w - f32(radii.tr), f32(radii.tr)
		dx, dy := lx - cx, ly - cy
		centre := math.sqrt(dx * dx + dy * dy)
		if dx >= 0 && dy <= 0 {
			distance = min(distance, abs(centre - f32(radii.tr)))
		}
		if lx > cx && ly < cy && centre > f32(radii.tr) {
			inside = false
		}
	}
	if radii.br > 0 {
		cx, cy := w - f32(radii.br), h - f32(radii.br)
		dx, dy := lx - cx, ly - cy
		centre := math.sqrt(dx * dx + dy * dy)
		if dx >= 0 && dy >= 0 {
			distance = min(distance, abs(centre - f32(radii.br)))
		}
		if lx > cx && ly > cy && centre > f32(radii.br) {
			inside = false
		}
	}
	if radii.bl > 0 {
		cx, cy := f32(radii.bl), h - f32(radii.bl)
		dx, dy := lx - cx, ly - cy
		centre := math.sqrt(dx * dx + dy * dy)
		if dx <= 0 && dy >= 0 {
			distance = min(distance, abs(centre - f32(radii.bl)))
		}
		if lx < cx && ly > cy && centre > f32(radii.bl) {
			inside = false
		}
	}
	if inside {
		return -distance
	}
	return distance
}

// corners_sd returns the signed distance to a per-corner rounded
// rectangle at a global pixel-centre point.
@(private)
corners_sd :: #force_inline proc(px, py: f32, r: Rect, radii: Corner_Radii) -> f32 {
	if max(max(radii.tl, radii.tr), max(radii.br, radii.bl)) <= min(r.w, r.h) / 2 {
		return corners_sd_quadrant(px, py, r, radii)
	}
	return corners_sd_exact(px - f32(r.x), py - f32(r.y), r, radii)
}

// stroke_span_add adds a local half-open interval computed in
// i64 (radii and widths can sum past i32 extremes for huge
// rects) intersected with the visible row range.
@(private)
stroke_span_add :: proc(spans: ^Shape_Spans, lo, hi: i64, clip_lo, clip_hi: i32) {
	shape_spans_add(
		spans,
		i32(clamp(lo, i64(clip_lo), i64(clip_hi))),
		i32(clamp(hi, i64(clip_lo), i64(clip_hi))),
		clip_lo,
		clip_hi,
	)
}

// stroke_row_spans returns the candidate intervals for one row of
// a rounded-rect stroke: the four corner boxes (radius+width+1
// squares at the corners) and the four straight edge bands.
// A pixel outside this union has its closest boundary feature at
// distance width+0.5 or more (a straight segment gives the band
// of its own edge; a corner arc sits inside its corner square,
// so a pixel outside the expanded box is farther than
// width+0.5 from every arc point), hence coverage exactly 0.
// Every pixel with non-zero coverage lies in the union.
@(private)
stroke_row_spans :: proc(r: Rect, corners: Corner_Radii, width: i32, ly: i32, vx0, vx1: i32) -> (Shape_Spans, int) {
	spans: Shape_Spans
	w, h := i64(r.w), i64(r.h)
	wd := i64(width)
	row := i64(ly)
	tl_box := i64(corners.tl) + wd + 1
	tr_box := i64(corners.tr) + wd + 1
	br_box := i64(corners.br) + wd + 1
	bl_box := i64(corners.bl) + wd + 1
	if row < tl_box {
		stroke_span_add(&spans, 0, tl_box, vx0, vx1)
	}
	if row < tr_box {
		stroke_span_add(&spans, w - tr_box, w, vx0, vx1)
	}
	if row >= h - bl_box {
		stroke_span_add(&spans, 0, bl_box, vx0, vx1)
	}
	if row >= h - br_box {
		stroke_span_add(&spans, w - br_box, w, vx0, vx1)
	}
	if row < wd {
		stroke_span_add(&spans, i64(corners.tl), w - i64(corners.tr), vx0, vx1)
	}
	if row >= h - wd {
		stroke_span_add(&spans, i64(corners.bl), w - i64(corners.br), vx0, vx1)
	}
	if row >= i64(corners.tl) && row < h - i64(corners.bl) {
		stroke_span_add(&spans, 0, wd, vx0, vx1)
	}
	if row >= i64(corners.tr) && row < h - i64(corners.br) {
		stroke_span_add(&spans, w - wd, w, vx0, vx1)
	}
	return spans, shape_spans_sorted(&spans)
}

// stroke_fast_span paints a full-coverage straight border span through
// the shared span kernels.
@(private)
stroke_fast_span :: #force_inline proc(c: ^Canvas, x, y, w: i32, color: Color) {
	if w <= 0 {
		return
	}
	src := u32(color)
	row := c.pixels[int(y) * int(c.stride) + int(x):][:int(w)]
	if src >> 24 == 255 {
		span_fill_solid(row, src)
	} else {
		span_fill_over(row, src)
	}
}

// stroke_fast_corner blends one quadrant-path corner-square pixel
// with the legacy band coverage formula. The squared-distance guard
// skips sqrt outside the +/-1px band where coverage is provably 0.
@(private)
stroke_fast_corner :: #force_inline proc(c: ^Canvas, r: Rect, rad: i32, width, x, y: i32, color: Color) {
	hx, hy := f32(r.w) / 2, f32(r.h) / 2
	cx, cy := f32(r.x) + hx, f32(r.y) + hy
	radf := f32(rad)
	px, py := f32(x) + 0.5, f32(y) + 0.5
	qx := abs(px - cx) - (hx - radf)
	qy := abs(py - cy) - (hy - radf)
	d2 := qx * qx + qy * qy
	if rad <= 1024 {
		hi := radf + 1
		lo := radf - f32(width) - 1
		if d2 >= hi * hi || (lo > 0 && d2 <= lo * lo) {
			return
		}
	}
	sd := math.sqrt(d2) - radf
	coverage := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
	cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
	if cov > 0 {
		fast_cov_pixel(c, x, y, u32(color), cov)
	}
}

// stroke_rounded_rect_quadrant paints the default-state quadrant border
// using cached corner masks when in range and straight-edge span fills.
@(private)
stroke_rounded_rect_quadrant :: proc(c: ^Canvas, r, bounds: Rect, corners: Corner_Radii, width: i32, color: Color) {
	has_corners := corners.tl > 0 || corners.tr > 0 || corners.br > 0 || corners.bl > 0
	use_cache := has_corners && width >= 1 && width <= CORNER_CACHE_MAX_W &&
		i64(r.x) >= -(1 << 18) && i64(r.x) <= 1 << 18 &&
		i64(r.y) >= -(1 << 18) && i64(r.y) <= 1 << 18 &&
		r.w <= 1 << 18 && r.h <= 1 << 18 &&
		(corners.tl <= CORNER_CACHE_MAX_R ||
		 corners.tr <= CORNER_CACHE_MAX_R ||
		 corners.br <= CORNER_CACHE_MAX_R ||
		 corners.bl <= CORNER_CACHE_MAX_R)
	use_avx2 := false
	if use_cache {
		corner_cache_ensure()
		when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
			use_avx2 = span_cpu_has_avx2()
		}
	}
	vx0 := bounds.x - r.x
	vx1 := vx0 + bounds.w
	vy1 := bounds.y + bounds.h
	for y in bounds.y ..< vy1 {
		ly := y - r.y
		left_rad: i32
		left_ry: i32
		if ly < corners.tl {
			left_rad, left_ry = corners.tl, ly
		} else if ly >= r.h - corners.bl {
			left_rad, left_ry = corners.bl, r.h - 1 - ly
		}
		right_rad: i32
		right_ry: i32
		if ly < corners.tr {
			right_rad, right_ry = corners.tr, ly
		} else if ly >= r.h - corners.br {
			right_rad, right_ry = corners.br, r.h - 1 - ly
		}
		if left_rad > 0 {
			lo, hi := max(vx0, 0), min(vx1, left_rad)
			if use_cache && left_rad <= CORNER_CACHE_MAX_R {
				if lo < hi {
					mask_row := corner_border_row(left_rad, width, left_ry, false)
					dst := c.pixels[int(y) * int(c.stride) + int(r.x + lo):][:int(hi - lo)]
					span_blend_mask_avx(dst, mask_row[int(lo):int(hi)], color, use_avx2)
				}
			} else {
				for lx in lo ..< hi {
					stroke_fast_corner(c, r, left_rad, width, r.x + lx, y, color)
				}
			}
		}
		right_start := r.w - right_rad
		if right_rad > 0 {
			lo, hi := max(vx0, right_start), min(vx1, r.w)
			if use_cache && right_rad <= CORNER_CACHE_MAX_R {
				if lo < hi {
					mask_row := corner_border_row(right_rad, width, right_ry, true)
					dst := c.pixels[int(y) * int(c.stride) + int(r.x + lo):][:int(hi - lo)]
					span_blend_mask_avx(dst, mask_row[int(lo - right_start):int(hi - right_start)], color, use_avx2)
				}
			} else {
				for lx in lo ..< hi {
					stroke_fast_corner(c, r, right_rad, width, r.x + lx, y, color)
				}
			}
		}
		mid_lo, mid_hi := max(vx0, left_rad), min(vx1, right_start)
		if mid_lo >= mid_hi {
			continue
		}
		if ly < width || ly >= r.h - width {
			stroke_fast_span(c, r.x + mid_lo, y, mid_hi - mid_lo, color)
			continue
		}
		has_l := ly >= corners.tl && ly < r.h - corners.bl
		has_r := ly >= corners.tr && ly < r.h - corners.br
		l_lo, l_hi := mid_lo, min(mid_hi, width)
		r_lo, r_hi := max(mid_lo, r.w - width), mid_hi
		if has_l && has_r && l_lo < l_hi && r_lo < r_hi && r_lo <= l_hi {
			stroke_fast_span(c, r.x + min(l_lo, r_lo), y, max(l_hi, r_hi) - min(l_lo, r_lo), color)
		} else {
			if has_l && l_lo < l_hi {
				stroke_fast_span(c, r.x + l_lo, y, l_hi - l_lo, color)
			}
			if has_r && r_lo < r_hi {
				stroke_fast_span(c, r.x + r_lo, y, r_hi - r_lo, color)
			}
		}
	}
}

// stroke_rounded_rect_corners draws an antialiased border inside a
// rounded rectangle whose corners may each have a different radius.
// Coverage is the band between the outer boundary and its inward
// offset by width, matching stroke_rounded_rect. In the common
// quadrant case straight edges are full-coverage spans and only the
// radius-sized corner squares evaluate the SDF; other cases use the
// exact previous corner-box scan. Coverage is bit-identical. The
// compositing state is decided once, before the loops. Like the
// previous implementation this ignores the canvas transform (the
// SDF is in device space).
stroke_rounded_rect_corners :: proc(c: ^Canvas, r: Rect, radii: Corner_Radii, width: i32, color: Color) {
	if r.w <= 0 || r.h <= 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	corners := clamped_corners(r, radii)
	fast := canvas_compositing_is_default(c)
	maxr := max(max(corners.tl, corners.tr), max(corners.br, corners.bl))
	quadrant := maxr <= min(r.w, r.h) / 2 && width <= min(r.w, r.h)
	if fast && quadrant && corners == {} {
		src := u32(color)
		opaque := (src >> 24) == 255
		fill_edge :: #force_inline proc(c: ^Canvas, edge, bounds: Rect, src: u32, opaque: bool) {
			b := intersect(edge, bounds)
			if b.w <= 0 || b.h <= 0 {
				return
			}
			if opaque {
				span_fill_solid_rect(c.pixels, c.stride, b.x, b.y, b.w, b.h, src)
			} else {
				span_fill_over_rect(c.pixels, c.stride, b.x, b.y, b.w, b.h, src)
			}
		}
		if i64(width) * 2 >= i64(r.w) || i64(width) * 2 >= i64(r.h) {
			fill_edge(c, bounds, bounds, src, opaque)
			return
		}
		fill_edge(c, {r.x, r.y, r.w, width}, bounds, src, opaque)
		fill_edge(c, {r.x, r.y + r.h - width, r.w, width}, bounds, src, opaque)
		fill_edge(c, {r.x, r.y + width, width, r.h - 2 * width}, bounds, src, opaque)
		fill_edge(c, {r.x + r.w - width, r.y + width, width, r.h - 2 * width}, bounds, src, opaque)
		return
	}
	if fast && quadrant {
		stroke_rounded_rect_quadrant(c, r, bounds, corners, width, color)
		return
	}
	vx0 := bounds.x - r.x
	vx1 := vx0 + bounds.w
	for y in bounds.y ..< bounds.y + bounds.h {
		spans, count := stroke_row_spans(r, corners, width, y - r.y, vx0, vx1)
		for si in 0 ..< count {
			for lx in spans.items[si][0] ..< spans.items[si][1] {
				x := r.x + lx
				sd := corners_sd(f32(x) + 0.5, f32(y) + 0.5, r, corners)
				coverage := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
				cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
				shape_blend_cov(c, x, y, color, cov, fast)
			}
		}
	}
}
