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

// shape_blend composites one covered pixel. In the default
// compositing state it is the legacy inline over() arithmetic;
// only non-default state takes composite_pixel.
@(private)
shape_blend :: proc(c: ^Canvas, x, y: i32, color: Color, coverage: f32) {
	cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
	if cov == 0 {
		return
	}
	if c != nil && canvas_compositing_is_default(c) {
		index := int(y) * int(c.stride) + int(x)
		c.pixels[index] = over(c.pixels[index], scale(u32(color), cov))
		return
	}
	_ = composite_pixel(c, x, y, u32(color), cov)
}

// stroke_line draws an antialiased capsule.
stroke_line :: proc(c: ^Canvas, x0, y0, x1, y1, width: f32, color: Color) {
	points := [2][2]f32{{x0, y0}, {x1, y1}}
	stroke_polyline(c, points[:], width, color)
}

// stroke_polyline draws the union of round-capped segments in one pass.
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
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			distance := segment_distance(f32(x) + 0.5, f32(y) + 0.5, points[0], points[1])
			for i in 1 ..< len(points) - 1 {
				distance = min(
					distance,
					segment_distance(f32(x) + 0.5, f32(y) + 0.5, points[i], points[i + 1]),
				)
			}
			if closed {
				distance = min(
					distance,
					segment_distance(
						f32(x) + 0.5,
						f32(y) + 0.5,
						points[len(points) - 1],
						points[0],
					),
				)
			}
			shape_blend(c, x, y, color, 0.5 - (distance - width / 2))
		}
	}
}

// stroke_circle draws an antialiased circular ring.
stroke_circle :: proc(c: ^Canvas, cx, cy, radius, width: f32, color: Color) {
	if radius < 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	pad := radius + width / 2 + 1
	bounds := shape_bounds(c, cx - pad, cy - pad, cx + pad, cy + pad)
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			dx, dy := f32(x) + 0.5 - cx, f32(y) + 0.5 - cy
			sd := abs(math.sqrt(dx * dx + dy * dy) - radius) - width / 2
			shape_blend(c, x, y, color, 0.5 - sd)
		}
	}
}

// fill_circle draws an antialiased filled circle. With a
// non-identity canvas transform the circle is an ellipse in device
// space and fills through the scanline rasterizer (64-gon, sagitta
// about 0.1% of the radius); the identity path is the exact SDF.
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
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			dx, dy := f32(x) + 0.5 - cx, f32(y) + 0.5 - cy
			shape_blend(c, x, y, color, 0.5 - (math.sqrt(dx * dx + dy * dy) - radius))
		}
	}
}

// fill_triangle draws an antialiased triangle of either winding.
// With a non-identity canvas transform it fills through the
// scanline rasterizer; identity keeps the exact SDF path.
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
	vertices := [3][2]f32{a, b, p}
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			px, py := f32(x) + 0.5, f32(y) + 0.5
			distance := segment_distance(px, py, a, b)
			inside := true
			for i in 0 ..< 3 {
				v, w := vertices[i], vertices[(i + 1) % 3]
				distance = min(distance, segment_distance(px, py, v, w))
				cross := (w[0] - v[0]) * (py - v[1]) - (w[1] - v[1]) * (px - v[0])
				if cross * area < 0 {
					inside = false
				}
			}
			if inside {
				distance = -distance
			}
			shape_blend(c, x, y, color, 0.5 - distance)
		}
	}
}

// stroke_rounded_rect draws an antialiased border inside a rounded rectangle.
stroke_rounded_rect :: proc(c: ^Canvas, r: Rect, radius, width: i32, color: Color) {
	stroke_rounded_rect_corners(c, r, corners_all(radius), width, color)
}
