// Cached 9-slice A8 Gaussian drop shadows for onaz:gfx/canvas.
//
// Keeps a fixed 16-slot static BSS cache (~38 KiB, zero heap allocs)
// of separable Gaussian corner and edge masks for rounded rectangles,
// or of the whole mask of a shadow too small to slice. Oversized
// radii/blurs and transformed draws fall back to a zero-allocation
// exact separable Gaussian pass.
package canvas

import "base:intrinsics"
import "core:math"
import "core:simd"
import "core:sync"

SHADOW_CACHE_SLOTS :: 16
SHADOW_MAX_BLUR_R :: 24
SHADOW_MAX_CACHE_R :: 24
SHADOW_MAX_PATCH :: 48

// SHADOW_MAX_REACH is the farthest a shadow spreads past its box in
// pixels (3 sigma): a 28px design blur at 200% fits.
SHADOW_MAX_REACH :: 96

@(private)
Shadow_Key :: struct {
	rad, blur, blur_r, patch: i32,
	// box is the casting box of a whole mask; zero for a 9-slice.
	box_w, box_h: i32,
}

@(private)
shadow_masks: [SHADOW_CACHE_SLOTS][SHADOW_MAX_PATCH * SHADOW_MAX_PATCH]u8
@(private)
shadow_edges: [SHADOW_CACHE_SLOTS][SHADOW_MAX_PATCH]u8
@(private)
shadow_keys: [SHADOW_CACHE_SLOTS]Shadow_Key
@(private)
shadow_slot_valid: [SHADOW_CACHE_SLOTS]bool

// Relaxed atomic LRU hint timestamps. Safe because they only guide
// victim choice under exclusive shadow_cache_rw and never guard data.
@(private)
shadow_cache_tick: u64
@(private)
shadow_slot_ticks: [SHADOW_CACHE_SLOTS]u64
@(private)
shadow_cache_rw: sync.RW_Mutex

// shadow_blur_radius computes Gaussian sigma and 3-sigma kernel radius.
@(private)
shadow_blur_radius :: #force_inline proc(blur: i32) -> (sigma: f32, blur_r: i32) {
	sigma = f32(blur) * 0.5
	r_f := math.ceil(3.0 * sigma)
	if r_f > f32(SHADOW_MAX_REACH) {
		return f32(SHADOW_MAX_REACH) / 3.0, SHADOW_MAX_REACH
	}
	return sigma, max(i32(1), i32(r_f))
}

// shadow_gauss_kernel fills normalized 1D Gaussian weights and CDF.
@(private)
shadow_gauss_kernel :: proc(sigma: f32, blur_r: i32, kernel, cdf: []f32) {
	inv_2s2 := 1.0 / (2.0 * sigma * sigma)
	sum: f32
	for d in -blur_r ..= blur_r {
		w := math.exp(-f32(d * d) * inv_2s2)
		kernel[d + blur_r] = w
		sum += w
	}
	inv_sum := 1.0 / sum
	acc: f32
	for i in 0 ..< 2 * blur_r + 1 {
		v := kernel[i] * inv_sum
		kernel[i] = v
		acc += v
		cdf[i] = acc
	}
}

// shadow_cdf_interval sums kernel weights for src coords in [a, b).
@(private)
shadow_cdf_interval :: #force_inline proc(cdf: []f32, blur_r: i32, pos, a, b: i64) -> f32 {
	win_lo := pos - i64(blur_r)
	lo := max(a, win_lo)
	hi := min(b, pos + i64(blur_r) + 1)
	if lo >= hi {
		return 0
	}
	i0 := int(lo - win_lo)
	i1 := int(hi - win_lo) - 1
	return cdf[i1] if i0 == 0 else cdf[i1] - cdf[i0 - 1]
}

// shadow_touch_slot updates a slot's relaxed LRU tick on cache hits.
@(private)
shadow_touch_slot :: #force_inline proc(idx: int) {
	cur := intrinsics.atomic_load_explicit(&shadow_cache_tick, .Relaxed)
	if intrinsics.atomic_load_explicit(&shadow_slot_ticks[idx], .Relaxed) != cur {
		next := intrinsics.atomic_add_explicit(&shadow_cache_tick, 1, .Relaxed) + 1
		intrinsics.atomic_store_explicit(&shadow_slot_ticks[idx], next, .Relaxed)
	}
}

// shadow_find_slot searches the 16-slot directory for key.
@(private)
shadow_find_slot :: proc(key: Shadow_Key) -> int {
	for i in 0 ..< SHADOW_CACHE_SLOTS {
		if shadow_slot_valid[i] && shadow_keys[i] == key {
			return i
		}
	}
	return -1
}

// shadow_build_slot populates one corner patch and 1D edge profile.
// Caller must hold shadow_cache_rw exclusively.
@(private)
shadow_build_slot :: proc(idx: int, key: Shadow_Key, sigma: f32) {
	if key.box_w > 0 {
		shadow_build_whole(idx, key, sigma)
		return
	}
	rad, blur_r, patch := key.rad, key.blur_r, key.patch
	kernel: [2 * SHADOW_MAX_BLUR_R + 1]f32
	cdf: [2 * SHADOW_MAX_BLUR_R + 1]f32
	shadow_gauss_kernel(sigma, blur_r, kernel[:], cdf[:])
	edge_h: [SHADOW_MAX_PATCH]f32
	edge := &shadow_edges[idx]
	br64, rad64, radf, p := i64(blur_r), i64(rad), f32(rad), int(patch)
	for i in 0 ..< patch {
		v := shadow_cdf_interval(cdf[:], blur_r, i64(i), br64, i64(i) + br64 + 1)
		edge_h[i] = v
		edge[i] = u8(clamp(v, 0, 1) * 255.0 + 0.5)
	}
	horiz: [SHADOW_MAX_PATCH * SHADOW_MAX_PATCH]f32
	arc_cov: [SHADOW_MAX_CACHE_R]f32
	for y in i32(0) ..< patch {
		row_off := int(y) * p
		if y < blur_r {
			continue
		}
		if y >= blur_r + rad {
			for x in 0 ..< p {
				horiz[row_off + x] = edge_h[x]
			}
			continue
		}
		for lx in i32(0) ..< rad {
			arc_cov[lx] = f32(corner_coverage(lx, y - blur_r, radf, radf, rad)) / 255.0
		}
		for x in i32(0) ..< patch {
			sum := shadow_cdf_interval(cdf[:], blur_r, i64(x), br64 + rad64, i64(x) + br64 + 1)
			t0, t1 := max(br64, i64(x) - br64), min(br64 + rad64, i64(x) + br64 + 1)
			for tx := t0; tx < t1; tx += 1 {
				sum += kernel[int(tx - i64(x) + br64)] * arc_cov[int(tx - br64)]
			}
			horiz[row_off + int(x)] = sum
		}
	}
	mask := &shadow_masks[idx]
	for y in i32(0) ..< patch {
		dst_off := int(y) * p
		t0, t1 := max(br64, i64(y) - br64), min(i64(patch), i64(y) + br64 + 1)
		for x in 0 ..< p {
			sum: f32
			for ty := t0; ty < t1; ty += 1 {
				sum += kernel[int(ty - i64(y) + br64)] * horiz[int(ty) * p + x]
			}
			if i64(y) + br64 + 1 > i64(patch) {
				sum += edge_h[x] * shadow_cdf_interval(cdf[:], blur_r, i64(y), i64(patch), i64(y) + br64 + 1)
			}
			mask[dst_off + x] = u8(clamp(sum, 0, 1) * 255.0 + 0.5)
		}
	}
	shadow_publish_slot(idx, key)
}

// shadow_publish_slot records key as the content of a built slot.
// Caller must hold shadow_cache_rw exclusively.
@(private)
shadow_publish_slot :: proc(idx: int, key: Shadow_Key) {
	shadow_keys[idx] = key
	shadow_slot_valid[idx] = true
	next := intrinsics.atomic_add_explicit(&shadow_cache_tick, 1, .Relaxed) + 1
	intrinsics.atomic_store_explicit(&shadow_slot_ticks[idx], next, .Relaxed)
}

// shadow_draw_whole composites the clipped rows of a whole mask whose
// top-left is (ox, oy) and whose rows are ow bytes.
@(private)
shadow_draw_whole :: proc(c: ^Canvas, idx: int, ox, oy, ow: i64, vx0, vy0, vx1, vy1: i32, color: Color, fast: bool) {
	use_avx2 := false
	if fast {
		when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
			use_avx2 = span_cpu_has_avx2()
		}
	}
	mask := &shadow_masks[idx]
	lx, w := int(i64(vx0) - ox), int(vx1 - vx0)
	for y in vy0 ..< vy1 {
		row := int(i64(y) - oy) * int(ow)
		shadow_blend_mask_span(c, vx0, y, mask[row + lx:][:w], color, fast, use_avx2)
	}
}

// shadow_acquire_slot returns a cached slot index while holding
// shadow_cache_rw as a shared reader. Caller must unlock afterwards.
@(private)
shadow_acquire_slot :: proc(key: Shadow_Key, sigma: f32) -> int {
	sync.rw_mutex_shared_lock(&shadow_cache_rw)
	if idx := shadow_find_slot(key); idx >= 0 {
		shadow_touch_slot(idx)
		return idx
	}
	sync.rw_mutex_shared_unlock(&shadow_cache_rw)
	sync.rw_mutex_lock(&shadow_cache_rw)
	if shadow_find_slot(key) < 0 {
		victim, oldest := 0, max(u64)
		for i in 0 ..< SHADOW_CACHE_SLOTS {
			if !shadow_slot_valid[i] {
				victim = i
				break
			}
			if t := intrinsics.atomic_load_explicit(&shadow_slot_ticks[i], .Relaxed); t < oldest {
				oldest, victim = t, i
			}
		}
		shadow_build_slot(victim, key, sigma)
	}
	sync.rw_mutex_unlock(&shadow_cache_rw)
	sync.rw_mutex_shared_lock(&shadow_cache_rw)
	if idx := shadow_find_slot(key); idx >= 0 {
		shadow_touch_slot(idx)
		return idx
	}
	sync.rw_mutex_shared_unlock(&shadow_cache_rw)
	return -1
}

// shadow_blend_mask_span composites one mask row in fast or slow mode.
@(private)
shadow_blend_mask_span :: #force_inline proc(c: ^Canvas, x, y: i32, mask: []u8, color: Color, fast, use_avx2: bool) {
	if len(mask) == 0 {
		return
	}
	if fast {
		dst := c.pixels[int(y) * int(c.stride) + int(x):][:len(mask)]
		span_blend_mask_avx(dst, mask, color, use_avx2)
		return
	}
	for i in 0 ..< len(mask) {
		if cov := u32(mask[i]); cov > 0 {
			_ = composite_pixel(c, x + i32(i), y, u32(color), cov)
		}
	}
}

// shadow_blend_const_span composites a uniform-coverage row span.
@(private)
shadow_blend_const_span :: #force_inline proc(c: ^Canvas, x, y, w: i32, color: Color, cov: u32, fast: bool) {
	if w <= 0 || cov == 0 {
		return
	}
	if fast {
		src := u32(color) if cov == 255 else scale(u32(color), cov)
		a := src >> 24
		if a == 0 {
			return
		}
		dst := c.pixels[int(y) * int(c.stride) + int(x):][:int(w)]
		if a == 255 {
			span_fill_solid(dst, src)
		} else {
			span_fill_over(dst, src)
		}
		return
	}
	for dx in 0 ..< w {
		_ = composite_pixel(c, x + dx, y, u32(color), cov)
	}
}

// shadow_draw_9slice renders one cached slot across the clipped bbox.
@(private)
shadow_draw_9slice :: proc(c: ^Canvas, idx: int, patch: i32, ox, oy, ow, oh: i64, vx0, vy0, vx1, vy1: i32, color: Color, fast: bool) {
	p64, p := i64(patch), int(patch)
	mask, edge := &shadow_masks[idx], &shadow_edges[idx]
	edge_rev: [SHADOW_MAX_PATCH]u8
	for i in 0 ..< p {
		edge_rev[i] = edge[p - 1 - i]
	}
	use_avx2 := false
	if fast {
		when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
			use_avx2 = span_cpu_has_avx2()
		}
	}
	left_end := min(i64(vx1), ox + p64)
	right_start := max(i64(vx0), ox + ow - p64)
	mid_lo, mid_hi := max(i64(vx0), ox + p64), min(i64(vx1), ox + ow - p64)
	rev_buf: [SHADOW_MAX_PATCH]u8
	for y in vy0 ..< vy1 {
		ly := i64(y) - oy
		if ly < p64 || ly >= oh - p64 {
			my := int(ly) if ly < p64 else int(oh - 1 - ly)
			row_off := my * p
			if i64(vx0) < left_end {
				lx0, w := int(i64(vx0) - ox), int(left_end - i64(vx0))
				shadow_blend_mask_span(c, vx0, y, mask[row_off + lx0:][:w], color, fast, use_avx2)
			}
			if mid_lo < mid_hi {
				shadow_blend_const_span(c, i32(mid_lo), y, i32(mid_hi - mid_lo), color, u32(edge[my]), fast)
			}
			if right_start < i64(vx1) {
				w, rx0 := int(i64(vx1) - right_start), int(ox + ow - 1 - right_start)
				for i in 0 ..< w {
					rev_buf[i] = mask[row_off + rx0 - i]
				}
				shadow_blend_mask_span(c, i32(right_start), y, rev_buf[:w], color, fast, use_avx2)
			}
		} else {
			if i64(vx0) < left_end {
				lx0, w := int(i64(vx0) - ox), int(left_end - i64(vx0))
				shadow_blend_mask_span(c, vx0, y, edge[lx0:][:w], color, fast, use_avx2)
			}
			if mid_lo < mid_hi {
				shadow_blend_const_span(c, i32(mid_lo), y, i32(mid_hi - mid_lo), color, 255, fast)
			}
			if right_start < i64(vx1) {
				rx0, w := int(right_start - (ox + ow - p64)), int(i64(vx1) - right_start)
				shadow_blend_mask_span(c, i32(right_start), y, edge_rev[rx0:][:w], color, fast, use_avx2)
			}
		}
	}
}

// shadow_build_whole fills a slot with the exact mask of a small box.
// Caller must hold shadow_cache_rw exclusively.
@(private)
shadow_build_whole :: proc(idx: int, key: Shadow_Key, sigma: f32) {
	kernel: [2 * SHADOW_MAX_BLUR_R + 1]f32
	cdf: [2 * SHADOW_MAX_BLUR_R + 1]f32
	shadow_gauss_kernel(sigma, key.blur_r, kernel[:], cdf[:])
	sw, sh, br := i64(key.box_w), i64(key.box_h), i64(key.blur_r)
	ow, oh := sw + 2 * br, sh + 2 * br
	mask := &shadow_masks[idx]
	for y in 0 ..< oh {
		for x in 0 ..< ow {
			mask[int(y * ow + x)] = u8(shadow_eval_point(x - br, y - br, sw, sh, key.rad, key.blur_r, kernel[:], cdf[:]))
		}
	}
	shadow_publish_slot(idx, key)
}

// shadow_h_cov_corner evaluates horizontal Gaussian blur of one corner row.
@(private)
shadow_h_cov_corner :: proc(x, sw: i64, ry, rad, blur_r: i32, kernel, cdf: []f32) -> f32 {
	br64, rad64, radf := i64(blur_r), i64(rad), f32(rad)
	sum := shadow_cdf_interval(cdf, blur_r, x, rad64, sw - rad64)
	for tx := max(i64(0), x - br64); tx < min(rad64, x + br64 + 1); tx += 1 {
		sum += kernel[int(tx - x + br64)] * f32(corner_coverage(i32(tx), ry, radf, radf, rad)) / 255.0
	}
	for tx := max(sw - rad64, x - br64); tx < min(sw, x + br64 + 1); tx += 1 {
		sum += kernel[int(tx - x + br64)] * f32(corner_coverage(i32(sw - 1 - tx), ry, radf, radf, rad)) / 255.0
	}
	return sum
}

// shadow_eval_point computes exact separable Gaussian coverage at (rx, ry).
@(private)
shadow_eval_point :: proc(rx, ry, sw, sh: i64, rad, blur_r: i32, kernel, cdf: []f32) -> u32 {
	br64, rad64 := i64(blur_r), i64(rad)
	sum := shadow_cdf_interval(cdf, blur_r, rx, 0, sw) * shadow_cdf_interval(cdf, blur_r, ry, rad64, sh - rad64)
	if rad > 0 {
		for ty := max(i64(0), ry - br64); ty < min(rad64, ry + br64 + 1); ty += 1 {
			sum += kernel[int(ty - ry + br64)] * shadow_h_cov_corner(rx, sw, i32(ty), rad, blur_r, kernel, cdf)
		}
		for ty := max(sh - rad64, ry - br64); ty < min(sh, ry + br64 + 1); ty += 1 {
			sum += kernel[int(ty - ry + br64)] * shadow_h_cov_corner(rx, sw, i32(sh - 1 - ty), rad, blur_r, kernel, cdf)
		}
	}
	return u32(clamp(sum, 0, 1) * 255.0 + 0.5)
}

// shadow_draw_fallback renders shadows without the 9-slice cache using
// zero heap allocations (small boxes, oversized blur/rad, transforms).
@(private)
shadow_draw_fallback :: proc(c: ^Canvas, sx, sy, sw, sh: i64, rad, blur_r: i32, sigma: f32, color: Color, clip: Rect, fast, is_identity: bool) {
	kernel: [2 * SHADOW_MAX_REACH + 1]f32
	cdf: [2 * SHADOW_MAX_REACH + 1]f32
	shadow_gauss_kernel(sigma, blur_r, kernel[:], cdf[:])
	src, br64 := u32(color), i64(blur_r)
	if is_identity {
		x0, y0 := max(sx - br64, i64(clip.x)), max(sy - br64, i64(clip.y))
		x1, y1 := min(sx + sw + br64, i64(clip.x) + i64(clip.w)), min(sy + sh + br64, i64(clip.y) + i64(clip.h))
		if x0 >= x1 || y0 >= y1 {
			return
		}
		for y in i32(y0) ..< i32(y1) {
			ry := i64(y) - sy
			for x in i32(x0) ..< i32(x1) {
				cov := shadow_eval_point(i64(x) - sx, ry, sw, sh, rad, blur_r, kernel[:], cdf[:])
				if cov == 0 {
					continue
				}
				if fast {
					fast_cov_pixel(c, x, y, src, cov)
				} else {
					_ = composite_pixel(c, x, y, src, cov)
				}
			}
		}
		return
	}
	inv, ok := transform_invert(canvas_current_transform(c))
	if !ok {
		return
	}
	for y in clip.y ..< clip.y + clip.h {
		for x in clip.x ..< clip.x + clip.w {
			up := transform_apply(inv, {f32(x) + 0.5, f32(y) + 0.5})
			rx, ry := i64(math.floor(up[0])) - sx, i64(math.floor(up[1])) - sy
			if rx < -br64 || rx >= sw + br64 || ry < -br64 || ry >= sh + br64 {
				continue
			}
			if cov := shadow_eval_point(rx, ry, sw, sh, rad, blur_r, kernel[:], cdf[:]); cov > 0 {
				_ = composite_pixel(c, x, y, src, cov)
			}
		}
	}
}

// fill_shadow composites a rounded-rect drop shadow expanded by spread
// and shifted by (offset_x, offset_y). Zero allocations on all paths.
fill_shadow :: proc(c: ^Canvas, r: Rect, radius, blur, offset_x, offset_y: i32, color: Color, spread: i32 = 0) {
	if c == nil || c.width <= 0 || c.height <= 0 || c.stride < c.width {
		return
	}
	if i64(len(c.pixels)) < i64(c.stride) * i64(c.height) || u32(color) >> 24 == 0 {
		return
	}
	sx, sy := i64(r.x) + i64(offset_x) - i64(spread), i64(r.y) + i64(offset_y) - i64(spread)
	sw, sh := i64(r.w) + 2 * i64(spread), i64(r.h) + 2 * i64(spread)
	if sw <= 0 || sh <= 0 {
		return
	}
	if blur <= 0 {
		if sx >= i64(min(i32)) && sx <= i64(max(i32)) && sy >= i64(min(i32)) && sy <= i64(max(i32)) &&
		   sw <= i64(max(i32)) && sh <= i64(max(i32)) {
			fill_rounded_rect(c, {i32(sx), i32(sy), i32(sw), i32(sh)}, radius, color)
		}
		return
	}
	clip := intersect(c.clip, {0, 0, c.width, c.height})
	if clip.w == 0 || clip.h == 0 {
		return
	}
	sigma, blur_r := shadow_blur_radius(blur)
	br64 := i64(blur_r)
	ox, oy, ow, oh := sx - br64, sy - br64, sw + 2 * br64, sh + 2 * br64
	rad := i32(clamp(i64(radius), 0, min(sw, sh) / 2))
	if !transform_is_identity(canvas_current_transform(c)) {
		shadow_draw_fallback(c, sx, sy, sw, sh, rad, blur_r, sigma, color, clip, false, false)
		return
	}
	vx0, vy0 := max(ox, i64(clip.x)), max(oy, i64(clip.y))
	vx1, vy1 := min(ox + ow, i64(clip.x) + i64(clip.w)), min(oy + oh, i64(clip.y) + i64(clip.h))
	if vx0 >= vx1 || vy0 >= vy1 {
		return
	}
	fast := canvas_compositing_is_default(c)
	patch := rad + 2 * blur_r
	if rad <= SHADOW_MAX_CACHE_R && blur_r <= SHADOW_MAX_BLUR_R && patch <= SHADOW_MAX_PATCH &&
	   ow >= 2 * i64(patch) && oh >= 2 * i64(patch) {
		key := Shadow_Key{rad = rad, blur = blur, blur_r = blur_r, patch = patch}
		if idx := shadow_acquire_slot(key, sigma); idx >= 0 {
			shadow_draw_9slice(c, idx, patch, ox, oy, ow, oh, i32(vx0), i32(vy0), i32(vx1), i32(vy1), color, fast)
			sync.rw_mutex_shared_unlock(&shadow_cache_rw)
			return
		}
	}
	// Too small to slice, small enough to keep whole in one slot.
	if blur_r <= SHADOW_MAX_BLUR_R && ow <= SHADOW_MAX_PATCH * SHADOW_MAX_PATCH &&
	   oh <= SHADOW_MAX_PATCH * SHADOW_MAX_PATCH && ow * oh <= SHADOW_MAX_PATCH * SHADOW_MAX_PATCH {
		key := Shadow_Key{rad = rad, blur = blur, blur_r = blur_r, box_w = i32(sw), box_h = i32(sh)}
		if idx := shadow_acquire_slot(key, sigma); idx >= 0 {
			shadow_draw_whole(c, idx, ox, oy, ow, i32(vx0), i32(vy0), i32(vx1), i32(vy1), color, fast)
			sync.rw_mutex_shared_unlock(&shadow_cache_rw)
			return
		}
	}
	// A blur the cache cannot hold, wide next to the corner.
	if blur_r > SHADOW_MAX_BLUR_R && f32(rad) <= sigma {
		shadow_draw_wide(c, sx, sy, sw, sh, rad, blur_r, sigma, color, clip, fast)
		return
	}
	shadow_draw_fallback(c, sx, sy, sw, sh, rad, blur_r, sigma, color, clip, fast, true)
}
