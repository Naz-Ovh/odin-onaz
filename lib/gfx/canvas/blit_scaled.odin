// Scaled ARGB32 blitting: samples a source rectangle into a
// destination rectangle, optionally masked by per-corner radii.
// Zero allocation: all work is per-pixel arithmetic over the
// caller-owned source and canvas buffers.
package canvas

// Sample_Mode selects how a scaled blit interpolates the source.
// Bilinear is the default and is exact at 1:1; Nearest replicates
// source pixels.
Sample_Mode :: enum {
	Bilinear,
	Nearest,
}

// blit_scaled samples src_rect, clamped to the source bounds, into
// dst, clipped by the canvas clip and bounds. A pixel centre in dst
// maps to the matching centre-aligned point in the source, so a 1:1
// blit copies source pixels exactly. Degenerate destinations,
// sources and source rectangles are a safe no-op. Pixels are
// premultiplied ARGB and composite over the destination.
blit_scaled :: proc(c: ^Canvas, dst: Rect, src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode = .Bilinear) {
	blit_scaled_impl(c, dst, {}, false, src_pixels, src_w, src_h, src_stride, src_rect, mode)
}

// blit_scaled_rounded is blit_scaled modulated by the antialiased
// Corner_Radii mask of dst, with the same corner geometry as
// fill_rounded_rect_corners: clamped_corners picks the radii and
// corner_coverage gives each corner pixel its coverage.
blit_scaled_rounded :: proc(c: ^Canvas, dst: Rect, radii: Corner_Radii, src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode = .Bilinear) {
	blit_scaled_impl(c, dst, radii, true, src_pixels, src_w, src_h, src_stride, src_rect, mode)
}

// blit_scaled_impl is the shared worker. rounded selects the corner
// mask; radii are ignored otherwise.
@(private)
blit_scaled_impl :: proc(c: ^Canvas, dst: Rect, radii: Corner_Radii, rounded: bool, src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode) {
	if c == nil || c.width <= 0 || c.height <= 0 || c.stride < c.width {
		return
	}
	if i64(len(c.pixels)) < i64(c.stride) * i64(c.height) {
		return
	}
	source, ok := blit_scaled_source(dst, src_pixels, src_w, src_h, src_stride, src_rect)
	if !ok {
		return
	}
	corners: Corner_Radii
	if rounded {
		corners = clamped_corners(dst, radii)
	}
	bounds := intersect(intersect(dst, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
	for y in bounds.y ..< bounds.y + bounds.h {
		ly := y - dst.y
		if fast {
			row := c.pixels[int(y) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
			for &pixel, i in row {
				lx := bounds.x + i32(i) - dst.x
				sample := blit_scaled_sample(src_pixels, src_stride, source, dst, lx, ly, mode)
				if rounded {
					cov := blit_scaled_coverage(lx, ly, dst, corners)
					if cov == 0 {
						continue
					}
					if cov != 255 {
						sample = scale(sample, cov)
					}
				}
				a := sample >> 24
				if a == 255 {
					pixel = sample
				} else if a != 0 {
					pixel = over(pixel, sample)
				}
			}
		} else {
			for i in 0 ..< int(bounds.w) {
				lx := bounds.x + i32(i) - dst.x
				sample := blit_scaled_sample(src_pixels, src_stride, source, dst, lx, ly, mode)
				cov: u32 = 255
				if rounded {
					cov = blit_scaled_coverage(lx, ly, dst, corners)
					if cov == 0 {
						continue
					}
				}
				_ = composite_pixel(c, bounds.x + i32(i), y, sample, cov)
			}
		}
	}
}

// blit_scaled_source validates a scaled blit and returns src_rect
// clamped to [0, src_w) x [0, src_h). The length check uses i64
// products so huge strides cannot overflow into a passing check.
@(private)
blit_scaled_source :: proc(dst: Rect, src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect) -> (Rect, bool) {
	if dst.w <= 0 || dst.h <= 0 || src_w <= 0 || src_h <= 0 || src_stride < src_w || src_rect.w <= 0 || src_rect.h <= 0 {
		return {}, false
	}
	if i64(len(src_pixels)) < i64(src_stride) * i64(src_h) {
		return {}, false
	}
	source := intersect(src_rect, {0, 0, src_w, src_h})
	if source.w <= 0 || source.h <= 0 {
		return {}, false
	}
	return source, true
}

// blit_scaled_sample returns the premultiplied ARGB sample for one
// destination-local pixel (lx, ly), known to lie inside dst.
@(private)
blit_scaled_sample :: proc(src_pixels: []u32, src_stride: i32, source: Rect, dst: Rect, lx, ly: i32, mode: Sample_Mode) -> u32 {
	if mode == .Nearest {
		return blit_scaled_nearest(src_pixels, src_stride, source, dst, lx, ly)
	}
	return blit_scaled_bilinear(src_pixels, src_stride, source, dst, lx, ly)
}

// blit_scaled_nearest picks the source pixel containing the dst
// pixel centre's source point; 2x upscale replicates each source
// pixel into a 2x2 block.
@(private)
blit_scaled_nearest :: proc(src_pixels: []u32, src_stride: i32, source: Rect, dst: Rect, lx, ly: i32) -> u32 {
	sx := source.x + i32(i64(lx) * i64(source.w) / i64(dst.w))
	sy := source.y + i32(i64(ly) * i64(source.h) / i64(dst.h))
	return src_pixels[int(sy) * int(src_stride) + int(sx)]
}

// blit_scaled_axis maps one destination index to the two neighbouring
// source indices around the centre-aligned source point, clamped to
// the edge. At 1:1 the fraction is 0 and the source pixel is exact.
@(private)
blit_scaled_axis :: proc(pos, source_len, dst_len: i32) -> (lo, hi: i32, frac: f32) {
	point := (f32(pos) + 0.5) * f32(source_len) / f32(dst_len) - 0.5
	if point <= 0 {
		return 0, min(1, source_len - 1), 0
	}
	if point >= f32(source_len - 1) {
		return source_len - 1, source_len - 1, 0
	}
	lo = i32(point)
	hi = lo + 1
	frac = point - f32(lo)
	return lo, hi, frac
}

// blit_scaled_bilinear interpolates the four premultiplied channels
// between the neighbouring source pixels around the mapped point.
@(private)
blit_scaled_bilinear :: proc(src_pixels: []u32, src_stride: i32, source: Rect, dst: Rect, lx, ly: i32) -> u32 {
	x0, x1, fx := blit_scaled_axis(lx, source.w, dst.w)
	y0, y1, fy := blit_scaled_axis(ly, source.h, dst.h)
	x0 += source.x
	x1 += source.x
	y0 += source.y
	y1 += source.y
	stride := int(src_stride)
	p00 := src_pixels[int(y0) * stride + int(x0)]
	p10 := src_pixels[int(y0) * stride + int(x1)]
	p01 := src_pixels[int(y1) * stride + int(x0)]
	p11 := src_pixels[int(y1) * stride + int(x1)]
	result: u32
	for shift in ([4]u32{24, 16, 8, 0}) {
		v00 := f32((p00 >> shift) & 255)
		v10 := f32((p10 >> shift) & 255)
		v01 := f32((p01 >> shift) & 255)
		v11 := f32((p11 >> shift) & 255)
		top := v00 * (1 - fx) + v10 * fx
		bottom := v01 * (1 - fx) + v11 * fx
		value := top * (1 - fy) + bottom * fy
		result |= u32(value + 0.5) << shift
	}
	return result
}

// blit_scaled_coverage returns the 0..255 corner-mask coverage of
// dst-local pixel (lx, ly). Left and right radii are picked by row
// exactly as in fill_rounded_rect_corners; a pixel in two diagonal
// corner squares takes the smaller coverage.
@(private)
blit_scaled_coverage :: proc(lx, ly: i32, dst: Rect, corners: Corner_Radii) -> u32 {
	left_rad: i32
	left_cy: f32
	if ly < corners.tl {
		left_rad = corners.tl
		left_cy = f32(corners.tl)
	} else if ly >= dst.h - corners.bl {
		left_rad = corners.bl
		left_cy = f32(dst.h - corners.bl)
	}
	right_rad: i32
	right_cy: f32
	if ly < corners.tr {
		right_rad = corners.tr
		right_cy = f32(corners.tr)
	} else if ly >= dst.h - corners.br {
		right_rad = corners.br
		right_cy = f32(dst.h - corners.br)
	}
	coverage: u32 = 255
	if lx < left_rad {
		coverage = corner_coverage(lx, ly, f32(left_rad), left_cy, left_rad)
	}
	if lx >= dst.w - right_rad {
		right_cov := corner_coverage(lx, ly, f32(dst.w - right_rad), right_cy, right_rad)
		coverage = min(coverage, right_cov)
	}
	return coverage
}
