#+build !js
package canvas

import "core:testing"

// Damage clipping drives the real rasterizer over a caller-owned
// pixel buffer: each damaged rect becomes the canvas clip, a
// full-surface fill is requested, and only pixels inside a damage
// rect may change. Pixels outside every damage rect keep their
// sentinel value, proving the clip — not the fill bounds — bounds
// the writes.
@(test)
test_damage_clips_canvas_draw_outside_untouched :: proc(t: ^testing.T) {
	sentinel: u32 = 0xFF112233
	pixels: [32]u32
	for &p in pixels {
		p = sentinel
	}
	storage: [4]Rect
	d: Damage
	testing.expect_value(t, damage_init(&d, storage[:], 8, 4), Damage_Error.None)
	// Partially outside on two different edges: clipped, not dropped.
	testing.expect_value(t, damage_add(&d, {-2, 1, 4, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&d, {6, -1, 4, 3}), Damage_Error.None)

	rects := damage_rects(&d)
	testing.expect_value(t, len(rects), 2)
	testing.expect(t, !damage_full(&d), "damage stays within capacity")

	color := rgba(255, 0, 0, 255)
	c := canvas_make(pixels[:], 8, 4, 8)
	for r in rects {
		set_clip(&c, r)
		fill_rect(&c, {0, 0, 8, 4}, color)
	}
	reset_clip(&c)

	for y in 0 ..< 4 {
		for x in 0 ..< 8 {
			inside := false
			for r in rects {
				if i32(x) >= r.x && i32(x) < r.x + r.w && i32(y) >= r.y && i32(y) < r.y + r.h {
					inside = true
				}
			}
			want := sentinel
			if inside {
				want = u32(color)
			}
			testing.expect_value(t, pixels[y * 8 + x], want)
		}
	}
	// Spot-check the clipped corners and the untouched neighbours.
	testing.expect_value(t, pixels[1 * 8 + 0], u32(color))
	testing.expect_value(t, pixels[2 * 8 + 1], u32(color))
	testing.expect_value(t, pixels[0 * 8 + 6], u32(color))
	testing.expect_value(t, pixels[1 * 8 + 7], u32(color))
	testing.expect_value(t, pixels[1 * 8 + 2], sentinel)
	testing.expect_value(t, pixels[0 * 8 + 0], sentinel)
	testing.expect_value(t, pixels[2 * 8 + 6], sentinel)
}
