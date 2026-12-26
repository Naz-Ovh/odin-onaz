// Per-pixel legacy helpers for scaled blits: validation, sampling axes
// and the non-default/overlapping fallback paths.
package canvas

// blit_scaled_impl_per_pixel is the legacy per-pixel worker used for
// non-default compositing states and overlapping buffers.
@(private)
blit_scaled_impl_per_pixel :: #force_no_inline proc(c: ^Canvas, dst: Rect, corners: Corner_Radii, rounded: bool, src_pixels: []u32, src_stride: i32, source: Rect, bounds: Rect, mode: Sample_Mode, fast: bool) {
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
blit_scaled_sample :: #force_inline proc(src_pixels: []u32, src_stride: i32, source: Rect, dst: Rect, lx, ly: i32, mode: Sample_Mode) -> u32 {
	if mode == .Nearest {
		return blit_scaled_nearest(src_pixels, src_stride, source, dst, lx, ly)
	}
	return blit_scaled_bilinear(src_pixels, src_stride, source, dst, lx, ly)
}

// blit_scaled_nearest picks the source pixel containing the dst
// pixel centre's source point; 2x upscale replicates each source
// pixel into a 2x2 block.
@(private)
blit_scaled_nearest :: #force_inline proc(src_pixels: []u32, src_stride: i32, source: Rect, dst: Rect, lx, ly: i32) -> u32 {
	sx := source.x + i32(i64(lx) * i64(source.w) / i64(dst.w))
	sy := source.y + i32(i64(ly) * i64(source.h) / i64(dst.h))
	return src_pixels[int(sy) * int(src_stride) + int(sx)]
}

// blit_scaled_axis maps one destination index to the two neighbouring
// source indices around the centre-aligned source point, clamped to
// the edge. At 1:1 the fraction is 0 and the source pixel is exact.
@(private)
blit_scaled_axis :: #force_inline proc(pos, source_len, dst_len: i32) -> (lo, hi: i32, frac: f32) {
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
blit_scaled_bilinear :: #force_inline proc(src_pixels: []u32, src_stride: i32, source: Rect, dst: Rect, lx, ly: i32) -> u32 {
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
blit_scaled_coverage :: #force_inline proc(lx, ly: i32, dst: Rect, corners: Corner_Radii) -> u32 {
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
