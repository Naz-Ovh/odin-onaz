// Tests for cached 9-slice A8 Gaussian drop shadows.
#+build !js
#+private
package canvas

import "core:math"
import "core:mem"
import "core:testing"

// shadow_ref_brute runs a brute-force separable 2D Gaussian blur over
// the rounded-rect coverage buffer for reference comparison.
shadow_ref_brute :: proc(c: ^Canvas, r: Rect, radius, blur, ox, oy: i32, color: Color, spread: i32 = 0) {
	if u32(color) >> 24 == 0 {
		return
	}
	sr := Rect{r.x + ox - spread, r.y + oy - spread, r.w + 2 * spread, r.h + 2 * spread}
	if sr.w <= 0 || sr.h <= 0 {
		return
	}
	if blur <= 0 {
		fill_rounded_rect(c, sr, radius, color)
		return
	}
	sigma, blur_r := shadow_blur_radius(blur)
	ow := int(sr.w + 2 * blur_r)
	oh := int(sr.h + 2 * blur_r)
	rad := clamp(radius, 0, min(sr.w, sr.h) / 2)
	klen := int(2 * blur_r + 1)
	kernel := make([]f32, klen)
	defer delete(kernel)
	inv_2s2 := 1.0 / (2.0 * sigma * sigma)
	sum: f32
	for d in -blur_r ..= blur_r {
		w := math.exp(-f32(d * d) * inv_2s2)
		kernel[int(d + blur_r)] = w
		sum += w
	}
	for i in 0 ..< klen {
		kernel[i] /= sum
	}
	raw := make([]f32, ow * oh)
	defer delete(raw)
	horiz := make([]f32, ow * oh)
	defer delete(horiz)
	br := int(blur_r)
	sw := int(sr.w)
	sh := int(sr.h)
	rf := f32(rad)
	for ly in 0 ..< sh {
		for lx in 0 ..< sw {
			cov: u32 = 255
			if rad > 0 {
				if lx < int(rad) && ly < int(rad) {
					cov = corner_coverage(i32(lx), i32(ly), rf, rf, rad)
				} else if lx >= sw - int(rad) && ly < int(rad) {
					cov = corner_coverage(i32(lx), i32(ly), f32(sw - int(rad)), rf, rad)
				} else if lx < int(rad) && ly >= sh - int(rad) {
					cov = corner_coverage(i32(lx), i32(ly), rf, f32(sh - int(rad)), rad)
				} else if lx >= sw - int(rad) && ly >= sh - int(rad) {
					cov = corner_coverage(i32(lx), i32(ly), f32(sw - int(rad)), f32(sh - int(rad)), rad)
				}
			}
			raw[(ly + br) * ow + (lx + br)] = f32(cov) / 255.0
		}
	}
	for y in 0 ..< oh {
		for x in 0 ..< ow {
			acc: f32
			for d in -br ..= br {
				sx := x + d
				if sx >= 0 && sx < ow {
					acc += kernel[d + br] * raw[y * ow + sx]
				}
			}
			horiz[y * ow + x] = acc
		}
	}
	clip := intersect(c.clip, {0, 0, c.width, c.height})
	fast := canvas_compositing_is_default(c)
	ox_pos := sr.x - blur_r
	oy_pos := sr.y - blur_r
	for y in 0 ..< oh {
		py := oy_pos + i32(y)
		if py < clip.y || py >= clip.y + clip.h {
			continue
		}
		for x in 0 ..< ow {
			px := ox_pos + i32(x)
			if px < clip.x || px >= clip.x + clip.w {
				continue
			}
			acc: f32
			for d in -br ..= br {
				sy := y + d
				if sy >= 0 && sy < oh {
					acc += kernel[d + br] * horiz[sy * ow + x]
				}
			}
			cov := u32(clamp(acc, 0, 1) * 255.0 + 0.5)
			if cov == 0 {
				continue
			}
			if fast {
				fast_cov_pixel(c, px, py, u32(color), cov)
			} else {
				_ = composite_pixel(c, px, py, u32(color), cov)
			}
		}
	}
}

shadow_expect_max_diff :: proc(t: ^testing.T, got, want: []u32, max_diff: i32, label: string) {
	testing.expect_value(t, len(got), len(want))
	worst: i32
	for i in 0 ..< len(got) {
		a := got[i]
		b := want[i]
		for shift in ([4]u32{24, 16, 8, 0}) {
			da := i32((a >> shift) & 255)
			db := i32((b >> shift) & 255)
			diff := abs(da - db)
			if diff > worst {
				worst = diff
			}
		}
	}
	if worst > max_diff {
		testing.expectf(t, false, "%s: max channel diff %d > %d", label, worst, max_diff)
	}
}

@(test)
test_shadow_matches_reference :: proc(t: ^testing.T) {
	Case :: struct {
		label:  string,
		r:      Rect,
		radius: i32,
		blur:   i32,
		ox, oy: i32,
		spread: i32,
		color:  Color,
		clip:   Rect,
	}
	cases := []Case{
		{"cached basic", {40, 40, 110, 90}, 8, 8, 0, 4, 0, rgba(0, 0, 0, 128), {0, 0, 200, 180}},
		{"cached sharp", {30, 30, 120, 100}, 0, 6, 3, -2, 0, rgba(10, 20, 30, 255), {0, 0, 200, 180}},
		{"cached large rad", {30, 30, 120, 110}, 24, 8, -4, 5, 0, rgba(200, 50, 20, 180), {0, 0, 200, 180}},
		{"cached spread pos", {40, 40, 90, 90}, 6, 6, 2, 2, 8, rgba(0, 0, 0, 140), {0, 0, 200, 180}},
		{"cached spread neg", {40, 40, 120, 120}, 6, 6, 0, 0, -6, rgba(0, 0, 0, 140), {0, 0, 200, 180}},
		{"cached clipped corner", {10, 10, 110, 100}, 10, 6, -15, -12, 0, rgba(0, 0, 0, 200), {15, 20, 90, 75}},
		{"cached clipped inner", {30, 30, 120, 110}, 8, 8, 0, 0, 0, rgba(40, 80, 160, 110), {45, 50, 60, 55}},
		{"small box", {50, 50, 12, 8}, 3, 6, 1, 2, 0, rgba(0, 0, 0, 150), {0, 0, 200, 180}},
		{"tiny 1x1", {50, 50, 1, 1}, 5, 4, 0, 0, 0, rgba(0, 0, 0, 255), {0, 0, 200, 180}},
		{"fallback big patch", {40, 40, 110, 100}, 16, 14, 0, 0, 0, rgba(0, 0, 0, 128), {0, 0, 200, 180}},
		{"fallback big blur", {50, 50, 90, 80}, 8, 20, 0, 0, 0, rgba(0, 0, 0, 120), {0, 0, 200, 180}},
		{"fallback big rad", {40, 40, 110, 110}, 30, 6, 0, 0, 0, rgba(30, 60, 90, 160), {0, 0, 200, 180}},
	}
	w, h: i32 = 200, 180
	stride := w + 7
	got := make([]u32, int(stride) * int(h))
	defer delete(got)
	want := make([]u32, len(got))
	defer delete(want)
	bg := rgba(240, 242, 245, 255)
	for tc in cases {
		cg := canvas_make(got, w, h, stride)
		cw := canvas_make(want, w, h, stride)
		clear(&cg, bg)
		clear(&cw, bg)
		set_clip(&cg, tc.clip)
		set_clip(&cw, tc.clip)
		fill_shadow(&cg, tc.r, tc.radius, tc.blur, tc.ox, tc.oy, tc.color, tc.spread)
		shadow_ref_brute(&cw, tc.r, tc.radius, tc.blur, tc.ox, tc.oy, tc.color, tc.spread)
		shadow_expect_max_diff(t, got, want, 1, tc.label)
	}
}

@(test)
test_shadow_noop_and_zero_blur :: proc(t: ^testing.T) {
	w, h: i32 = 64, 64
	got := make([]u32, int(w * h))
	defer delete(got)
	want := make([]u32, len(got))
	defer delete(want)
	bg := rgba(20, 30, 40, 255)
	cg := canvas_make(got, w, h, w)
	cw := canvas_make(want, w, h, w)
	clear(&cg, bg)
	clear(&cw, bg)
	// blur <= 0 delegates to fill_rounded_rect with offset and spread.
	fill_shadow(&cg, {10, 12, 20, 24}, 5, 0, 3, -2, rgba(200, 100, 50, 180), 4)
	fill_rounded_rect(&cw, {9, 6, 28, 32}, 5, rgba(200, 100, 50, 180))
	span_check_same(t, got, want, "shadow blur=0")
	clear(&cg, bg)
	clear(&cw, bg)
	fill_shadow(&cg, {10, 12, 20, 24}, 5, -3, 3, -2, rgba(200, 100, 50, 180), -2)
	fill_rounded_rect(&cw, {15, 12, 16, 20}, 5, rgba(200, 100, 50, 180))
	span_check_same(t, got, want, "shadow blur<0")
	// No-op cases: alpha==0, collapsed spread, fully clipped.
	clear(&cg, bg)
	clear(&cw, bg)
	fill_shadow(&cg, {10, 10, 20, 20}, 4, 6, 0, 0, rgba(255, 0, 0, 0))
	fill_shadow(&cg, {10, 10, 10, 10}, 4, 6, 0, 0, rgba(255, 0, 0, 255), -5)
	fill_shadow(&cg, {10, 10, 10, 10}, 4, 6, 0, 0, rgba(255, 0, 0, 255), -8)
	fill_shadow(&cg, {200, 200, 20, 20}, 4, 6, 0, 0, rgba(255, 0, 0, 255))
	set_clip(&cg, {0, 0, 5, 5})
	fill_shadow(&cg, {30, 30, 20, 20}, 4, 6, 0, 0, rgba(255, 0, 0, 255))
	span_check_same(t, got, want, "shadow noops")
}

@(test)
test_shadow_compositing_and_transform :: proc(t: ^testing.T) {
	w, h: i32 = 160, 160
	got := make([]u32, int(w * h))
	defer delete(got)
	want := make([]u32, len(got))
	defer delete(want)
	bg := rgba(210, 220, 230, 255)
	// Non-default blend mode and global alpha on cached path.
	cg := canvas_make(got, w, h, w)
	cw := canvas_make(want, w, h, w)
	clear(&cg, bg)
	clear(&cw, bg)
	canvas_set_global_alpha(&cg, 140)
	canvas_set_global_alpha(&cw, 140)
	canvas_set_blend_mode(&cg, .Multiply)
	canvas_set_blend_mode(&cw, .Multiply)
	fill_shadow(&cg, {30, 30, 100, 100}, 8, 6, 2, 2, rgba(120, 80, 40, 220))
	shadow_ref_brute(&cw, {30, 30, 100, 100}, 8, 6, 2, 2, rgba(120, 80, 40, 220))
	shadow_expect_max_diff(t, got, want, 1, "shadow multiply+alpha")
	// Translation transform must shift the rendered shadow by (tx, ty).
	clear(&cg, bg)
	clear(&cw, bg)
	canvas_reset_global_alpha(&cg)
	canvas_reset_global_alpha(&cw)
	canvas_set_blend_mode(&cg, .Source_Over)
	canvas_set_blend_mode(&cw, .Source_Over)
	canvas_translate(&cg, 12, 7)
	fill_shadow(&cg, {30, 30, 80, 80}, 6, 4, 0, 0, rgba(0, 0, 0, 160))
	shadow_ref_brute(&cw, {42, 37, 80, 80}, 6, 4, 0, 0, rgba(0, 0, 0, 160))
	shadow_expect_max_diff(t, got, want, 1, "shadow translate")
}

@(test)
test_shadow_eviction_and_zero_allocs :: proc(t: ^testing.T) {
	w, h: i32 = 160, 160
	got := make([]u32, int(w * h))
	defer delete(got)
	want := make([]u32, len(got))
	defer delete(want)
	bg := rgba(255, 255, 255, 255)
	original := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, original)
	cg := canvas_make(got, w, h, w)
	cw := canvas_make(want, w, h, w)
	// Exceed 16 distinct (radius, blur) pairs to force cache eviction.
	for i in i32(0) ..< 22 {
		rad := (i % 10) + 1
		blur := ((i / 3) % 5) * 2 + 2
		clear(&cg, bg)
		clear(&cw, bg)
		context.allocator = mem.tracking_allocator(&track)
		fill_shadow(&cg, {30, 30, 100, 100}, rad, blur, 1, 2, rgba(0, 0, 0, 128))
		context.allocator = original
		shadow_ref_brute(&cw, {30, 30, 100, 100}, rad, blur, 1, 2, rgba(0, 0, 0, 128))
		shadow_expect_max_diff(t, got, want, 1, "shadow eviction")
	}
	// Repeat cached hit and fallback draw; still zero allocations.
	context.allocator = mem.tracking_allocator(&track)
	fill_shadow(&cg, {30, 30, 100, 100}, 4, 4, 0, 0, rgba(0, 0, 0, 100))
	fill_shadow(&cg, {30, 30, 100, 100}, 4, 4, 0, 0, rgba(0, 0, 0, 100))
	fill_shadow(&cg, {40, 40, 10, 10}, 3, 6, 0, 0, rgba(0, 0, 0, 100))
	context.allocator = original
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
}
