#+build !js
package canvas

import "core:testing"

// Runnable example: a caller-owned pixel buffer plus caller-owned
// damage storage. Every fallible call is checked. Painting each
// damage rect once repaints every dirty pixel exactly once here:
// the overlap merged to its bounding box, the clipped rect stayed
// separate, and capacity was never exceeded.
@(test)
example_paint_only_damage :: proc(t: ^testing.T) {
	pixels: [32]u32
	storage: [4]Rect
	d: Damage
	testing.expect_value(t, damage_init(&d, storage[:], 8, 4), Damage_Error.None)

	testing.expect_value(t, damage_add(&d, {1, 1, 3, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&d, {3, 1, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&d, {-2, 3, 3, 1}), Damage_Error.None)

	rects := damage_rects(&d)
	testing.expect_value(t, len(rects), 2)
	testing.expect(t, !damage_full(&d), "example stays within capacity")

	painted: u32
	for r in rects {
		for yy in int(r.y) ..< int(r.y) + int(r.h) {
			for xx in int(r.x) ..< int(r.x) + int(r.w) {
				pixels[yy * 8 + xx] += 1
				painted += 1
			}
		}
	}
	testing.expect_value(t, painted, u32(9))
	testing.expect_value(t, pixels[1 * 8 + 1], u32(1))
	testing.expect_value(t, pixels[3 * 8 + 0], u32(1))

	testing.expect_value(t, damage_reset(&d), Damage_Error.None)
	testing.expect(t, damage_is_empty(&d), "reset empties damage")
}
