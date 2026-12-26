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
import "core:simd"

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
	if radii.tl == radii.tr && radii.tl == radii.br && radii.tl == radii.bl {
		// Equal radii only have to fit twice into the shorter side.
		return corners_all(clamp(radii.tl, 0, min(r.w, r.h) / 2))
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
// corner square, measured from that corner's circle centre. For small
// integer-aligned radii the squared distance alone decides the 0 and 255
// regions, skipping sqrt except on the one-pixel arc band.
@(private)
corner_coverage :: proc(lx, ly: i32, cx, cy: f32, rad: i32) -> u32 {
	dx, dy := f32(lx) + 0.5 - cx, f32(ly) + 0.5 - cy
	d2 := dx * dx + dy * dy
	if rad > 0 && rad <= 1024 && lx >= 0 && ly >= 0 && lx < 1 << 23 && ly < 1 << 23 &&
	   cx >= 0 && cy >= 0 && cx < 1 << 23 && cy < 1 << 23 {
		rf := f32(rad)
		lo := rf - 0.5
		hi := rf + 0.5
		if d2 <= lo * lo {
			return 255
		}
		if d2 >= hi * hi {
			return 0
		}
	}
	coverage := clamp(f32(rad) + 0.5 - math.sqrt(d2), 0, 1)
	return u32(coverage * 255 + 0.5)
}

// fill_span_default paints a fully covered row span in the
// default compositing state through the shared span kernels.
@(private)
fill_span_default :: #force_inline proc(c: ^Canvas, x, y, w: i32, color: Color) {
	if w <= 0 {
		return
	}
	src := u32(color)
	a := src >> 24
	if a == 0 {
		return
	}
	row := c.pixels[int(y) * int(c.stride) + int(x):][:int(w)]
	if a == 255 {
		span_fill_solid(row, src)
	} else {
		span_fill_over(row, src)
	}
}

// fast_cov_pixel composites one already-covered pixel in the default
// compositing state, avoiding the redundant scale at full coverage.
@(private)
fast_cov_pixel :: #force_inline proc(c: ^Canvas, x, y: i32, src: u32, cov: u32) {
	index := int(y) * int(c.stride) + int(x)
	if cov == 255 {
		c.pixels[index] = over(c.pixels[index], src)
	} else {
		c.pixels[index] = over(c.pixels[index], scale(src, cov))
	}
}

// fill_corner_span paints one row span lying in a single corner square.
@(private)
fill_corner_span :: #force_inline proc(c: ^Canvas, r: Rect, y, lo, hi: i32, cx, cy: f32, rad: i32, color: Color, fast: bool) {
	if lo >= hi {
		return
	}
	ly := y - r.y
	for lx in lo ..< hi {
		cov := corner_coverage(lx, ly, cx, cy, rad)
		if cov > 0 {
			if fast {
				fast_cov_pixel(c, r.x + lx, y, u32(color), cov)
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
				fast_cov_pixel(c, r.x + lx, y, u32(color), cov)
			} else {
				_ = composite_pixel(c, r.x + lx, y, u32(color), cov)
			}
		}
	}
}

// fill_corner_cached_or_span paints one corner row from the static mask
// cache when eligible, falling back to fill_corner_span otherwise.
@(private)
fill_corner_cached_or_span :: #force_inline proc(
	c: ^Canvas,
	r: Rect,
	y, lo, hi, rad, ry, origin: i32,
	cx, cy: f32,
	color: Color,
	right, fast, use_cache, use_avx2: bool,
) {
	if lo >= hi {
		return
	}
	if use_cache && rad > 0 && rad <= CORNER_CACHE_MAX_R {
		mask_row := corner_fill_row(rad, ry, right)
		dst := c.pixels[int(y) * int(c.stride) + int(r.x + lo):][:int(hi - lo)]
		span_blend_mask_avx(dst, mask_row[int(lo - origin):int(hi - origin)], color, use_avx2)
	} else {
		fill_corner_span(c, r, y, lo, hi, cx, cy, rad, color, fast)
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
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	corners := clamped_corners(r, radii)
	if corners == {} {
		fill_rect(c, r, color)
		return
	}
	fast := canvas_compositing_is_default(c)
	use_cache := fast && r.w <= 1 << 20 && r.h <= 1 << 20 &&
		((corners.tl > 0 && corners.tl <= CORNER_CACHE_MAX_R) ||
		 (corners.tr > 0 && corners.tr <= CORNER_CACHE_MAX_R) ||
		 (corners.br > 0 && corners.br <= CORNER_CACHE_MAX_R) ||
		 (corners.bl > 0 && corners.bl <= CORNER_CACHE_MAX_R))
	use_avx2 := false
	if use_cache {
		corner_cache_ensure()
		when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
			use_avx2 = span_cpu_has_avx2()
		}
	}
	x0 := bounds.x - r.x
	x_hi := x0 + bounds.w
	for y in bounds.y ..< bounds.y + bounds.h {
		ly := y - r.y
		left_rad: i32
		left_ry: i32
		left_cy: f32
		if ly < corners.tl {
			left_rad, left_ry, left_cy = corners.tl, ly, f32(corners.tl)
		} else if ly >= r.h - corners.bl {
			left_rad, left_ry, left_cy = corners.bl, r.h - 1 - ly, f32(r.h - corners.bl)
		}
		right_rad: i32
		right_ry: i32
		right_cy: f32
		if ly < corners.tr {
			right_rad, right_ry, right_cy = corners.tr, ly, f32(corners.tr)
		} else if ly >= r.h - corners.br {
			right_rad, right_ry, right_cy = corners.br, r.h - 1 - ly, f32(r.h - corners.br)
		}
		right_start := r.w - right_rad
		if left_rad <= right_start {
			fill_corner_cached_or_span(
				c, r, y, x0, min(left_rad, x_hi), left_rad, left_ry, 0,
				f32(left_rad), left_cy, color, false, fast, use_cache, use_avx2,
			)
			mid_lo := max(x0, left_rad)
			mid_hi := min(right_start, x_hi)
			if mid_lo < mid_hi {
				if fast {
					fill_span_default(c, r.x + mid_lo, y, mid_hi - mid_lo, color)
				} else {
					fill_rect(c, {r.x + mid_lo, y, mid_hi - mid_lo, 1}, color)
				}
			}
			fill_corner_cached_or_span(
				c, r, y, max(x0, right_start), x_hi, right_rad, right_ry, right_start,
				f32(r.w - right_rad), right_cy, color, true, fast, use_cache, use_avx2,
			)
		} else {
			fill_corner_span(c, r, y, x0, min(right_start, x_hi), f32(left_rad), left_cy, left_rad, color, fast)
			fill_corner_overlap_span(c, r, y, max(x0, right_start), min(left_rad, x_hi), f32(left_rad), left_cy, left_rad, f32(r.w - right_rad), right_cy, right_rad, color, fast)
			fill_corner_span(c, r, y, max(x0, left_rad), x_hi, f32(r.w - right_rad), right_cy, right_rad, color, fast)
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
