// Tests for SIMD A8 mask blending and cached rounded-corner masks.
#+build !js
#+private
package canvas

import "core:math"
import "core:simd"
import "core:testing"

@(private)
mask_test_ref_blend :: proc(dst: []u32, mask: []u8, color: Color) {
	src := u32(color)
	for &pixel, i in dst {
		cov := u32(mask[i])
		if cov == 0 {
			continue
		}
		if cov == 255 && (src >> 24) == 255 {
			pixel = src
		} else {
			pixel = span_ref_over(pixel, span_ref_scale(src, cov))
		}
	}
}

@(private)
mask_test_stroke_ref_cov :: proc(r: Rect, rad, width, x, y: i32) -> u8 {
	hx, hy := f32(r.w) / 2, f32(r.h) / 2
	cx, cy := f32(r.x) + hx, f32(r.y) + hy
	radf := f32(rad)
	qx := abs((f32(x) + 0.5) - cx) - (hx - radf)
	qy := abs((f32(y) + 0.5) - cy) - (hy - radf)
	d2 := qx * qx + qy * qy
	if rad <= 1024 {
		hi, lo := radf + 1, radf - f32(width) - 1
		if d2 >= hi * hi || (lo > 0 && d2 <= lo * lo) {
			return 0
		}
	}
	sd := math.sqrt(d2) - radf
	return u8(clamp(clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1), 0, 1) * 255 + 0.5)
}

@(test)
test_span_blend_mask_exhaustive :: proc(t: ^testing.T) {
	colors := []Color{
		Color(0x00000000), Color(0x00FF8040), Color(0x01010101), Color(0x01000100),
		Color(0x80402010), Color(0x80808080), Color(0x80FF00FF), Color(0xFE7F4020),
		Color(0xFEFDFCFB), Color(0xFF000000), Color(0xFFFFFFFF), Color(0xFF123456), Color(0xFFABCDEF),
	}
	rng: u32 = 0x9E3779B9
	got_buf, want_buf: [35]u32
	mask_buf: [35]u8
	for color in colors {
		for start_cov in 0 ..< 256 {
			for w in 1 ..= 35 {
				for i in 0 ..< w {
					d := span_rng_next(&rng)
					got_buf[i], want_buf[i] = d, d
					mask_buf[i] = u8((start_cov + i) & 255)
				}
				mask_test_ref_blend(want_buf[:w], mask_buf[:w], color)
				span_blend_mask(got_buf[:w], mask_buf[:w], color)
				for i in 0 ..< w {
					if got_buf[i] != want_buf[i] {
						testing.expectf(t, false, "mask mismatch color=0x%08x w=%d start=%d i=%d cov=%d got=0x%08x want=0x%08x",
							u32(color), w, start_cov, i, mask_buf[i], got_buf[i], want_buf[i])
						return
					}
				}
			}
		}
	}
	when simd.HAS_HARDWARE_SIMD {
		cov_vals := []u8{0, 1, 127, 128, 254, 255}
		for color in colors {
			for cov_val in cov_vals {
				for w in 1 ..= 35 {
					for i in 0 ..< w {
						d := span_rng_next(&rng)
						got_buf[i], want_buf[i], mask_buf[i] = d, d, cov_val
					}
					mask_test_ref_blend(want_buf[:w], mask_buf[:w], color)
					blend_mask_vec4(got_buf[:w], mask_buf[:w], color)
					for i in 0 ..< w {
						if got_buf[i] != want_buf[i] {
							testing.expectf(t, false, "vec4 mismatch color=0x%08x cov=%d w=%d i=%d", u32(color), cov_val, w, i)
							return
						}
					}
				}
			}
		}
	}
}

@(test)
test_blend_mask_matches_ref :: proc(t: ^testing.T) {
	w, h: i32 = 40, 20
	got_px := make([]u32, int(w * h))
	want_px := make([]u32, int(w * h))
	mask := make([]u8, 35 * 17)
	defer delete(got_px)
	defer delete(want_px)
	defer delete(mask)
	rng: u32 = 0x13579BDF
	for &m in mask {
		r := span_rng_next(&rng) & 7
		m = 0 if r == 0 else (255 if r == 1 else u8(span_rng_next(&rng) & 255))
	}
	for i in 0 ..< len(got_px) {
		d := span_rng_next(&rng)
		got_px[i], want_px[i] = d, d
	}
	got_c := canvas_make(got_px, w, h, w)
	set_clip(&got_c, {3, 2, 33, 15})
	color := Color(0xCC336699)
	blend_mask(&got_c, -2, -1, mask, 35, 17, 35, color)
	bounds := intersect(intersect({-2, -1, 35, 17}, {3, 2, 33, 15}), {0, 0, w, h})
	for py in bounds.y ..< bounds.y + bounds.h {
		dst := want_px[int(py) * int(w) + int(bounds.x):][:int(bounds.w)]
		src := mask[int(py + 1) * 35 + int(bounds.x + 2):][:int(bounds.w)]
		mask_test_ref_blend(dst, src, color)
	}
	span_check_same(t, got_px, want_px, "blend_mask")
}

@(test)
test_corner_cache_tables_bit_exact :: proc(t: ^testing.T) {
	corner_cache_ensure()
	for rad in i32(1) ..= CORNER_CACHE_MAX_R {
		rf := f32(rad)
		for ly in i32(0) ..< rad {
			left := corner_fill_row(rad, ly, false)
			right := corner_fill_row(rad, ly, true)
			for lx in i32(0) ..< rad {
				want := u8(corner_coverage(lx, ly, rf, rf, rad))
				testing.expect_value(t, left[lx], want)
				testing.expect_value(t, right[rad - 1 - lx], want)
			}
		}
	}
	rects := []Rect{
		{0, 0, 48, 48}, {1, 3, 49, 51}, {-17, -23, 50, 49},
		{-(1 << 18), -(1 << 18), 1 << 18, 1 << 18},
		{1 << 18, -(1 << 18), (1 << 18) - 1, (1 << 18) - 1},
		{-(1 << 18), 1 << 18, 97, 99},
	}
	for r in rects {
		for rad in i32(1) ..= CORNER_CACHE_MAX_R {
			for width in i32(1) ..= CORNER_CACHE_MAX_W {
				for ry in i32(0) ..< rad {
					left := corner_border_row(rad, width, ry, false)
					right := corner_border_row(rad, width, ry, true)
					for lx in i32(0) ..< rad {
						tl := mask_test_stroke_ref_cov(r, rad, width, r.x + lx, r.y + ry)
						bl := mask_test_stroke_ref_cov(r, rad, width, r.x + lx, r.y + r.h - 1 - ry)
						tr := mask_test_stroke_ref_cov(r, rad, width, r.x + r.w - rad + lx, r.y + ry)
						br := mask_test_stroke_ref_cov(r, rad, width, r.x + r.w - rad + lx, r.y + r.h - 1 - ry)
						if left[lx] != tl || left[lx] != bl || right[lx] != tr || right[lx] != br {
							testing.expectf(t, false, "border mismatch r=%v rad=%d w=%d lx=%d ry=%d cached=(%d,%d) want=(%d,%d,%d,%d)",
								r, rad, width, lx, ry, left[lx], right[lx], tl, bl, tr, br)
							return
						}
					}
				}
			}
		}
	}
}

@(test)
test_corner_cache_draw_bit_exact :: proc(t: ^testing.T) {
	cw, ch: i32 = 64, 64
	got_px := make([]u32, int(cw * ch))
	want_px := make([]u32, int(cw * ch))
	defer delete(got_px)
	defer delete(want_px)
	rng: u32 = 0x2468ACE1
	rects := []Rect{{4, 5, 51, 49}, {2, 2, 56, 54}, {-5, -4, 41, 39}, {11, 13, 33, 35}}
	radii_list := []Corner_Radii{
		corners_all(1), corners_all(8), corners_all(24), {3, 11, 7, 15}, {24, 0, 12, 5},
	}
	colors := []Color{Color(0xFF112233), Color(0x99445566)}
	clips := []Rect{{0, 0, cw, ch}, {7, 9, 43, 38}}
	for r in rects {
		for radii in radii_list {
			for color in colors {
				for clip in clips {
					for i in 0 ..< len(got_px) {
						d := span_rng_next(&rng)
						got_px[i], want_px[i] = d, d
					}
					gc, wc := canvas_make(got_px, cw, ch, cw), canvas_make(want_px, cw, ch, cw)
					set_clip(&gc, clip)
					set_clip(&wc, clip)
					fill_rounded_rect_corners(&gc, r, radii, color)
					corners_ref_fill_all(&wc, r, radii, color)
					span_check_same(t, got_px, want_px, "fill_rounded_rect_corners cached")
				}
			}
		}
	}
	for r in rects {
		for radii in radii_list {
			for width in i32(1) ..= CORNER_CACHE_MAX_W {
				for color in colors {
					for clip in clips {
						for i in 0 ..< len(got_px) {
							d := span_rng_next(&rng)
							got_px[i], want_px[i] = d, d
						}
						gc, wc := canvas_make(got_px, cw, ch, cw), canvas_make(want_px, cw, ch, cw)
						set_clip(&gc, clip)
						set_clip(&wc, clip)
						stroke_rounded_rect_corners(&gc, r, radii, width, color)
						corners := clamped_corners(r, radii)
						bounds := intersect(intersect(r, clip), {0, 0, cw, ch})
						for y in bounds.y ..< bounds.y + bounds.h {
							for x in bounds.x ..< bounds.x + bounds.w {
								sd := corners_sd(f32(x) + 0.5, f32(y) + 0.5, r, corners)
								covf := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
								cov := u32(clamp(covf, 0, 1) * 255 + 0.5)
								if cov > 0 {
									corners_ref_pixel(&wc, x, y, u32(color), cov)
								}
							}
						}
						span_check_same(t, got_px, want_px, "stroke_rounded_rect_corners cached")
					}
				}
			}
		}
	}
}
