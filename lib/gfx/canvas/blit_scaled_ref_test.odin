// Scaled-blit reference comparisons against the legacy per-pixel loops.
#+build !js
#+private
package canvas

import "core:testing"

@(private)
blit_ref_axis :: proc(pos, source_len, dst_len: i32) -> (lo, hi: i32, frac: f32) {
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

@(private)
blit_ref_sample :: proc(src_pixels: []u32, src_stride: i32, source, dst: Rect, lx, ly: i32, mode: Sample_Mode) -> u32 {
	if mode == .Nearest {
		sx := source.x + i32(i64(lx) * i64(source.w) / i64(dst.w))
		sy := source.y + i32(i64(ly) * i64(source.h) / i64(dst.h))
		return src_pixels[int(sy) * int(src_stride) + int(sx)]
	}
	x0, x1, fx := blit_ref_axis(lx, source.w, dst.w)
	y0, y1, fy := blit_ref_axis(ly, source.h, dst.h)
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

@(private)
blit_ref_coverage :: proc(lx, ly: i32, dst: Rect, corners: Corner_Radii) -> u32 {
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
		coverage = corners_ref_coverage(lx, ly, f32(left_rad), left_cy, left_rad)
	}
	if lx >= dst.w - right_rad {
		right_cov := corners_ref_coverage(lx, ly, f32(dst.w - right_rad), right_cy, right_rad)
		coverage = min(coverage, right_cov)
	}
	return coverage
}

@(private)
blit_ref_impl :: proc(c: ^Canvas, dst: Rect, radii: Corner_Radii, rounded: bool, src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode) {
	if c == nil || c.width <= 0 || c.height <= 0 || c.stride < c.width {
		return
	}
	if i64(len(c.pixels)) < i64(c.stride) * i64(c.height) {
		return
	}
	if dst.w <= 0 || dst.h <= 0 || src_w <= 0 || src_h <= 0 || src_stride < src_w || src_rect.w <= 0 || src_rect.h <= 0 {
		return
	}
	if i64(len(src_pixels)) < i64(src_stride) * i64(src_h) {
		return
	}
	source := intersect(src_rect, {0, 0, src_w, src_h})
	if source.w <= 0 || source.h <= 0 {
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
				sample := blit_ref_sample(src_pixels, src_stride, source, dst, lx, ly, mode)
				if rounded {
					cov := blit_ref_coverage(lx, ly, dst, corners)
					if cov == 0 {
						continue
					}
					if cov != 255 {
						sample = span_ref_scale(sample, cov)
					}
				}
				a := sample >> 24
				if a == 255 {
					pixel = sample
				} else if a != 0 {
					pixel = span_ref_over(pixel, sample)
				}
			}
		} else {
			for i in 0 ..< int(bounds.w) {
				lx := bounds.x + i32(i) - dst.x
				sample := blit_ref_sample(src_pixels, src_stride, source, dst, lx, ly, mode)
				cov: u32 = 255
				if rounded {
					cov = blit_ref_coverage(lx, ly, dst, corners)
					if cov == 0 {
						continue
					}
				}
				_ = composite_pixel(c, bounds.x + i32(i), y, sample, cov)
			}
		}
	}
}

@(private)
blit_ref_fill_src :: proc(src: []u32, state: ^u32, kind: int) {
	for i in 0 ..< len(src) {
		p := span_rng_next(state)
		switch kind {
		case 0:
			// all opaque with arbitrary RGB
			p = 0xff000000 | (p & 0x00ffffff)
		case 1:
			// valid premultiplied rgba
			p = u32(rgba(u8(span_rng_next(state)), u8(span_rng_next(state)), u8(span_rng_next(state)), u8(span_rng_next(state))))
		case 2:
			// arbitrary bytes, including invalid alpha-0 RGB
		}
		src[i] = p
	}
}

// test_blit_scaled_random_reference compares random source/target sizes,
// modes, crops, clips, radii, strides and guards with the legacy loop.
@(test)
test_blit_scaled_random_reference :: proc(t: ^testing.T) {
	state: u32 = 0x7a1b2c3d
	GUARD :: u32(0xcafebabe)
	for iter in 0 ..< 150 {
		width := i32(span_rng_next(&state) % 36)
		height := i32(span_rng_next(&state) % 36)
		stride := width + i32(span_rng_next(&state) % 6)
		buf_a := make([]u32, int(stride) * int(height) + 12)
		defer delete(buf_a)
		buf_b := make([]u32, len(buf_a))
		defer delete(buf_b)
		for i in 0 ..< len(buf_a) {
			buf_a[i] = GUARD
			buf_b[i] = GUARD
		}
		pa := buf_a[6:][:int(stride) * int(height)]
		pb := buf_b[6:][:int(stride) * int(height)]
		for i in 0 ..< len(pa) {
			p := span_rng_next(&state)
			pa[i] = p
			pb[i] = p
		}
		ca := canvas_make(pa, width, height, stride)
		cb := canvas_make(pb, width, height, stride)
		clip := Rect{i32(span_rng_next(&state) % 40) - 4, i32(span_rng_next(&state) % 40) - 4, i32(span_rng_next(&state) % 42) - 3, i32(span_rng_next(&state) % 42) - 3}
		set_clip(&ca, clip)
		set_clip(&cb, clip)
		sw := i32(span_rng_next(&state) % 24)
		sh := i32(span_rng_next(&state) % 24)
		sstride := sw + i32(span_rng_next(&state) % 5)
		src := make([]u32, max(0, int(sstride) * int(sh)))
		defer delete(src)
		blit_ref_fill_src(src, &state, iter % 3)
		dst := Rect{i32(span_rng_next(&state) % 44) - 6, i32(span_rng_next(&state) % 44) - 6, i32(span_rng_next(&state) % 44) - 4, i32(span_rng_next(&state) % 44) - 4}
		src_rect := Rect{i32(span_rng_next(&state) % 28) - 3, i32(span_rng_next(&state) % 28) - 3, i32(span_rng_next(&state) % 30) - 2, i32(span_rng_next(&state) % 30) - 2}
		mode := Sample_Mode.Bilinear if iter & 1 == 0 else .Nearest
		rounded := iter % 5 == 0
		radii := Corner_Radii{
			i32(span_rng_next(&state) % 12) - 2,
			i32(span_rng_next(&state) % 12) - 2,
			i32(span_rng_next(&state) % 12) - 2,
			i32(span_rng_next(&state) % 12) - 2,
		}
		if iter % 10 == 0 {
			radii = corners_all(4)
		}
		if iter % 11 == 0 {
			// non-default canvas state must still take the slow path
			canvas_set_global_alpha(&ca, 128)
			canvas_set_global_alpha(&cb, 128)
			if iter % 22 == 0 {
				canvas_set_blend_mode(&ca, .Multiply)
				canvas_set_blend_mode(&cb, .Multiply)
			}
		}
		if rounded {
			blit_scaled_rounded(&ca, dst, radii, src, sw, sh, sstride, src_rect, mode)
			blit_ref_impl(&cb, dst, radii, true, src, sw, sh, sstride, src_rect, mode)
		} else {
			blit_scaled(&ca, dst, src, sw, sh, sstride, src_rect, mode)
			blit_ref_impl(&cb, dst, {}, false, src, sw, sh, sstride, src_rect, mode)
		}
		span_check_same(t, buf_a[:], buf_b[:], "blit_scaled random")
		for i in 0 ..< 6 {
			testing.expect_value(t, buf_a[i], GUARD)
		}
	}
}

// test_blit_scaled_opaque_and_wide covers the opaque source shortcut
// and the column-cache chunk boundary.
@(test)
test_blit_scaled_opaque_and_wide :: proc(t: ^testing.T) {
	state: u32 = 0x2468ace0
	GUARD :: u32(0x0badf00d)
	for iter in 0 ..< 35 {
		width := i32(span_rng_next(&state) % 50) + 1
		height := i32(span_rng_next(&state) % 40) + 1
		stride := width + i32(span_rng_next(&state) % 5)
		buf_a := make([]u32, int(stride) * int(height) + 8)
		defer delete(buf_a)
		buf_b := make([]u32, len(buf_a))
		defer delete(buf_b)
		for i in 0 ..< len(buf_a) {
			buf_a[i] = GUARD
			buf_b[i] = GUARD
		}
		pa := buf_a[4:][:int(stride) * int(height)]
		pb := buf_b[4:][:int(stride) * int(height)]
		for i in 0 ..< len(pa) {
			pa[i] = span_rng_next(&state)
			pb[i] = pa[i]
		}
		ca := canvas_make(pa, width, height, stride)
		cb := canvas_make(pb, width, height, stride)
		sw := i32(span_rng_next(&state) % 16) + 1
		sh := i32(span_rng_next(&state) % 16) + 1
		src := make([]u32, int(sw) * int(sh))
		defer delete(src)
		blit_ref_fill_src(src, &state, 0)
		dst := Rect{0, 0, width, height}
		src_rect := Rect{0, 0, sw, sh}
		mode := Sample_Mode.Bilinear if iter & 1 == 0 else .Nearest
		blit_scaled(&ca, dst, src, sw, sh, sw, src_rect, mode)
		blit_ref_impl(&cb, dst, {}, false, src, sw, sh, sw, src_rect, mode)
		span_check_same(t, buf_a[:], buf_b[:], "blit_scaled opaque")
	}
	// wide destination past SCALED_AXIS_CACHE (chunked column cache)
	wide_w := i32(SCALED_AXIS_CACHE + 64)
	wide_h := i32(3)
	wa := make([]u32, int(wide_w) * int(wide_h))
	defer delete(wa)
	wb := make([]u32, len(wa))
	defer delete(wb)
	for i in 0 ..< len(wa) {
		wa[i] = span_rng_next(&state)
		wb[i] = wa[i]
	}
	ca := canvas_make(wa, wide_w, wide_h, wide_w)
	cb := canvas_make(wb, wide_w, wide_h, wide_w)
	src: [14]u32
	for i in 0 ..< len(src) {
		src[i] = u32(rgba(u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state))))
	}
	for mode in ([2]Sample_Mode{.Nearest, .Bilinear}) {
		blit_scaled(&ca, {0, 0, wide_w, wide_h}, src[:], 7, 2, 7, {0, 0, 7, 2}, mode)
		blit_ref_impl(&cb, {0, 0, wide_w, wide_h}, {}, false, src[:], 7, 2, 7, {0, 0, 7, 2}, mode)
		span_check_same(t, wa[:], wb[:], "blit_scaled wide chunk")
	}
}

// test_blit_scaled_overlap preserves legacy in-place propagation when
// source and destination share a backing buffer.
@(test)
test_blit_scaled_overlap :: proc(t: ^testing.T) {
	state: u32 = 0x0f0e0d0c
	ba: [512]u32
	bb: [512]u32
	for i in 0 ..< len(ba) {
		ba[i] = span_rng_next(&state)
		bb[i] = ba[i]
	}
	for offset in ([4]int{0, 1, 8, 24}) {
		ca := canvas_make(ba[:], 20, 10, 20)
		cb := canvas_make(bb[:], 20, 10, 20)
		src_a := ba[offset:][:400]
		src_b := bb[offset:][:400]
		blit_scaled(&ca, {0, 0, 12, 8}, src_a, 16, 8, 16, {0, 0, 8, 4}, .Bilinear)
		blit_ref_impl(&cb, {0, 0, 12, 8}, {}, false, src_b, 16, 8, 16, {0, 0, 8, 4}, .Bilinear)
		span_check_same(t, ba[:], bb[:], "blit_scaled overlap")
	}
}
