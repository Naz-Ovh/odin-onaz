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

// fill_span_default paints a fully covered row span in the
// default compositing state (the fill_rect fast-path arithmetic:
// direct assignment at alpha 255, over() below it).
@(private)
fill_span_default :: proc(c: ^Canvas, x, y, w: i32, color: Color) {
	src := u32(color)
	a := src >> 24
	if a == 0 {
		return
	}
	row := c.pixels[int(y) * int(c.stride) + int(x):][:int(w)]
	for &pixel in row {
		if a == 255 {
			pixel = src
		} else {
			pixel = over(pixel, src)
		}
	}
}

// fill_corner_span paints one row span lying in a single corner square.
@(private)
fill_corner_span :: proc(c: ^Canvas, r: Rect, y, lo, hi: i32, cx, cy: f32, rad: i32, color: Color, fast: bool) {
	if lo >= hi {
		return
	}
	ly := y - r.y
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
fill_corner_overlap_span :: proc(c: ^Canvas, r: Rect, y, lo, hi: i32, lcx, lcy: f32, lrad: i32, rcx, rcy: f32, rrad: i32, color: Color, fast: bool) {
	if lo >= hi {
		return
	}
	ly := y - r.y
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
	fast := canvas_compositing_is_default(c)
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
			fill_corner_span(c, r, y, x0, min(left_rad, x_hi), f32(left_rad), left_cy, left_rad, color, fast)
			mid_lo := max(x0, left_rad)
			mid_hi := min(right_start, x_hi)
			if mid_lo < mid_hi {
				if fast {
					fill_span_default(c, r.x + mid_lo, y, mid_hi - mid_lo, color)
				} else {
					fill_rect(c, {r.x + mid_lo, y, mid_hi - mid_lo, 1}, color)
				}
			}
			fill_corner_span(c, r, y, max(x0, right_start), x_hi, f32(r.w - right_rad), right_cy, right_rad, color, fast)
		} else {
			fill_corner_span(c, r, y, x0, min(right_start, x_hi), f32(left_rad), left_cy, left_rad, color, fast)
			fill_corner_overlap_span(c, r, y, max(x0, right_start), min(left_rad, x_hi), f32(left_rad), left_cy, left_rad, f32(r.w - right_rad), right_cy, right_rad, color, fast)
			fill_corner_span(c, r, y, max(x0, left_rad), x_hi, f32(r.w - right_rad), right_cy, right_rad, color, fast)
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

// stroke_rounded_rect_corners draws an antialiased border inside a
// rounded rectangle whose corners may each have a different radius.
// Coverage is the band between the outer boundary and its inward
// offset by width, matching stroke_rounded_rect. Only the edge
// bands and corner boxes of stroke_row_spans are visited (the
// interior and the 1px halo have zero coverage); visited pixels
// evaluate the same corners_sd as the previous full-rect scan, so
// coverage is bit-identical. The compositing state is decided
// once, before the loops. Like the previous implementation this
// ignores the canvas transform (the SDF is in device space).
stroke_rounded_rect_corners :: proc(c: ^Canvas, r: Rect, radii: Corner_Radii, width: i32, color: Color) {
	if r.w <= 0 || r.h <= 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	corners := clamped_corners(r, radii)
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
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
