// Adapted from opaste (clipboard-manager/src/render/shape.odin); see README.md.
package canvas

import "core:math"

// shape_bounds clips floating-point bounds to the canvas and its clip.
@(private)
shape_bounds :: proc(c: ^Canvas, x0, y0, x1, y1: f32) -> Rect {
	clip := intersect(c.clip, {0, 0, c.width, c.height})
	left := i32(clamp(math.floor(x0), f32(clip.x), f32(clip.x + clip.w)))
	top := i32(clamp(math.floor(y0), f32(clip.y), f32(clip.y + clip.h)))
	right := i32(clamp(math.ceil(x1), f32(clip.x), f32(clip.x + clip.w)))
	bottom := i32(clamp(math.ceil(y1), f32(clip.y), f32(clip.y + clip.h)))
	return {left, top, max(0, right - left), max(0, bottom - top)}
}

// segment_distance returns the distance from a point to a segment.
@(private)
segment_distance :: proc(x, y: f32, a, b: [2]f32) -> f32 {
	dx, dy := b[0] - a[0], b[1] - a[1]
	length2 := dx * dx + dy * dy
	t: f32
	if length2 > 0 {
		t = clamp(((x - a[0]) * dx + (y - a[1]) * dy) / length2, 0, 1)
	}
	dx = x - (a[0] + t * dx)
	dy = y - (a[1] + t * dy)
	return math.sqrt(dx * dx + dy * dy)
}

// shape_blend_cov composites one pixel with an already-rounded
// 0..255 coverage. Callers decide the compositing state once per
// shape (fast) and pass it in, so the check never runs per pixel.
// In the default state this is the legacy inline over() arithmetic;
// only non-default state takes composite_pixel.
@(private)
shape_blend_cov :: proc(c: ^Canvas, x, y: i32, color: Color, cov: u32, fast: bool) {
	if cov == 0 {
		return
	}
	if fast {
		index := int(y) * int(c.stride) + int(x)
		c.pixels[index] = over(c.pixels[index], scale(u32(color), cov))
		return
	}
	_ = composite_pixel(c, x, y, u32(color), cov)
}

// shape_blend composites one covered pixel, deciding the
// compositing state for this single pixel.
@(private)
shape_blend :: proc(c: ^Canvas, x, y: i32, color: Color, coverage: f32) {
	cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
	if cov == 0 {
		return
	}
	shape_blend_cov(c, x, y, color, cov, c != nil && canvas_compositing_is_default(c))
}

// Shape_Spans collects per-row candidate x intervals (device
// pixels, half-open) without allocating. At most 16 intervals are
// stored; beyond that the list falls back to the single hull
// interval covering every interval added, which is still a
// superset of the candidates.
@(private)
Shape_Spans :: struct {
	items:    [16][2]i32,
	count:    int,
	overflow: bool,
	hull_lo:  i32,
	hull_hi:  i32,
}

// shape_spans_add records one half-open interval intersected with
// [clip_lo, clip_hi).
@(private)
shape_spans_add :: proc(spans: ^Shape_Spans, lo_in, hi_in, clip_lo, clip_hi: i32) {
	lo := max(lo_in, clip_lo)
	hi := min(hi_in, clip_hi)
	if lo >= hi {
		return
	}
	if spans.count == 0 && !spans.overflow {
		spans.hull_lo, spans.hull_hi = lo, hi
	} else {
		spans.hull_lo = min(spans.hull_lo, lo)
		spans.hull_hi = max(spans.hull_hi, hi)
	}
	if spans.count < len(spans.items) {
		spans.items[spans.count] = {lo, hi}
		spans.count += 1
	} else {
		spans.overflow = true
	}
}

// shape_spans_sorted sorts the stored intervals by start and
// merges overlaps, returning the live count. On overflow it
// returns the single hull interval instead.
@(private)
shape_spans_sorted :: proc(spans: ^Shape_Spans) -> int {
	if spans.overflow {
		spans.items[0] = {spans.hull_lo, spans.hull_hi}
		return 1
	}
	for i in 1 ..< spans.count {
		item := spans.items[i]
		j := i
		for j > 0 && spans.items[j - 1][0] > item[0] {
			spans.items[j] = spans.items[j - 1]
			j -= 1
		}
		spans.items[j] = item
	}
	merged: int
	for i in 0 ..< spans.count {
		item := spans.items[i]
		if merged > 0 && item[0] <= spans.items[merged - 1][1] {
			spans.items[merged - 1][1] = max(spans.items[merged - 1][1], item[1])
		} else {
			spans.items[merged] = item
			merged += 1
		}
	}
	return merged
}

// shape_pixel_span converts a pixel-centre interval [clo, chi]
// into a half-open pixel range widened by a pixel each side, so
// rounding in the centre-interval math can never drop a pixel
// the exact per-pixel test would cover.
@(private)
shape_pixel_span :: proc(clo, chi: f32, lo, hi: ^i32) {
	lo^ = i32(math.floor(clo - 0.5)) - 1
	hi^ = i32(math.ceil(chi - 0.5)) + 2
}

// capsule_row_span returns the hull of the horizontal slice at
// height py of the capsule (segment a-b swept by a disc of
// radius rad) as a centre-coordinate interval. The capsule is
// the union of the two endpoint discs and the strip rectangle
// around the segment; the hull of their slices is the slice
// (the capsule is convex), widened later by shape_pixel_span.
@(private)
capsule_row_span :: proc(py: f32, a, b: [2]f32, rad: f32, clo, chi: ^f32) -> bool {
	if py < min(a[1], b[1]) - rad || py > max(a[1], b[1]) + rad {
		return false
	}
	found := false
	lo, hi: f32
	for e in ([2][2]f32{a, b}) {
		dy := py - e[1]
		if abs(dy) <= rad {
			dx := math.sqrt(max(0, rad * rad - dy * dy))
			if !found {
				lo, hi, found = e[0] - dx, e[0] + dx, true
			} else {
				lo = min(lo, e[0] - dx)
				hi = max(hi, e[0] + dx)
			}
		}
	}
	seg_dx, seg_dy := b[0] - a[0], b[1] - a[1]
	len2 := seg_dx * seg_dx + seg_dy * seg_dy
	if len2 > 0 {
		length := math.sqrt(len2)
		nx, ny := -seg_dy / length * rad, seg_dx / length * rad
		corners := [4][2]f32{{a[0] + nx, a[1] + ny}, {b[0] + nx, b[1] + ny}, {b[0] - nx, b[1] - ny}, {a[0] - nx, a[1] - ny}}
		for i in 0 ..< 4 {
			p, q := corners[i], corners[(i + 1) % 4]
			if py < min(p[1], q[1]) || py > max(p[1], q[1]) {
				continue
			}
			if p[1] == q[1] {
				if !found {
					lo, hi, found = min(p[0], q[0]), max(p[0], q[0]), true
				} else {
					lo = min(lo, min(p[0], q[0]))
					hi = max(hi, max(p[0], q[0]))
				}
			} else {
				x := p[0] + (py - p[1]) / (q[1] - p[1]) * (q[0] - p[0])
				if !found {
					lo, hi, found = x, x, true
				} else {
					lo = min(lo, x)
					hi = max(hi, x)
				}
			}
		}
	}
	if !found {
		return false
	}
	clo^, chi^ = lo, hi
	return true
}

// stroke_line draws an antialiased capsule.
stroke_line :: proc(c: ^Canvas, x0, y0, x1, y1, width: f32, color: Color) {
	points := [2][2]f32{{x0, y0}, {x1, y1}}
	stroke_polyline(c, points[:], width, color)
}

// stroke_polyline draws the union of round-capped segments in one
// pass. Only pixels within width/2+0.5 of a segment can have
// coverage, so each row visits just the capsule intervals of the
// segments crossing it (widened by a pixel for rounding safety)
// and evaluates the exact segment distance there.
stroke_polyline :: proc(c: ^Canvas, points: [][2]f32, width: f32, color: Color, closed := false) {
	if len(points) < 2 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	x0, y0, x1, y1 := points[0][0], points[0][1], points[0][0], points[0][1]
	for p in points[1:] {
		x0, y0 = min(x0, p[0]), min(y0, p[1])
		x1, y1 = max(x1, p[0]), max(y1, p[1])
	}
	pad := width / 2 + 1
	bounds := shape_bounds(c, x0 - pad, y0 - pad, x1 + pad, y1 + pad)
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
	rad := width / 2 + 0.5
	segments := len(points) - 1
	if closed {
		segments += 1
	}
	for y in bounds.y ..< bounds.y + bounds.h {
		py := f32(y) + 0.5
		spans: Shape_Spans
		for i in 0 ..< segments {
			a := points[i]
			b := points[(i + 1) % len(points)]
			clo, chi: f32
			if capsule_row_span(py, a, b, rad, &clo, &chi) {
				lo, hi: i32
				shape_pixel_span(clo, chi, &lo, &hi)
				shape_spans_add(&spans, lo, hi, bounds.x, bounds.x + bounds.w)
			}
		}
		count := shape_spans_sorted(&spans)
		for si in 0 ..< count {
			for x in spans.items[si][0] ..< spans.items[si][1] {
				px := f32(x) + 0.5
				distance := segment_distance(px, py, points[0], points[1])
				for i in 1 ..< len(points) - 1 {
					distance = min(
						distance,
						segment_distance(px, py, points[i], points[i + 1]),
					)
				}
				if closed {
					distance = min(
						distance,
						segment_distance(
							px,
							py,
							points[len(points) - 1],
							points[0],
						),
					)
				}
				cov := u32(clamp(0.5 - (distance - width / 2), 0, 1) * 255 + 0.5)
				shape_blend_cov(c, x, y, color, cov, fast)
			}
		}
	}
}

// stroke_circle draws an antialiased circular ring. Each row
// visits only the two arcs where |distance-radius| < width/2+0.5
// (widened by a pixel), evaluating the exact SDF there.
stroke_circle :: proc(c: ^Canvas, cx, cy, radius, width: f32, color: Color) {
	if radius < 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	pad := radius + width / 2 + 1
	bounds := shape_bounds(c, cx - pad, cy - pad, cx + pad, cy + pad)
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
	outer := radius + width / 2 + 0.5
	inner := radius - width / 2 - 0.5
	for y in bounds.y ..< bounds.y + bounds.h {
		dy := f32(y) + 0.5 - cy
		if dy * dy > outer * outer {
			continue
		}
		dx_outer := math.sqrt(outer * outer - dy * dy)
		spans: Shape_Spans
		if inner > 0 && dy * dy < inner * inner {
			dx_inner := math.sqrt(inner * inner - dy * dy)
			lo, hi: i32
			shape_pixel_span(cx - dx_outer, cx - dx_inner, &lo, &hi)
			shape_spans_add(&spans, lo, hi, bounds.x, bounds.x + bounds.w)
			shape_pixel_span(cx + dx_inner, cx + dx_outer, &lo, &hi)
			shape_spans_add(&spans, lo, hi, bounds.x, bounds.x + bounds.w)
		} else {
			lo, hi: i32
			shape_pixel_span(cx - dx_outer, cx + dx_outer, &lo, &hi)
			shape_spans_add(&spans, lo, hi, bounds.x, bounds.x + bounds.w)
		}
		count := shape_spans_sorted(&spans)
		for si in 0 ..< count {
			for x in spans.items[si][0] ..< spans.items[si][1] {
				dx := f32(x) + 0.5 - cx
				sd := abs(math.sqrt(dx * dx + dy * dy) - radius) - width / 2
				cov := u32(clamp(0.5 - sd, 0, 1) * 255 + 0.5)
				shape_blend_cov(c, x, y, color, cov, fast)
			}
		}
	}
}

// fill_circle draws an antialiased filled circle. With a
// non-identity canvas transform the circle is an ellipse in device
// space and fills through the scanline rasterizer (64-gon, sagitta
// about 0.1% of the radius); the identity path visits one span per
// row: edge pixels evaluate the exact SDF, the deep interior (at
// least a pixel inside the full-coverage boundary) fills at
// coverage 255 without a sqrt.
fill_circle :: proc(c: ^Canvas, cx, cy, radius: f32, color: Color) {
	if radius <= 0 || u32(color) >> 24 == 0 {
		return
	}
	if c != nil && !transform_is_identity(canvas_current_transform(c)) {
		pts: [64][2]f32
		for i in 0 ..< len(pts) {
			angle := f32(math.TAU) * f32(i) / f32(len(pts))
			pts[i] = {cx + radius * math.cos(angle), cy + radius * math.sin(angle)}
		}
		fill_path_rule(c, []Path_Subpath{{points = pts[:], closed = true}}, color, .Nonzero)
		return
	}
	pad := radius + 1
	bounds := shape_bounds(c, cx - pad, cy - pad, cx + pad, cy + pad)
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
	outer := radius + 0.5
	full := radius - 0.5
	for y in bounds.y ..< bounds.y + bounds.h {
		dy := f32(y) + 0.5 - cy
		if dy * dy > outer * outer {
			continue
		}
		dx_outer := math.sqrt(outer * outer - dy * dy)
		lo, hi: i32
		shape_pixel_span(cx - dx_outer, cx + dx_outer, &lo, &hi)
		lo = max(lo, bounds.x)
		hi = min(hi, bounds.x + bounds.w)
		if lo >= hi {
			continue
		}
		full_lo, full_hi := lo, lo
		if full >= 0 && dy * dy <= full * full {
			dx_full := math.sqrt(full * full - dy * dy)
			full_lo = max(lo, i32(math.ceil(cx - dx_full - 0.5)) + 1)
			full_hi = min(hi, i32(math.floor(cx + dx_full - 0.5)) + 1)
			if full_lo > full_hi {
				full_lo, full_hi = lo, lo
			}
		}
		for x in lo ..< full_lo {
			dx := f32(x) + 0.5 - cx
			cov := u32(clamp(0.5 - (math.sqrt(dx * dx + dy * dy) - radius), 0, 1) * 255 + 0.5)
			shape_blend_cov(c, x, y, color, cov, fast)
		}
		for x in full_lo ..< full_hi {
			shape_blend_cov(c, x, y, color, 255, fast)
		}
		for x in full_hi ..< hi {
			dx := f32(x) + 0.5 - cx
			cov := u32(clamp(0.5 - (math.sqrt(dx * dx + dy * dy) - radius), 0, 1) * 255 + 0.5)
			shape_blend_cov(c, x, y, color, cov, fast)
		}
	}
}

// fill_triangle draws an antialiased triangle of either winding.
// With a non-identity canvas transform it fills through the
// scanline rasterizer; identity keeps the exact SDF path but only
// visits each row's triangle slice widened by a pixel plus the
// three edge capsules (radius 0.5, widened). Deep interior pixels
// (line distance over 1 from every edge, so segment distance over
// 0.5 and coverage clamped to 1) fill at 255 without a sqrt.
fill_triangle :: proc(c: ^Canvas, a, b, p: [2]f32, color: Color) {
	if u32(color) >> 24 == 0 {
		return
	}
	if c != nil && !transform_is_identity(canvas_current_transform(c)) {
		pts := [3][2]f32{a, b, p}
		fill_path_rule(c, []Path_Subpath{{points = pts[:], closed = true}}, color, .Nonzero)
		return
	}
	area := (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
	if area == 0 {
		return
	}
	bounds := shape_bounds(
		c,
		min(a[0], b[0], p[0]) - 1,
		min(a[1], b[1], p[1]) - 1,
		max(a[0], b[0], p[0]) + 1,
		max(a[1], b[1], p[1]) + 1,
	)
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
	vertices := [3][2]f32{a, b, p}
	edge_len: [3]f32
	for i in 0 ..< 3 {
		v, w := vertices[i], vertices[(i + 1) % 3]
		edge_len[i] = math.sqrt((w[0] - v[0]) * (w[0] - v[0]) + (w[1] - v[1]) * (w[1] - v[1]))
	}
	for y in bounds.y ..< bounds.y + bounds.h {
		py := f32(y) + 0.5
		spans: Shape_Spans
		slice_lo, slice_hi: f32
		sliced := false
		for i in 0 ..< 3 {
			v, w := vertices[i], vertices[(i + 1) % 3]
			if py >= min(v[1], w[1]) && py <= max(v[1], w[1]) {
				if v[1] == w[1] {
					if !sliced {
						slice_lo, slice_hi, sliced = min(v[0], w[0]), max(v[0], w[0]), true
					} else {
						slice_lo = min(slice_lo, min(v[0], w[0]))
						slice_hi = max(slice_hi, max(v[0], w[0]))
					}
				} else {
					x := v[0] + (py - v[1]) / (w[1] - v[1]) * (w[0] - v[0])
					if !sliced {
						slice_lo, slice_hi, sliced = x, x, true
					} else {
						slice_lo = min(slice_lo, x)
						slice_hi = max(slice_hi, x)
					}
				}
			}
			clo, chi: f32
			if capsule_row_span(py, v, w, 0.5, &clo, &chi) {
				lo, hi: i32
				shape_pixel_span(clo, chi, &lo, &hi)
				shape_spans_add(&spans, lo, hi, bounds.x, bounds.x + bounds.w)
			}
		}
		if sliced {
			lo, hi: i32
			shape_pixel_span(slice_lo, slice_hi, &lo, &hi)
			shape_spans_add(&spans, lo, hi, bounds.x, bounds.x + bounds.w)
		}
		count := shape_spans_sorted(&spans)
		for si in 0 ..< count {
			for x in spans.items[si][0] ..< spans.items[si][1] {
				px := f32(x) + 0.5
				inside := true
				min_line: f32 = 1e30
				for i in 0 ..< 3 {
					v, w := vertices[i], vertices[(i + 1) % 3]
					cross := (w[0] - v[0]) * (py - v[1]) - (w[1] - v[1]) * (px - v[0])
					if cross * area < 0 {
						inside = false
					}
					min_line = min(min_line, abs(cross) / edge_len[i])
				}
				if inside && min_line > 1 {
					shape_blend_cov(c, x, y, color, 255, fast)
					continue
				}
				distance := segment_distance(px, py, a, b)
				for i in 0 ..< 3 {
					v, w := vertices[i], vertices[(i + 1) % 3]
					distance = min(distance, segment_distance(px, py, v, w))
				}
				if inside {
					distance = -distance
				}
				cov := u32(clamp(0.5 - distance, 0, 1) * 255 + 0.5)
				shape_blend_cov(c, x, y, color, cov, fast)
			}
		}
	}
}

// stroke_rounded_rect draws an antialiased border inside a rounded rectangle.
stroke_rounded_rect :: proc(c: ^Canvas, r: Rect, radius, width: i32, color: Color) {
	stroke_rounded_rect_corners(c, r, corners_all(radius), width, color)
}