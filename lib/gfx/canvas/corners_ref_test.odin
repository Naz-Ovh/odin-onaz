// Rounded-box and border reference comparisons against the legacy loops.
#+build !js
#+private
package canvas

import "core:math"
import "core:testing"

@(private)
corners_ref_coverage :: proc(lx, ly: i32, cx, cy: f32, rad: i32) -> u32 {
	dx, dy := f32(lx) + 0.5 - cx, f32(ly) + 0.5 - cy
	coverage := clamp(f32(rad) + 0.5 - math.sqrt(dx * dx + dy * dy), 0, 1)
	return u32(coverage * 255 + 0.5)
}

@(private)
corners_ref_pixel :: proc(c: ^Canvas, x, y: i32, src: u32, cov: u32) {
	index := int(y) * int(c.stride) + int(x)
	c.pixels[index] = span_ref_over(c.pixels[index], span_ref_scale(src, cov))
}

// corners_ref_fill_exact mirrors the original pre-generated overlap loop
// too (the oracle above is only for non-overlapping radii; this version
// handles the diagonal overlap branch exactly).
@(private)
corners_ref_fill_all :: proc(c: ^Canvas, r: Rect, radii: Corner_Radii, color: Color) {
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	corners := clamped_corners(r, radii)
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	x0 := bounds.x - r.x
	x_hi := x0 + bounds.w
	src := u32(color)
	corner_span :: proc(c: ^Canvas, r: Rect, y, lo, hi: i32, cx, cy: f32, rad: i32, src: u32) {
		if lo >= hi {
			return
		}
		for lx in lo ..< hi {
			cov := corners_ref_coverage(lx, y - r.y, cx, cy, rad)
			if cov > 0 {
				corners_ref_pixel(c, r.x + lx, y, src, cov)
			}
		}
	}
	overlap_span :: proc(c: ^Canvas, r: Rect, y, lo, hi: i32, lcx, lcy: f32, lrad: i32, rcx, rcy: f32, rrad: i32, src: u32) {
		if lo >= hi {
			return
		}
		for lx in lo ..< hi {
			cov := corners_ref_coverage(lx, y - r.y, lcx, lcy, lrad)
			cov = min(cov, corners_ref_coverage(lx, y - r.y, rcx, rcy, rrad))
			if cov > 0 {
				corners_ref_pixel(c, r.x + lx, y, src, cov)
			}
		}
	}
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
			corner_span(c, r, y, x0, min(left_rad, x_hi), f32(left_rad), left_cy, left_rad, src)
			mid_lo := max(x0, left_rad)
			mid_hi := min(right_start, x_hi)
			for lx in mid_lo ..< mid_hi {
				corners_ref_pixel(c, r.x + lx, y, src, 255)
			}
			corner_span(c, r, y, max(x0, right_start), x_hi, f32(r.w - right_rad), right_cy, right_rad, src)
		} else {
			corner_span(c, r, y, x0, min(right_start, x_hi), f32(left_rad), left_cy, left_rad, src)
			overlap_span(c, r, y, max(x0, right_start), min(left_rad, x_hi), f32(left_rad), left_cy, left_rad, f32(r.w - right_rad), right_cy, right_rad, src)
			corner_span(c, r, y, max(x0, left_rad), x_hi, f32(r.w - right_rad), right_cy, right_rad, src)
		}
	}
}

@(private)
corners_ref_stroke :: proc(c: ^Canvas, r: Rect, radii: Corner_Radii, width: i32, color: Color) {
	if r.w <= 0 || r.h <= 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	corners := clamped_corners(r, radii)
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	vx0 := bounds.x - r.x
	vx1 := vx0 + bounds.w
	src := u32(color)
	for y in bounds.y ..< bounds.y + bounds.h {
		spans, count := stroke_row_spans(r, corners, width, y - r.y, vx0, vx1)
		for si in 0 ..< count {
			for lx in spans.items[si][0] ..< spans.items[si][1] {
				x := r.x + lx
				sd := corners_sd(f32(x) + 0.5, f32(y) + 0.5, r, corners)
				coverage := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
				cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
				if cov > 0 {
					corners_ref_pixel(c, x, y, src, cov)
				}
			}
		}
	}
}

// test_rounded_reference_matches compares fill and stroke fast paths with
// the legacy loops across radii, widths, clips, strides and guard pixels.
@(test)
test_rounded_reference_matches :: proc(t: ^testing.T) {
	state: u32 = 0x51f15e
	GUARD :: u32(0xdeadbeef)
	radii_list := [11]Corner_Radii{
		{},
		{1, 1, 1, 1},
		{3, 3, 3, 3},
		{8, 8, 8, 8},
		{16, 16, 16, 16},
		{64, 64, 64, 64},
		{65, 65, 65, 65},
		{9999, 9999, 9999, 9999},
		{6, 0, 6, 0},
		{8, 0, 8, 0},
		{-3, 4, -1, 7},
	}
	for iter in 0 ..< 140 {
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
		clip := Rect{i32(span_rng_next(&state) % 42) - 4, i32(span_rng_next(&state) % 42) - 4, i32(span_rng_next(&state) % 40) - 3, i32(span_rng_next(&state) % 40) - 3}
		set_clip(&ca, clip)
		set_clip(&cb, clip)
		r := Rect{i32(span_rng_next(&state) % 40) - 4, i32(span_rng_next(&state) % 40) - 4, i32(span_rng_next(&state) % 40) - 2, i32(span_rng_next(&state) % 40) - 2}
		radii := radii_list[int(span_rng_next(&state) % len(radii_list))]
		if iter % 2 == 0 {
			radii = Corner_Radii{
				i32(span_rng_next(&state) % 20) - 2,
				i32(span_rng_next(&state) % 20) - 2,
				i32(span_rng_next(&state) % 20) - 2,
				i32(span_rng_next(&state) % 20) - 2,
			}
		}
		color := span_rng_next(&state)
		if iter & 1 == 0 {
			color = u32(rgba(u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state))))
		}
		if iter % 3 == 0 {
			width_px := 1 + i32(span_rng_next(&state) % 10)
			stroke_rounded_rect_corners(&ca, r, radii, width_px, Color(color))
			corners_ref_stroke(&cb, r, radii, width_px, Color(color))
		} else {
			fill_rounded_rect_corners(&ca, r, radii, Color(color))
			corners_ref_fill_all(&cb, r, radii, Color(color))
		}
		span_check_same(t, buf_a[:], buf_b[:], "rounded reference")
		for i in 0 ..< 6 {
			testing.expect_value(t, buf_a[i], GUARD)
		}
	}
	// Fixed equal-radius cases exercise the mask shortcut at the boundaries.
	fixed := [8]i32{0, 1, 2, 7, 8, 16, 64, 65}
	for rad in fixed {
		pa: [64 * 64]u32
		pb: [64 * 64]u32
		for i in 0 ..< len(pa) {
			pa[i] = span_rng_next(&state)
			pb[i] = pa[i]
		}
		ca := canvas_make(pa[:], 64, 64, 64)
		cb := canvas_make(pb[:], 64, 64, 64)
		r := Rect{3, 5, 55, 48}
		fill_rounded_rect_corners(&ca, r, corners_all(rad), Color(0x80a0c0e0))
		corners_ref_fill_all(&cb, r, corners_all(rad), Color(0x80a0c0e0))
		span_check_same(t, pa[:], pb[:], "fixed fill mask")
		stroke_rounded_rect_corners(&ca, r, corners_all(rad), 3, Color(0x40ff8000))
		corners_ref_stroke(&cb, r, corners_all(rad), 3, Color(0x40ff8000))
		span_check_same(t, pa[:], pb[:], "fixed stroke mask")
	}
}

// clamped_corners_reference is the general scaling rule on its own.
clamped_corners_reference :: proc(r: Rect, rad: i32) -> i32 {
	limited := min(max(i64(rad), 0), max(i64(r.w), i64(r.h)))
	num, den := i64(1), i64(1)
	for edge in ([2]i64{i64(r.w), i64(r.h)}) {
		if 2 * limited > edge && edge * den < num * 2 * limited {
			num, den = edge, 2 * limited
		}
	}
	return i32(limited * num / den)
}

@(test)
test_equal_radii_clamp_matches_scaling :: proc(t: ^testing.T) {
	sides := [?]i32{1, 2, 3, 4, 5, 8, 13, 24, 61, 200, 1023, max(i32) - 1, max(i32)}
	radii := [?]i32{min(i32), -1, 0, 1, 2, 3, 5, 6, 7, 12, 100, 9999, max(i32)}
	for w in sides {
		for h in sides {
			for rad in radii {
				r := Rect{0, 0, w, h}
				want := corners_all(clamped_corners_reference(r, rad))
				testing.expect_value(t, clamped_corners(r, corners_all(rad)), want)
			}
		}
	}
}
