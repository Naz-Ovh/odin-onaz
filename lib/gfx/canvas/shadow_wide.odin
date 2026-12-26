// Shadows whose blur is wider than the mask cache holds. When the blur
// is also wide next to the corner radius, a rounded-rect shadow is very
// nearly the rectangle's shadow (a product of two edge curves) less the
// four missing corner slivers, each taken as a point at its centroid.
// Both terms are separable, so no 2D mask is needed.
package canvas

import "core:math"
import "core:simd"

// The sliver of a square corner outside its quarter circle: its area
// over r*r, and its centroid's distance from each edge over r.
@(private = "file")
SLIVER_AREA :: 1 - math.PI / 4
@(private = "file")
SLIVER_CENTROID :: (10 - 3 * math.PI) / (12 - 3 * math.PI)

// Shadow_Axis is one axis of the shadow from the outer edge inwards;
// the other side mirrors it. Pixels past n are fully covered.
@(private = "file")
Shadow_Axis :: struct {
	full, sliver: [2 * SHADOW_MAX_REACH]f32,
	n:            i64,
}

// shadow_axis_fill computes one axis of a box size pixels long. weight
// scales the sliver term; the other axis takes 1.
@(private = "file")
shadow_axis_fill :: proc(axis: ^Shadow_Axis, cdf: []f32, blur_r: i32, sigma: f32, size: i64, rad, weight: f32) {
	br := i64(blur_r)
	axis.n = min(2 * br, (size + 2 * br + 1) / 2)
	near := SLIVER_CENTROID * rad
	far := f32(size) - near
	inv_2s2 := 1 / (2 * sigma * sigma)
	peak := weight / (sigma * math.sqrt(f32(2 * math.PI)))
	for i in 0 ..< axis.n {
		axis.full[i] = shadow_cdf_interval(cdf, blur_r, i - br, 0, size)
		at := f32(i - br) + 0.5
		a, b := at - near, at - far
		axis.sliver[i] = peak * (math.exp(-a * a * inv_2s2) + math.exp(-b * b * inv_2s2))
	}
}

// shadow_draw_wide composites the shadow of a sw by sh box at (sx, sy)
// with corner radius rad, without allocating.
@(private)
shadow_draw_wide :: proc(c: ^Canvas, sx, sy, sw, sh: i64, rad, blur_r: i32, sigma: f32, color: Color, clip: Rect, fast: bool) {
	br := i64(blur_r)
	ox, oy, ow, oh := sx - br, sy - br, sw + 2 * br, sh + 2 * br
	vx0, vy0 := max(ox, i64(clip.x)), max(oy, i64(clip.y))
	vx1, vy1 := min(ox + ow, i64(clip.x) + i64(clip.w)), min(oy + oh, i64(clip.y) + i64(clip.h))
	if vx0 >= vx1 || vy0 >= vy1 {
		return
	}
	kernel: [2 * SHADOW_MAX_REACH + 1]f32
	cdf: [2 * SHADOW_MAX_REACH + 1]f32
	shadow_gauss_kernel(sigma, blur_r, kernel[:], cdf[:])
	across, down: Shadow_Axis
	shadow_axis_fill(&across, cdf[:], blur_r, sigma, sw, f32(rad), SLIVER_AREA * f32(rad) * f32(rad))
	shadow_axis_fill(&down, cdf[:], blur_r, sigma, sh, f32(rad), 1)
	nx := across.n
	// Columns of the two ramps; the right one gives up the shared middle
	// column of a narrow box.
	left, right := nx, min(nx, ow - nx)
	use_avx2 := false
	if fast {
		when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
			use_avx2 = span_cpu_has_avx2()
		}
	}
	ramp, mirrored: [2 * SHADOW_MAX_REACH]u8
	built := i64(-1)
	for y in i32(vy0) ..< i32(vy1) {
		from_edge := min(min(i64(y) - oy, oy + oh - 1 - i64(y)), down.n)
		row, sliver := f32(1), f32(0)
		if from_edge < down.n {
			row, sliver = down.full[from_edge], down.sliver[from_edge]
		}
		// Middle rows share one ramp.
		if from_edge != built {
			// Measured hot: the checks keep LLVM from vectorizing.
			// nx <= 2 * SHADOW_MAX_REACH, the length of all four arrays.
			#no_bounds_check for i in 0 ..< nx {
				ramp[i] = u8(clamp(across.full[i] * row - across.sliver[i] * sliver, 0, 1) * 255.0 + 0.5)
			}
			#no_bounds_check for i in 0 ..< right {
				mirrored[i] = ramp[right - 1 - i]
			}
			built = from_edge
		}
		if x0, x1 := vx0, min(vx1, ox + left); x0 < x1 {
			shadow_blend_mask_span(c, i32(x0), y, ramp[x0 - ox:x1 - ox], color, fast, use_avx2)
		}
		if x0, x1 := max(vx0, ox + left), min(vx1, ox + ow - right); x0 < x1 {
			shadow_blend_const_span(c, i32(x0), y, i32(x1 - x0), color, u32(clamp(row, 0, 1) * 255.0 + 0.5), fast)
		}
		if x0, x1 := max(vx0, ox + ow - right), vx1; x0 < x1 {
			start := ox + ow - right
			shadow_blend_mask_span(c, i32(x0), y, mirrored[x0 - start:x1 - start], color, fast, use_avx2)
		}
	}
}
