// Adapted from opaste (clipboard-manager/src/render/blit.odin); see README.md.
package canvas

import "core:simd"

// blend_mask composites an A8 glyph mask through the clip. In
// the default compositing state this is the legacy inline loop
// (checked once per call); only non-default state (blend mode,
// global alpha, clip mask or an open layer) takes the shared
// composite_pixel path per pixel.
blend_mask :: proc(c: ^Canvas, x, y: i32, mask: []u8, w, h, stride: i32, color: Color) {
	assert(w >= 0 && h >= 0 && stride >= w && i64(len(mask)) >= i64(stride) * i64(h))
	bounds := intersect(intersect({x, y, w, h}, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
	if fast {
		use_avx2 := false
		when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
			use_avx2 = span_cpu_has_avx2()
		}
		for py in bounds.y ..< bounds.y + bounds.h {
			dst := c.pixels[int(py) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
			src := mask[int(py - y) * int(stride) + int(bounds.x - x):][:int(bounds.w)]
			span_blend_mask_avx(dst, src, color, use_avx2)
		}
		return
	}
	for py in bounds.y ..< bounds.y + bounds.h {
		dst := c.pixels[int(py) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
		src := mask[int(py - y) * int(stride) + int(bounds.x - x):][:int(bounds.w)]
		for i in 0 ..< len(dst) {
			cov := u32(src[i])
			if cov == 0 {
				continue
			}
			_ = composite_pixel(c, bounds.x + i32(i), py, u32(color), cov)
		}
	}
}

// blend_bitmap composites a premultiplied ARGB bitmap through the clip.
// Default-state calls keep the legacy inline loop (checked once
// per call); non-default state takes composite_pixel per pixel.
blend_bitmap :: proc(c: ^Canvas, x, y: i32, src: []u32, w, h, stride: i32) {
	assert(w >= 0 && h >= 0 && stride >= w && i64(len(src)) >= i64(stride) * i64(h))
	bounds := intersect(intersect({x, y, w, h}, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	fast := canvas_compositing_is_default(c)
	// The short path keeps the forward scalar order, so it is also
	// right for overlapping buffers.
	if fast && bounds.w <= 4 {
		blend_bitmap_short(c.pixels, c.stride, src, stride, bounds, x, y)
		return
	}
	// Overlapping source and destination keep the forward scalar order so
	// propagation matches the legacy loop.
	if fast && !blit_bitmap_overlaps(c.pixels, src) {
		when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
			avx := span_cpu_has_avx2()
			for py in bounds.y ..< bounds.y + bounds.h {
				dst_row := c.pixels[int(py) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
				src_row := src[int(py - y) * int(stride) + int(bounds.x - x):][:int(bounds.w)]
				if avx {
					blend_over_vec8(dst_row, src_row)
				} else {
					blend_over_vec4(dst_row, src_row)
				}
			}
		} else {
			for py in bounds.y ..< bounds.y + bounds.h {
				dst_row := c.pixels[int(py) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
				src_row := src[int(py - y) * int(stride) + int(bounds.x - x):][:int(bounds.w)]
				span_blend_over(dst_row, src_row)
			}
		}
		return
	}
	for py in bounds.y ..< bounds.y + bounds.h {
		dst_row := c.pixels[int(py) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
		src_row := src[int(py - y) * int(stride) + int(bounds.x - x):][:int(bounds.w)]
		if fast {
			blend_over_scalar(dst_row, src_row)
		} else {
			for i in 0 ..< len(dst_row) {
				_ = composite_pixel(c, bounds.x + i32(i), py, src_row[i], 255)
			}
		}
	}
}

// blend_bitmap_short composites a narrow clipped bitmap row by row
// directly from raw pointers. Bounds: bounds is already clipped to the
// canvas and {x,y,w,h}; callers validated both strides, so every
// dereferenced row/column lies in pixels or src.
@(private)
blend_bitmap_short :: proc(pixels: []u32, dst_stride: i32, src: []u32, src_stride: i32, bounds: Rect, x, y: i32) #no_bounds_check {
	dst_base := uintptr(raw_data(pixels)) + (uintptr(bounds.y) * uintptr(dst_stride) + uintptr(bounds.x)) * 4
	src_base := uintptr(raw_data(src)) + (uintptr(bounds.y - y) * uintptr(src_stride) + uintptr(bounds.x - x)) * 4
	dst_step := uintptr(dst_stride) * 4
	src_step := uintptr(src_stride) * 4
	width := int(bounds.w)
	for _ in 0 ..< bounds.h {
		dp := ([^]u32)(dst_base)
		sp := ([^]u32)(src_base)
		for i in 0 ..< width {
			s := sp[i]
			a := s >> 24
			if a == 255 {
				dp[i] = s
			} else if a != 0 {
				dp[i] = over(dp[i], s)
			}
		}
		dst_base += dst_step
		src_base += src_step
	}
}

// blit_bitmap_overlaps reports whether the pixel buffers share any
// address, conservatively over whole slices. Addresses and lengths are
// i64 so large strides cannot wrap the comparison.
@(private)
blit_bitmap_overlaps :: #force_inline proc(dst, src: []u32) -> bool {
	if len(dst) == 0 || len(src) == 0 {
		return false
	}
	d0 := i64(uintptr(raw_data(dst)))
	s0 := i64(uintptr(raw_data(src)))
	d1 := d0 + i64(len(dst)) * i64(size_of(u32))
	s1 := s0 + i64(len(src)) * i64(size_of(u32))
	return s0 < d1 && d0 < s1
}

// fit_size fits a non-empty source within positive bounds without upscaling.
fit_size :: proc(src_w, src_h, max_w, max_h: i32) -> (w, h: i32) {
	if src_w <= 0 || src_h <= 0 || max_w <= 0 || max_h <= 0 {
		return 0, 0
	}
	if src_w <= max_w && src_h <= max_h {
		return src_w, src_h
	}
	if i64(max_w) * i64(src_h) <= i64(max_h) * i64(src_w) {
		return max_w, max(1, i32(i64(src_h) * i64(max_w) / i64(src_w)))
	}
	return max(1, i32(i64(src_w) * i64(max_h) / i64(src_h))), max_h
}

// scale_image box-filters RGB or RGBA bytes into premultiplied ARGB pixels.
scale_image :: proc(dst: []u32, dst_w, dst_h: i32, src: []u8, src_w, src_h, channels: i32) {
	assert(
		dst_w >= 0 && dst_h >= 0 && src_w >= 0 && src_h >= 0 && (channels == 3 || channels == 4),
	)
	assert(
		i64(len(dst)) >= i64(dst_w) * i64(dst_h) &&
		i64(len(src)) >= i64(src_w) * i64(src_h) * i64(channels),
	)
	if dst_w == 0 || dst_h == 0 || src_w == 0 || src_h == 0 {
		return
	}
	for y in 0 ..< dst_h {
		y0, y1 := i64(y) * i64(src_h), i64(y + 1) * i64(src_h)
		if dst_h >= src_h {
			y0 = i64(y) * i64(src_h) / i64(dst_h) * i64(dst_h)
			y1 = y0 + i64(dst_h)
		}
		row := dst[int(y) * int(dst_w):][:int(dst_w)]
		for &pixel, x in row {
			x0, x1 := i64(x) * i64(src_w), i64(x + 1) * i64(src_w)
			if dst_w >= src_w {
				x0 = i64(x) * i64(src_w) / i64(dst_w) * i64(dst_w)
				x1 = x0 + i64(dst_w)
			}
			acc: [4]u64
			for sy in y0 / i64(dst_h) ..< (y1 + i64(dst_h) - 1) / i64(dst_h) {
				wy := min(y1, (sy + 1) * i64(dst_h)) - max(y0, sy * i64(dst_h))
				for sx in x0 / i64(dst_w) ..< (x1 + i64(dst_w) - 1) / i64(dst_w) {
					wx := min(x1, (sx + 1) * i64(dst_w)) - max(x0, sx * i64(dst_w))
					idx := int((sy * i64(src_w) + sx) * i64(channels))
					a: u32 = 255
					if channels == 4 {
						a = u32(src[idx + 3])
					}
					weight := u64(wx * wy)
					acc[0] += u64(a) * weight
					for k in 0 ..< 3 {
						acc[k + 1] += u64(div255(u32(src[idx + k]) * a)) * weight
					}
				}
			}
			total := u64((x1 - x0) * (y1 - y0))
			pixel =
				u32((acc[0] + total / 2) / total) << 24 |
				u32((acc[1] + total / 2) / total) << 16 |
				u32((acc[2] + total / 2) / total) << 8 |
				u32((acc[3] + total / 2) / total)
		}
	}
}

// scale_bitmap box-filters premultiplied ARGB pixels into a packed bitmap.
scale_bitmap :: proc(dst: []u32, dst_w, dst_h: i32, src: []u32, src_w, src_h, src_stride: i32) {
	assert(dst_w >= 0 && dst_h >= 0 && src_w >= 0 && src_h >= 0 && src_stride >= src_w)
	assert(
		i64(len(dst)) >= i64(dst_w) * i64(dst_h) && i64(len(src)) >= i64(src_stride) * i64(src_h),
	)
	if dst_w == 0 || dst_h == 0 || src_w == 0 || src_h == 0 {
		return
	}
	for y in 0 ..< dst_h {
		y0, y1 := i64(y) * i64(src_h), i64(y + 1) * i64(src_h)
		if dst_h >= src_h {
			y0 = i64(y) * i64(src_h) / i64(dst_h) * i64(dst_h)
			y1 = y0 + i64(dst_h)
		}
		for x in 0 ..< dst_w {
			x0, x1 := i64(x) * i64(src_w), i64(x + 1) * i64(src_w)
			if dst_w >= src_w {
				x0 = i64(x) * i64(src_w) / i64(dst_w) * i64(dst_w)
				x1 = x0 + i64(dst_w)
			}
			acc: [4]u64
			for sy in y0 / i64(dst_h) ..< (y1 + i64(dst_h) - 1) / i64(dst_h) {
				wy := min(y1, (sy + 1) * i64(dst_h)) - max(y0, sy * i64(dst_h))
				for sx in x0 / i64(dst_w) ..< (x1 + i64(dst_w) - 1) / i64(dst_w) {
					wx := min(x1, (sx + 1) * i64(dst_w)) - max(x0, sx * i64(dst_w))
					pixel := src[int(sy * i64(src_stride) + sx)]
					for k in 0 ..< 4 {
						acc[k] += u64((pixel >> uint(k * 8)) & 255) * u64(wx * wy)
					}
				}
			}
			total := u64((x1 - x0) * (y1 - y0))
			pixel: u32
			for k in 0 ..< 4 {
				pixel |= u32((acc[k] + total / 2) / total) << uint(k * 8)
			}
			dst[int(y) * int(dst_w) + int(x)] = pixel
		}
	}
}
