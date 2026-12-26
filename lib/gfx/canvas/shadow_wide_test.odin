// The two cheap shadow paths against the exact Gaussian pass.
#+build !js
#+private
package canvas

import "core:testing"

Shadow_Case :: struct {
	rect:           Rect,
	radius, blur, y: i32,
}

// shadow_diff paints one shadow both ways over bg and returns the
// largest channel difference.
shadow_diff :: proc(t: ^testing.T, s: Shadow_Case, bg, color: Color) -> (worst: int) {
	sigma, blur_r := shadow_blur_radius(s.blur)
	w, h := s.rect.w + 2 * (s.rect.x + blur_r), s.rect.h + 2 * (s.rect.y + blur_r)
	got := make([]u32, int(w) * int(h))
	defer delete(got)
	want := make([]u32, int(w) * int(h))
	defer delete(want)
	a := canvas_make(got, w, h, w)
	b := canvas_make(want, w, h, w)
	fill_rect(&a, {0, 0, w, h}, bg)
	fill_rect(&b, {0, 0, w, h}, bg)
	fill_shadow(&a, s.rect, s.radius, s.blur, 0, s.y, color)
	rad := min(s.radius, min(s.rect.w, s.rect.h) / 2)
	shadow_draw_fallback(
		&b, i64(s.rect.x), i64(s.rect.y + s.y), i64(s.rect.w), i64(s.rect.h),
		rad, blur_r, sigma, color, {0, 0, w, h}, true, true,
	)
	for px, i in got {
		for shift in ([3]uint{0, 8, 16}) {
			worst = max(worst, abs(int((px >> shift) & 0xff) - int((want[i] >> shift) & 0xff)))
		}
	}
	return worst
}

@(test)
test_wide_shadow_matches_exact :: proc(t: ^testing.T) {
	// The menu and dialog pop shadows at 100%, 150% and 200%.
	cases := [?]Shadow_Case{
		{{8, 8, 180, 140}, 8, 28, 10},
		{{8, 8, 270, 210}, 12, 42, 15},
		{{8, 8, 360, 280}, 16, 56, 20},
		{{8, 8, 360, 260}, 11, 28, 10},
		{{8, 8, 540, 390}, 17, 42, 15},
		{{8, 8, 720, 520}, 22, 56, 20},
		// Narrower than the two ramps, with an odd column count.
		{{8, 8, 41, 30}, 8, 28, 10},
	}
	light := [?]Color{rgba(0xff, 0xff, 0xff, 0xff), rgba(0xf2, 0xf5, 0xf3, 0xff)}
	dark := [?]Color{rgba(0x19, 0x1e, 0x1b, 0xff), rgba(0x10, 0x14, 0x11, 0xff)}
	for s in cases {
		for bg in light {
			testing.expectf(t, shadow_diff(t, s, bg, rgba(0x1b, 0x34, 0x27, 0x29)) <= 2, "light %v", s)
		}
		for bg in dark {
			testing.expectf(t, shadow_diff(t, s, bg, rgba(0, 0, 0, 0x80)) <= 2, "dark %v", s)
		}
	}
}

@(test)
test_small_shadow_mask_is_exact :: proc(t: ^testing.T) {
	// Boxes too small to slice keep their whole mask: the slider knob
	// at 100% and 200%, and a short bar.
	cases := [?]Shadow_Case{
		{{4, 4, 14, 14}, 7, 3, 1},
		{{4, 4, 28, 28}, 14, 6, 2},
		{{4, 4, 30, 12}, 3, 6, 2},
	}
	for s in cases {
		// Twice: the second paint reads the stored mask.
		for _ in 0 ..< 2 {
			testing.expectf(t, shadow_diff(t, s, rgba(0xff, 0xff, 0xff, 0xff), rgba(0, 0, 0, 0x21)) == 0, "%v", s)
		}
	}
}
