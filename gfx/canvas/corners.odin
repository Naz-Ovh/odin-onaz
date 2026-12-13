// Per-corner rounded rectangles for onaz:gfx/canvas.
//
// Corner_Radii gives each corner its own radius; the zero value is a
// sharp rectangle. Radii are validated at draw time (see
// clamped_corners): negatives become 0 and oversized radii are scaled
// down proportionally per edge (the CSS border-radius rule), so
// adjacent corners never overlap. fill_rounded_rect and
// stroke_rounded_rect delegate here with corners_all, which keeps one
// implementation as the source of truth.
package canvas

import "core:math"

// Corner_Radii holds an independent radius for each corner.
Corner_Radii :: struct {
	tl, tr, br, bl: i32,
}

// corners_all returns the same radius for every corner.
corners_all :: proc(r: i32) -> Corner_Radii {
	return {r, r, r, r}
}

// corners_left returns a radius for the left corners only.
corners_left :: proc(r: i32) -> Corner_Radii {
	return {r, 0, 0, r}
}

// corners_right returns a radius for the right corners only.
corners_right :: proc(r: i32) -> Corner_Radii {
	return {0, r, r, 0}
}

// corners_top returns a radius for the top corners only.
corners_top :: proc(r: i32) -> Corner_Radii {
	return {r, r, 0, 0}
}

// corners_bottom returns a radius for the bottom corners only.
corners_bottom :: proc(r: i32) -> Corner_Radii {
	return {0, 0, r, r}
}

// clamped_corners clamps negative radii to 0 and scales oversized radii
// down proportionally so each pair of adjacent radii fits its edge: the
// scale factor is the smallest edge-length-to-radius-sum ratio below 1,
// applied to every corner (CSS border-radius). Each radius is first
// clamped to the longer side, which keeps every i64 product below in
// range even for radii such as 9999 or the i32 maximum.
@(private)
clamped_corners :: proc(r: Rect, radii: Corner_Radii) -> Corner_Radii {
	if r.w <= 0 || r.h <= 0 {
		return {}
	}
	limit := max(i64(r.w), i64(r.h))
	tl := min(max(i64(radii.tl), 0), limit)
	tr := min(max(i64(radii.tr), 0), limit)
	br := min(max(i64(radii.br), 0), limit)
	bl := min(max(i64(radii.bl), 0), limit)
	num: i64 = 1
	den: i64 = 1
	edges := [4][2]i64{
		{i64(r.w), tl + tr},
		{i64(r.h), tr + br},
		{i64(r.w), bl + br},
		{i64(r.h), tl + bl},
	}
	for edge in edges {
		if edge[1] > edge[0] && edge[0] * den < num * edge[1] {
			num = edge[0]
			den = edge[1]
		}
	}
	return {i32(tl * num / den), i32(tr * num / den), i32(br * num / den), i32(bl * num / den)}
}

// corner_coverage returns 0..255 antialiased coverage for one pixel of a
// corner square, measured from that corner's circle centre.
@(private)
corner_coverage :: proc(lx, ly: i32, cx, cy: f32, rad: i32) -> u32 {
	dx, dy := f32(lx) + 0.5 - cx, f32(ly) + 0.5 - cy
	coverage := clamp(f32(rad) + 0.5 - math.sqrt(dx * dx + dy * dy), 0, 1)
	return u32(coverage * 255 + 0.5)
}

// fill_corner_span paints one row span lying in a single corner square.
@(private)
fill_corner_span :: proc(c: ^Canvas, r: Rect, y, lo, hi: i32, cx, cy: f32, rad: i32, color: Color) {
	if lo >= hi {
		return
	}
	ly := y - r.y
	fast := canvas_compositing_is_default(c)
	for lx in lo ..< hi {
		cov := corner_coverage(lx, ly, cx, cy, rad)
		if cov > 0 {
			if fast {
				index := int(y) * int(c.stride) + int(r.x + lx)
				c.pixels[index] = over(c.pixels[index], scale(u32(color), cov))
			} else {
				_ = composite_pixel(c, r.x + lx, y, u32(color), cov)
			}
		}
	}
}

// fill_corner_overlap_span paints a row span lying in two diagonal
// corner squares; the smaller coverage wins, so no pixel is outside
// either corner's disc.
@(private)
fill_corner_overlap_span :: proc(c: ^Canvas, r: Rect, y, lo, hi: i32, lcx, lcy: f32, lrad: i32, rcx, rcy: f32, rrad: i32, color: Color) {
	if lo >= hi {
		return
	}
	ly := y - r.y
	fast := canvas_compositing_is_default(c)
	for lx in lo ..< hi {
		cov := corner_coverage(lx, ly, lcx, lcy, lrad)
		cov = min(cov, corner_coverage(lx, ly, rcx, rcy, rrad))
		if cov > 0 {
			if fast {
				index := int(y) * int(c.stride) + int(r.x + lx)
				c.pixels[index] = over(c.pixels[index], scale(u32(color), cov))
			} else {
				_ = composite_pixel(c, r.x + lx, y, u32(color), cov)
			}
		}
	}
}

// fill_rounded_rect_corners composites a rectangle whose corners may
// each have a different radius. Pixels outside every corner square are
// filled in one pass per row span; pixels inside a corner square (two,
// for overlapping diagonal radii) use that corner circle's coverage.
fill_rounded_rect_corners :: proc(c: ^Canvas, r: Rect, radii: Corner_Radii, color: Color) {
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	// Non-identity transform: the rounded rect becomes a general
	// outline (arcs turn into ellipses), filled by the rasterizer.
	// The identity path below keeps the exact per-pixel results.
	if c != nil && !transform_is_identity(canvas_current_transform(c)) {
		corners_t := clamped_corners(r, radii)
		pts, count := rounded_rect_outline(r, corners_t)
		if count < 2 {
			return
		}
		fill_path_rule(c, []Path_Subpath{{points = pts[:count], closed = true}}, color, .Nonzero)
		return
	}
	corners := clamped_corners(r, radii)
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	x0 := bounds.x - r.x
	x_hi := x0 + bounds.w
	for y in bounds.y ..< bounds.y + bounds.h {
		ly := y - r.y
		left_rad: i32
		left_cy: f32
		if ly < corners.tl {
			left_rad = corners.tl
			left_cy = f32(corners.tl)
		} else if ly >= r.h - corners.bl {
			left_rad = corners.bl
			left_cy = f32(r.h - corners.bl)
		}
		right_rad: i32
		right_cy: f32
		if ly < corners.tr {
			right_rad = corners.tr
			right_cy = f32(corners.tr)
		} else if ly >= r.h - corners.br {
			right_rad = corners.br
			right_cy = f32(r.h - corners.br)
		}
		right_start := r.w - right_rad
		if left_rad <= right_start {
			fill_corner_span(c, r, y, x0, min(left_rad, x_hi), f32(left_rad), left_cy, left_rad, color)
			mid_lo := max(x0, left_rad)
			mid_hi := min(right_start, x_hi)
			if mid_lo < mid_hi {
				fill_rect(c, {r.x + mid_lo, y, mid_hi - mid_lo, 1}, color)
			}
			fill_corner_span(c, r, y, max(x0, right_start), x_hi, f32(r.w - right_rad), right_cy, right_rad, color)
		} else {
			fill_corner_span(c, r, y, x0, min(right_start, x_hi), f32(left_rad), left_cy, left_rad, color)
			fill_corner_overlap_span(c, r, y, max(x0, right_start), min(left_rad, x_hi), f32(left_rad), left_cy, left_rad, f32(r.w - right_rad), right_cy, right_rad, color)
			fill_corner_span(c, r, y, max(x0, left_rad), x_hi, f32(r.w - right_rad), right_cy, right_rad, color)
		}
	}
}

// corners_sd_quadrant is the signed distance to a per-corner rounded
// rectangle: the usual rounded-box distance with the radius of the
// quadrant the point lies in. It is exact when every radius fits
// within both half-sides, so no arc crosses a centre line.
@(private)
corners_sd_quadrant :: proc(px, py: f32, r: Rect, radii: Corner_Radii) -> f32 {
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
corners_sd :: proc(px, py: f32, r: Rect, radii: Corner_Radii) -> f32 {
	if max(max(radii.tl, radii.tr), max(radii.br, radii.bl)) <= min(r.w, r.h) / 2 {
		return corners_sd_quadrant(px, py, r, radii)
	}
	return corners_sd_exact(px - f32(r.x), py - f32(r.y), r, radii)
}

// stroke_rounded_rect_corners draws an antialiased border inside a
// rounded rectangle whose corners may each have a different radius.
// Coverage is the band between the outer boundary and its inward
// offset by width, matching stroke_rounded_rect.
stroke_rounded_rect_corners :: proc(c: ^Canvas, r: Rect, radii: Corner_Radii, width: i32, color: Color) {
	if r.w <= 0 || r.h <= 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	corners := clamped_corners(r, radii)
	bounds := shape_bounds(
		c,
		f32(r.x) - 1,
		f32(r.y) - 1,
		f32(r.x) + f32(r.w) + 1,
		f32(r.y) + f32(r.h) + 1,
	)
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			sd := corners_sd(f32(x) + 0.5, f32(y) + 0.5, r, corners)
			coverage := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
			shape_blend(c, x, y, color, coverage)
		}
	}
}

// rounded_rect_outline builds the user-space outline of a rounded
// rect (lines plus 8-step corner arcs) into a fixed buffer: at most
// 4 edges + 4 corners x 8 steps + slack = 40 points. Radii must
// already be clamped by clamped_corners.
@(private)
rounded_rect_outline :: proc(r: Rect, radii: Corner_Radii) -> ([40][2]f32, int) {
	pts: [40][2]f32
	count: int
	x0, y0 := f32(r.x), f32(r.y)
	x1, y1 := f32(r.x) + f32(r.w), f32(r.y) + f32(r.h)
	add :: proc(pts: ^[40][2]f32, count: ^int, p: [2]f32) {
		if count^ < len(pts^) {
			pts[count^] = p
			count^ += 1
		}
	}
	arc :: proc(pts: ^[40][2]f32, count: ^int, center: [2]f32, rad: f32, a0, a1: f32) {
		if rad <= 0 {
			return
		}
		steps := 8
		for i in 1 ..= steps {
			angle := a0 + (a1 - a0) * f32(i) / f32(steps)
			p := center + rad * [2]f32{math.cos(angle), math.sin(angle)}
			add(pts, count, p)
		}
	}
	half_pi := f32(math.PI) / 2
	add(&pts, &count, {x0 + f32(radii.tl), y0})
	add(&pts, &count, {x1 - f32(radii.tr), y0})
	arc(&pts, &count, {x1 - f32(radii.tr), y0 + f32(radii.tr)}, f32(radii.tr), -half_pi, 0)
	add(&pts, &count, {x1, y1 - f32(radii.br)})
	arc(&pts, &count, {x1 - f32(radii.br), y1 - f32(radii.br)}, f32(radii.br), 0, half_pi)
	add(&pts, &count, {x0 + f32(radii.bl), y1})
	arc(&pts, &count, {x0 + f32(radii.bl), y1 - f32(radii.bl)}, f32(radii.bl), half_pi, f32(math.PI))
	add(&pts, &count, {x0, y0 + f32(radii.tl)})
	arc(&pts, &count, {x0 + f32(radii.tl), y0 + f32(radii.tl)}, f32(radii.tl), f32(math.PI), f32(math.PI) * 1.5)
	return pts, count
}
