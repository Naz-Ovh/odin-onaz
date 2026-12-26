// Scaled ARGB32 blitting: samples a source rectangle into a
// destination rectangle, optionally masked by per-corner radii.
// Zero allocation: all work is per-pixel arithmetic over the
// caller-owned source and canvas buffers.
package canvas

import "base:intrinsics"
import "core:simd"

// Sample_Mode selects how a scaled blit interpolates the source.
// Bilinear is the default and is exact at 1:1; Nearest replicates
// source pixels.
Sample_Mode :: enum {
	Bilinear,
	Nearest,
}

// SCALED_AXIS_CACHE is the stack-resident per-column axis table size.
// Wider destinations process in chunks, keeping each column position
// computed once per image chunk and each row position once per row; the
// table is left uninitialised so a small target never pays for it.
SCALED_AXIS_CACHE :: 128

// scaled_tmp_block is the stack sample block handed to span_blend_over.
@(private)
SCALED_TMP_BLOCK :: 64

// Scaled_Axis is one precomputed destination axis mapping: source
// neighbours, fraction and its 1 - fraction complement.
@(private)
Scaled_Axis :: struct {
	lo, hi: i32,
	frac:   f32,
	inv:    f32,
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
// mask; radii are ignored otherwise. The fast default-state path uses
// cached per-column axis positions and the shared span blend kernel;
// non-default compositing and overlapping buffers keep the per-pixel
// legacy order.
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
	bounds := intersect(intersect(dst, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	rounded := rounded
	corners: Corner_Radii
	if rounded {
		corners = #force_inline clamped_corners(dst, radii)
		// Square corners need no coverage.
		rounded = corners.tl | corners.tr | corners.br | corners.bl != 0
	}
	fast := canvas_compositing_is_default(c)
	if fast && i64(bounds.w) * i64(bounds.h) <= 4 {
		// Tiny targets are cheaper as the direct per-pixel loop than as a
		// cached-axis call with its larger stack frame; this also keeps
		// the legacy forward order for overlapping buffers.
		for y in bounds.y ..< bounds.y + bounds.h {
			ly := y - dst.y
			row := c.pixels[int(y) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
			for &pixel, i in row {
				lx := bounds.x + i32(i) - dst.x
				sample: u32
				if mode == .Nearest {
					// Zero offsets avoid a 64-bit divide for the common
					// 1x1 and edge-aligned tiny blits.
					sx := source.x + (0 if lx == 0 else i32(i64(lx) * i64(source.w) / i64(dst.w)))
					sy := source.y + (0 if ly == 0 else i32(i64(ly) * i64(source.h) / i64(dst.h)))
					sample = src_pixels[int(sy) * int(src_stride) + int(sx)]
				} else {
					sample = blit_scaled_sample(src_pixels, src_stride, source, dst, lx, ly, mode)
				}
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
		}
		return
	}
	if !fast || blit_bitmap_overlaps(c.pixels, src_pixels) {
		blit_scaled_impl_per_pixel(c, dst, corners, rounded, src_pixels, src_stride, source, bounds, mode, fast)
		return
	}
	if dst.w == source.w && dst.h == source.h && (mode == .Nearest || scaled_exact_bilinear_1to1(dst.w, dst.h)) {
		if !rounded {
			blit_scaled_impl_1to1(c, dst, src_pixels, src_stride, source, bounds)
		} else {
			blit_scaled_impl_1to1_rounded(c, dst, corners, src_pixels, src_stride, source, bounds)
		}
		return
	}
	blit_scaled_impl_fast(c, dst, corners, rounded, src_pixels, src_stride, source, bounds, mode)
}

// scaled_exact_bilinear_1to1 reports whether (pos+0.5)*n/n-0.5 is exact
// in IEEE-754 f32 for every 0 <= pos < n.
@(private)
scaled_exact_bilinear_1to1 :: #force_inline proc(w, h: i32) -> bool {
	wx := w <= 2896 || ((w & 1) == 0 && w <= 4096)
	hx := h <= 2896 || ((h & 1) == 0 && h <= 4096)
	return wx && hx
}

// blit_scaled_impl_1to1 composites a non-overlapping 1:1 source slice
// directly with the shared blend_over span kernels.
@(private)
blit_scaled_impl_1to1 :: proc(c: ^Canvas, dst: Rect, src_pixels: []u32, src_stride: i32, source, bounds: Rect) {
	src_dx := source.x - dst.x
	src_dy := source.y - dst.y
	when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
		avx := span_cpu_has_avx2()
		for y in bounds.y ..< bounds.y + bounds.h {
			dst_row := c.pixels[int(y) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
			src_row := src_pixels[int(y + src_dy) * int(src_stride) + int(bounds.x + src_dx):][:int(bounds.w)]
			if avx {
				blend_over_vec8(dst_row, src_row)
			} else {
				blend_over_vec4(dst_row, src_row)
			}
		}
	} else {
		for y in bounds.y ..< bounds.y + bounds.h {
			dst_row := c.pixels[int(y) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
			src_row := src_pixels[int(y + src_dy) * int(src_stride) + int(bounds.x + src_dx):][:int(bounds.w)]
			span_blend_over(dst_row, src_row)
		}
	}
}

// blit_scaled_corner_1to1 composites a 1:1 corner span using the
// cached A8 fill mask row when eligible, keeping exact legacy semantics.
@(private)
blit_scaled_corner_1to1 :: #force_inline proc(
	dst_row, src_row: []u32,
	dst: Rect,
	corners: Corner_Radii,
	lo, hi, ly, rad, ry, origin: i32,
	right, use_cache: bool,
) {
	if lo >= hi {
		return
	}
	if use_cache && rad > 0 && rad <= CORNER_CACHE_MAX_R {
		mask_row := corner_fill_row(rad, ry, right)
		for lx in lo ..< hi {
			cov := u32(mask_row[int(lx - origin)])
			if cov == 0 {
				continue
			}
			sample := src_row[int(lx - lo)]
			if cov != 255 {
				sample = scale(sample, cov)
			}
			a := sample >> 24
			idx := int(lx - lo)
			if a == 255 {
				dst_row[idx] = sample
			} else if a != 0 {
				dst_row[idx] = over(dst_row[idx], sample)
			}
		}
		return
	}
	for lx in lo ..< hi {
		cov := blit_scaled_coverage(lx, ly, dst, corners)
		if cov == 0 {
			continue
		}
		idx := int(lx - lo)
		sample := src_row[idx]
		if cov != 255 {
			sample = scale(sample, cov)
		}
		a := sample >> 24
		if a == 255 {
			dst_row[idx] = sample
		} else if a != 0 {
			dst_row[idx] = over(dst_row[idx], sample)
		}
	}
}

// blit_scaled_impl_1to1_rounded composites a 1:1 rounded source using
// corner_fill_row on eligible corner spans and span_blend_over on the
// interior span.
@(private)
blit_scaled_impl_1to1_rounded :: proc(c: ^Canvas, dst: Rect, corners: Corner_Radii, src_pixels: []u32, src_stride: i32, source, bounds: Rect) {
	use_cache := dst.w <= 1 << 20 && dst.h <= 1 << 20 &&
		((corners.tl > 0 && corners.tl <= CORNER_CACHE_MAX_R) ||
		 (corners.tr > 0 && corners.tr <= CORNER_CACHE_MAX_R) ||
		 (corners.br > 0 && corners.br <= CORNER_CACHE_MAX_R) ||
		 (corners.bl > 0 && corners.bl <= CORNER_CACHE_MAX_R))
	if use_cache {
		corner_cache_ensure()
	}
	when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
		use_avx2 := span_cpu_has_avx2()
	}
	x0 := bounds.x - dst.x
	x_hi := x0 + bounds.w
	src_dx := source.x - dst.x
	src_dy := source.y - dst.y
	for y in bounds.y ..< bounds.y + bounds.h {
		ly := y - dst.y
		left_rad, left_ry: i32
		if ly < corners.tl {
			left_rad, left_ry = corners.tl, ly
		} else if ly >= dst.h - corners.bl {
			left_rad, left_ry = corners.bl, dst.h - 1 - ly
		}
		right_rad, right_ry: i32
		if ly < corners.tr {
			right_rad, right_ry = corners.tr, ly
		} else if ly >= dst.h - corners.br {
			right_rad, right_ry = corners.br, dst.h - 1 - ly
		}
		dst_base := int(y) * int(c.stride) + int(dst.x)
		src_base := int(y + src_dy) * int(src_stride) + int(dst.x + src_dx)
		right_start := dst.w - right_rad
		if left_rad <= right_start {
			l_hi := min(left_rad, x_hi)
			if x0 < l_hi {
				blit_scaled_corner_1to1(
					c.pixels[dst_base + int(x0):][:int(l_hi - x0)],
					src_pixels[src_base + int(x0):][:int(l_hi - x0)],
					dst, corners, x0, l_hi, ly, left_rad, left_ry, 0, false, use_cache,
				)
			}
			mid_lo := max(x0, left_rad)
			mid_hi := min(right_start, x_hi)
			if mid_lo < mid_hi {
				d_mid := c.pixels[dst_base + int(mid_lo):][:int(mid_hi - mid_lo)]
				s_mid := src_pixels[src_base + int(mid_lo):][:int(mid_hi - mid_lo)]
				when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
					if use_avx2 {
						blend_over_vec8(d_mid, s_mid)
					} else {
						blend_over_vec4(d_mid, s_mid)
					}
				} else {
					span_blend_over(d_mid, s_mid)
				}
			}
			r_lo := max(x0, right_start)
			if r_lo < x_hi {
				blit_scaled_corner_1to1(
					c.pixels[dst_base + int(r_lo):][:int(x_hi - r_lo)],
					src_pixels[src_base + int(r_lo):][:int(x_hi - r_lo)],
					dst, corners, r_lo, x_hi, ly, right_rad, right_ry, right_start, true, use_cache,
				)
			}
		} else {
			blit_scaled_corner_1to1(
				c.pixels[dst_base + int(x0):][:int(x_hi - x0)],
				src_pixels[src_base + int(x0):][:int(x_hi - x0)],
				dst, corners, x0, x_hi, ly, 0, 0, 0, false, false,
			)
		}
	}
}

// blit_scaled_impl_fast precomputes column axes once per chunk and
// row axes once per row, then blends sample blocks with span_blend_over.
@(private)
blit_scaled_impl_fast :: #force_no_inline proc(c: ^Canvas, dst: Rect, corners: Corner_Radii, rounded: bool, src_pixels: []u32, src_stride: i32, source: Rect, bounds: Rect, mode: Sample_Mode) {
	opaque := false
	// The scan costs one read per source pixel; only run it when the
	// visible target has at least as many pixels, never for a tiny blit.
	if i64(source.w) * i64(source.h) <= i64(bounds.w) * i64(bounds.h) {
		opaque = scaled_source_all_opaque(src_pixels, src_stride, source)
	}
	// x_cache is uninitialised: each chunk writes entries [0, chunk_w)
	// before any read (nearest writes and reads only .lo; bilinear writes
	// every field). tmp is uninitialised: each block writes [0, n) before
	// span_blend_over reads tmp[:n].
	x_cache: [SCALED_AXIS_CACHE]Scaled_Axis = ---
	tmp: [SCALED_TMP_BLOCK]u32 = ---
	lx0 := bounds.x - dst.x
	for chunk := i32(0); chunk < bounds.w; chunk += SCALED_AXIS_CACHE {
		chunk_w := min(i32(SCALED_AXIS_CACHE), bounds.w - chunk)
		if mode == .Nearest {
			for i in 0 ..< int(chunk_w) {
				lx := lx0 + chunk + i32(i)
				sx := source.x + i32(i64(lx) * i64(source.w) / i64(dst.w))
				x_cache[i].lo = sx
			}
		} else {
			for i in 0 ..< int(chunk_w) {
				lx := lx0 + chunk + i32(i)
				lo, hi, fx := blit_scaled_axis(lx, source.w, dst.w)
				x_cache[i] = Scaled_Axis{source.x + lo, source.x + hi, fx, 1 - fx}
			}
		}
		for y in bounds.y ..< bounds.y + bounds.h {
			ly := y - dst.y
			row_dst_off := int(y) * int(c.stride) + int(bounds.x) + int(chunk)
			dst_row := c.pixels[row_dst_off:][:int(chunk_w)]
			if mode == .Nearest {
				sy := source.y + i32(i64(ly) * i64(source.h) / i64(dst.h))
				row_base := int(sy) * int(src_stride)
				if opaque && !rounded {
					for i in 0 ..< int(chunk_w) {
						dst_row[i] = src_pixels[row_base + int(x_cache[i].lo)]
					}
				} else {
					for block := 0; block < int(chunk_w); block += SCALED_TMP_BLOCK {
						n := min(SCALED_TMP_BLOCK, int(chunk_w) - block)
						for j in 0 ..< n {
							sample := src_pixels[row_base + int(x_cache[block + j].lo)]
							if rounded {
								lx := lx0 + chunk + i32(block + j)
								cov := blit_scaled_coverage(lx, ly, dst, corners)
								if cov == 0 {
									sample = 0
								} else if cov != 255 {
									sample = scale(sample, cov)
								}
							}
							tmp[j] = sample
						}
						span_blend_over(dst_row[block:][:n], tmp[:n])
					}
				}
			} else {
				lo_y, hi_y, fy := blit_scaled_axis(ly, source.h, dst.h)
				row0_base := int(source.y + lo_y) * int(src_stride)
				row1_base := int(source.y + hi_y) * int(src_stride)
				inv_fy := 1 - fy
				if opaque && !rounded {
					i := 0
					for ; i + 4 <= int(chunk_w); i += 4 {
						res := scaled_bilinear4_opaque(
							src_pixels, row0_base, row1_base,
							x_cache[i], x_cache[i + 1], x_cache[i + 2], x_cache[i + 3], fy, inv_fy,
						)
						intrinsics.unaligned_store((^simd.u32x4)(&dst_row[i]), res)
					}
					for ; i < int(chunk_w); i += 1 {
						ax := x_cache[i]
						dst_row[i] = scaled_bilinear_opaque(
							src_pixels, row0_base, row1_base,
							ax.lo, ax.hi, ax.frac, ax.inv, fy, inv_fy,
						)
					}
				} else {
					for block := 0; block < int(chunk_w); block += SCALED_TMP_BLOCK {
						n := min(SCALED_TMP_BLOCK, int(chunk_w) - block)
						j := 0
						if !rounded {
							for ; j + 4 <= n; j += 4 {
								k := block + j
								res := scaled_bilinear4(
									src_pixels, row0_base, row1_base,
									x_cache[k], x_cache[k + 1], x_cache[k + 2], x_cache[k + 3], fy, inv_fy,
								)
								intrinsics.unaligned_store((^simd.u32x4)(&tmp[j]), res)
							}
						}
						for ; j < n; j += 1 {
							ax := x_cache[block + j]
							sample := scaled_bilinear(
								src_pixels, row0_base, row1_base,
								ax.lo, ax.hi, ax.frac, ax.inv, fy, inv_fy,
							)
							if rounded {
								lx := lx0 + chunk + i32(block + j)
								cov := blit_scaled_coverage(lx, ly, dst, corners)
								if cov == 0 {
									sample = 0
								} else if cov != 255 {
									sample = scale(sample, cov)
								}
							}
							tmp[j] = sample
						}
						span_blend_over(dst_row[block:][:n], tmp[:n])
					}
				}
			}
		}
	}
}

// scaled_bilinear4_opaque interpolates four destination pixels at once
// for an all-opaque source. Each lane repeats the scalar f32 operation
// order, so the rounded bytes are bit-identical to the scalar path.
// Bounds: ax0..ax3 come from the validated source rect, so each of the
// four loads per row is in src_pixels; rows live for the call.
@(private)
scaled_bilinear4_opaque :: #force_inline proc(
	src_pixels: []u32, row0_base, row1_base: int,
	ax0, ax1, ax2, ax3: Scaled_Axis, fy, inv_fy: f32,
) -> simd.u32x4 #no_bounds_check {
	p00 := simd.u32x4{
		src_pixels[row0_base + int(ax0.lo)], src_pixels[row0_base + int(ax1.lo)],
		src_pixels[row0_base + int(ax2.lo)], src_pixels[row0_base + int(ax3.lo)],
	}
	p10 := simd.u32x4{
		src_pixels[row0_base + int(ax0.hi)], src_pixels[row0_base + int(ax1.hi)],
		src_pixels[row0_base + int(ax2.hi)], src_pixels[row0_base + int(ax3.hi)],
	}
	p01 := simd.u32x4{
		src_pixels[row1_base + int(ax0.lo)], src_pixels[row1_base + int(ax1.lo)],
		src_pixels[row1_base + int(ax2.lo)], src_pixels[row1_base + int(ax3.lo)],
	}
	p11 := simd.u32x4{
		src_pixels[row1_base + int(ax0.hi)], src_pixels[row1_base + int(ax1.hi)],
		src_pixels[row1_base + int(ax2.hi)], src_pixels[row1_base + int(ax3.hi)],
	}
	F :: simd.f32x4
	fx := F{ax0.frac, ax1.frac, ax2.frac, ax3.frac}
	inv_fx := F{ax0.inv, ax1.inv, ax2.inv, ax3.inv}
	fyv := F(fy)
	inv_fyv := F(inv_fy)
	mask := simd.u32x4(255)
	result := simd.u32x4(0xff000000)
	for shift in ([3]u32{16, 8, 0}) {
		sv := simd.u32x4(shift)
		v00 := F(simd.shr(p00, sv) & mask)
		v10 := F(simd.shr(p10, sv) & mask)
		v01 := F(simd.shr(p01, sv) & mask)
		v11 := F(simd.shr(p11, sv) & mask)
		top := v00 * inv_fx + v10 * fx
		bottom := v01 * inv_fx + v11 * fx
		value := top * inv_fyv + bottom * fyv
		result |= simd.shl(simd.u32x4(value + F(0.5)), sv)
	}
	return result
}

// scaled_bilinear4 interpolates four destination pixels at once with
// all four premultiplied channels. Bounds: same validated indices as
// scaled_bilinear4_opaque; no alias between source and destination.
@(private)
scaled_bilinear4 :: #force_inline proc(
	src_pixels: []u32, row0_base, row1_base: int,
	ax0, ax1, ax2, ax3: Scaled_Axis, fy, inv_fy: f32,
) -> simd.u32x4 #no_bounds_check {
	p00 := simd.u32x4{
		src_pixels[row0_base + int(ax0.lo)], src_pixels[row0_base + int(ax1.lo)],
		src_pixels[row0_base + int(ax2.lo)], src_pixels[row0_base + int(ax3.lo)],
	}
	p10 := simd.u32x4{
		src_pixels[row0_base + int(ax0.hi)], src_pixels[row0_base + int(ax1.hi)],
		src_pixels[row0_base + int(ax2.hi)], src_pixels[row0_base + int(ax3.hi)],
	}
	p01 := simd.u32x4{
		src_pixels[row1_base + int(ax0.lo)], src_pixels[row1_base + int(ax1.lo)],
		src_pixels[row1_base + int(ax2.lo)], src_pixels[row1_base + int(ax3.lo)],
	}
	p11 := simd.u32x4{
		src_pixels[row1_base + int(ax0.hi)], src_pixels[row1_base + int(ax1.hi)],
		src_pixels[row1_base + int(ax2.hi)], src_pixels[row1_base + int(ax3.hi)],
	}
	F :: simd.f32x4
	fx := F{ax0.frac, ax1.frac, ax2.frac, ax3.frac}
	inv_fx := F{ax0.inv, ax1.inv, ax2.inv, ax3.inv}
	fyv := F(fy)
	inv_fyv := F(inv_fy)
	mask := simd.u32x4(255)
	result: simd.u32x4
	for shift in ([4]u32{24, 16, 8, 0}) {
		sv := simd.u32x4(shift)
		v00 := F(simd.shr(p00, sv) & mask)
		v10 := F(simd.shr(p10, sv) & mask)
		v01 := F(simd.shr(p01, sv) & mask)
		v11 := F(simd.shr(p11, sv) & mask)
		top := v00 * inv_fx + v10 * fx
		bottom := v01 * inv_fx + v11 * fx
		value := top * inv_fyv + bottom * fyv
		result |= simd.shl(simd.u32x4(value + F(0.5)), sv)
	}
	return result
}

// scaled_bilinear interpolates four premultiplied source channels at
// one destination pixel. Bounds: all four source indices are within
// the validated source rect, hence inside src_pixels.
@(private)
scaled_bilinear :: #force_inline proc(src_pixels: []u32, row0_base, row1_base: int, x0, x1: i32, fx, inv_fx, fy, inv_fy: f32) -> u32 #no_bounds_check {
	p00 := src_pixels[row0_base + int(x0)]
	p10 := src_pixels[row0_base + int(x1)]
	p01 := src_pixels[row1_base + int(x0)]
	p11 := src_pixels[row1_base + int(x1)]
	result: u32
	for shift in ([4]u32{24, 16, 8, 0}) {
		v00 := f32((p00 >> shift) & 255)
		v10 := f32((p10 >> shift) & 255)
		v01 := f32((p01 >> shift) & 255)
		v11 := f32((p11 >> shift) & 255)
		top := v00 * inv_fx + v10 * fx
		bottom := v01 * inv_fx + v11 * fx
		value := top * inv_fy + bottom * fy
		result |= u32(value + 0.5) << shift
	}
	return result
}

// scaled_bilinear_opaque interpolates RGB and fixes alpha at 255;
// an opaque four-tap bilinear result always rounds alpha to 255.
@(private)
scaled_bilinear_opaque :: #force_inline proc(src_pixels: []u32, row0_base, row1_base: int, x0, x1: i32, fx, inv_fx, fy, inv_fy: f32) -> u32 #no_bounds_check {
	p00 := src_pixels[row0_base + int(x0)]
	p10 := src_pixels[row0_base + int(x1)]
	p01 := src_pixels[row1_base + int(x0)]
	p11 := src_pixels[row1_base + int(x1)]
	result: u32 = 0xff000000
	for shift in ([3]u32{16, 8, 0}) {
		v00 := f32((p00 >> shift) & 255)
		v10 := f32((p10 >> shift) & 255)
		v01 := f32((p01 >> shift) & 255)
		v11 := f32((p11 >> shift) & 255)
		top := v00 * inv_fx + v10 * fx
		bottom := v01 * inv_fx + v11 * fx
		value := top * inv_fy + bottom * fy
		result |= u32(value + 0.5) << shift
	}
	return result
}

// scaled_source_all_opaque reports whether every source pixel in the
// clamped source rect has alpha 255. Bounds: source was clamped to
// [0,src_w) x [0,src_h) and src_pixels length was validated against
// src_stride before this call, so row_base+sx stays in the slice.
@(private)
scaled_source_all_opaque :: proc(src_pixels: []u32, src_stride: i32, source: Rect) -> bool #no_bounds_check {
	for sy in source.y ..< source.y + source.h {
		row_base := int(sy) * int(src_stride)
		for sx in source.x ..< source.x + source.w {
			if (src_pixels[row_base + int(sx)] >> 24) != 255 {
				return false
			}
		}
	}
	return true
}
