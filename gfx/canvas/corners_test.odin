// Per-corner rounded rects: helpers, clamping, fills and strokes.
#+build !js
#+private
package canvas

import "core:testing"

// corners_expect_equal fails the test at the first differing pixel.
corners_expect_equal :: proc(t: ^testing.T, a, b: []u32) {
	testing.expect(t, len(a) == len(b), "buffer sizes differ")
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			testing.expect_value(t, a[i], b[i])
			return
		}
	}
}

// test_corner_helpers verifies the radius constructors.
@(test)
test_corner_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, corners_all(4), Corner_Radii{4, 4, 4, 4})
	testing.expect_value(t, corners_left(4), Corner_Radii{4, 0, 0, 4})
	testing.expect_value(t, corners_right(4), Corner_Radii{0, 4, 4, 0})
	testing.expect_value(t, corners_top(4), Corner_Radii{4, 4, 0, 0})
	testing.expect_value(t, corners_bottom(4), Corner_Radii{0, 0, 4, 4})
	testing.expect_value(t, corners_all(0), Corner_Radii{})
}

// test_clamped_corners verifies negative and oversized radius handling.
@(test)
test_clamped_corners :: proc(t: ^testing.T) {
	// A full pill on 20x10 scales 9999 down to the half-height, 5.
	testing.expect_value(t, clamped_corners({0, 0, 20, 10}, corners_all(9999)), Corner_Radii{5, 5, 5, 5})
	testing.expect_value(t, clamped_corners({0, 0, 9, 9}, corners_all(100)), Corner_Radii{4, 4, 4, 4})
	// Adjacent oversized radii scale proportionally per edge.
	testing.expect_value(t, clamped_corners({0, 0, 10, 10}, {8, 8, 0, 0}), Corner_Radii{5, 5, 0, 0})
	// Radii that already fit every edge are unchanged, even past a half-side.
	testing.expect_value(t, clamped_corners({0, 0, 8, 8}, {6, 0, 6, 0}), Corner_Radii{6, 0, 6, 0})
	testing.expect_value(t, clamped_corners({0, 0, 12, 12}, {10, 0, 0, 0}), Corner_Radii{10, 0, 0, 0})
	// Negatives clamp to zero without disturbing positive radii.
	testing.expect_value(t, clamped_corners({0, 0, 12, 12}, {-1, 3, -2, 4}), Corner_Radii{0, 3, 0, 4})
	testing.expect_value(t, clamped_corners({0, 0, 12, 12}, corners_all(-7)), Corner_Radii{})
	// Degenerate rects have no radii.
	testing.expect_value(t, clamped_corners({0, 0, 0, 10}, corners_all(5)), Corner_Radii{})
	testing.expect_value(t, clamped_corners({0, 0, 10, -1}, corners_all(5)), Corner_Radii{})
}

// test_fill_corners_match verifies corners_all matches fill_rounded_rect
// pixel-for-pixel, and all-zero matches a sharp fill_rect.
@(test)
test_fill_corners_match :: proc(t: ^testing.T) {
	pa: [192]u32
	pb: [192]u32
	ca := canvas_make(pa[:], 16, 12, 16)
	cb := canvas_make(pb[:], 16, 12, 16)
	bg := Color(0xff0000ff)
	red := Color(0xffff0000)
	clear(&cb, bg)
	fill_rounded_rect_corners(&cb, {2, 2, 12, 8}, {}, red)
	clear(&ca, bg)
	fill_rect(&ca, {2, 2, 12, 8}, red)
	corners_expect_equal(t, pa[:], pb[:])
	for rad in ([7]i32{-3, 0, 1, 3, 4, 6, 9999}) {
		clear(&ca, bg)
		clear(&cb, bg)
		fill_rounded_rect(&ca, {1, 1, 14, 10}, rad, red)
		fill_rounded_rect_corners(&cb, {1, 1, 14, 10}, corners_all(rad), red)
		corners_expect_equal(t, pa[:], pb[:])
	}
	// Translucent colour blends identically through both paths.
	clear(&ca, bg)
	clear(&cb, bg)
	fill_rounded_rect(&ca, {1, 1, 14, 10}, 3, rgba(255, 0, 0, 128))
	fill_rounded_rect_corners(&cb, {1, 1, 14, 10}, corners_all(3), rgba(255, 0, 0, 128))
	corners_expect_equal(t, pa[:], pb[:])
}

// test_fill_corners_asymmetric verifies independent corners and helpers.
@(test)
test_fill_corners_asymmetric :: proc(t: ^testing.T) {
	pixels: [144]u32
	c := canvas_make(pixels[:], 12, 12, 12)
	bg := Color(0xff0000ff)
	red := Color(0xffff0000)
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {0, 0, 12, 12}, {6, 0, 6, 0}, red)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[11], u32(red))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(bg))
	testing.expect_value(t, pixels[11 * 12], u32(red))
	testing.expect_value(t, pixels[6], u32(red))
	testing.expect_value(t, pixels[6 * 12], u32(red))
	testing.expect_value(t, pixels[6 * 12 + 6], u32(red))
	testing.expect(t, pixels[12 + 1] != u32(bg) && pixels[12 + 1] != u32(red))
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_left(4), red)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[11 * 12], u32(bg))
	testing.expect_value(t, pixels[11], u32(red))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(red))
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_right(4), red)
	testing.expect_value(t, pixels[11], u32(bg))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(bg))
	testing.expect_value(t, pixels[0], u32(red))
	testing.expect_value(t, pixels[11 * 12], u32(red))
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_top(4), red)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[11], u32(bg))
	testing.expect_value(t, pixels[11 * 12], u32(red))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(red))
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_bottom(4), red)
	testing.expect_value(t, pixels[11 * 12], u32(bg))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(bg))
	testing.expect_value(t, pixels[0], u32(red))
	testing.expect_value(t, pixels[11], u32(red))
}

// test_fill_corners_overlap verifies diagonal radii overlapping in the
// middle blend once, with the smaller corner coverage.
@(test)
test_fill_corners_overlap :: proc(t: ^testing.T) {
	pixels: [100]u32
	c := canvas_make(pixels[:], 10, 10, 10)
	clear(&c, Color(0xff000000))
	fill_rounded_rect_corners(&c, {0, 0, 10, 10}, {8, 0, 8, 0}, Color(0x80800000))
	testing.expect_value(t, pixels[5 * 10 + 5], u32(0xff800000))
	testing.expect_value(t, pixels[7 * 10 + 7], u32(0xff5c0000))
}

// test_fill_corners_pill verifies a full-pill radius of 9999.
@(test)
test_fill_corners_pill :: proc(t: ^testing.T) {
	pixels: [200]u32
	c := canvas_make(pixels[:], 20, 10, 20)
	bg := Color(0xff0000ff)
	red := Color(0xffff0000)
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {0, 0, 20, 10}, corners_all(9999), red)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[19], u32(bg))
	testing.expect_value(t, pixels[9 * 20], u32(bg))
	testing.expect_value(t, pixels[9 * 20 + 19], u32(bg))
	testing.expect_value(t, pixels[10], u32(red))
	testing.expect_value(t, pixels[5 * 20 + 10], u32(red))
	testing.expect(t, pixels[4 * 20] != u32(bg))
	testing.expect(t, pixels[5 * 20] != u32(bg))
}

// test_fill_corners_negative_degenerate verifies negatives act as sharp
// corners and empty rects paint nothing.
@(test)
test_fill_corners_negative_degenerate :: proc(t: ^testing.T) {
	pixels: [100]u32
	c := canvas_make(pixels[:], 10, 10, 10)
	bg := Color(0xff0000ff)
	red := Color(0xffff0000)
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {0, 0, 10, 10}, {-5, 3, -1, 6}, red)
	testing.expect_value(t, pixels[0], u32(red))
	testing.expect_value(t, pixels[9], u32(bg))
	testing.expect_value(t, pixels[9 * 10 + 9], u32(red))
	testing.expect_value(t, pixels[9 * 10], u32(bg))
	clear(&c, bg)
	fill_rounded_rect_corners(&c, {2, 2, 0, 5}, corners_all(4), red)
	fill_rounded_rect_corners(&c, {2, 2, 5, 0}, corners_all(4), red)
	fill_rounded_rect_corners(&c, {2, 2, -3, 5}, corners_all(4), red)
	fill_rounded_rect_corners(&c, {2, 2, 5, -3}, corners_all(4), red)
	for pixel in pixels {
		testing.expect_value(t, pixel, u32(bg))
	}
}

// test_stroke_corners_match verifies corners_all matches
// stroke_rounded_rect pixel-for-pixel at several radii and widths.
@(test)
test_stroke_corners_match :: proc(t: ^testing.T) {
	pa: [192]u32
	pb: [192]u32
	ca := canvas_make(pa[:], 16, 12, 16)
	cb := canvas_make(pb[:], 16, 12, 16)
	bg := Color(0xff000000)
	white := Color(0xffffffff)
	for rad in ([6]i32{-2, 0, 1, 3, 4, 9999}) {
		for width in ([3]i32{1, 2, 5}) {
			clear(&ca, bg)
			clear(&cb, bg)
			stroke_rounded_rect(&ca, {1, 1, 14, 10}, rad, width, white)
			stroke_rounded_rect_corners(&cb, {1, 1, 14, 10}, corners_all(rad), width, white)
			corners_expect_equal(t, pa[:], pb[:])
		}
	}
}

// test_stroke_corners_asymmetric verifies independent corners and helpers.
@(test)
test_stroke_corners_asymmetric :: proc(t: ^testing.T) {
	pixels: [144]u32
	c := canvas_make(pixels[:], 12, 12, 12)
	bg := Color(0xff000000)
	white := Color(0xffffffff)
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, {6, 0, 6, 0}, 2, white)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[11], u32(white))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(bg))
	testing.expect_value(t, pixels[11 * 12], u32(white))
	testing.expect_value(t, pixels[6], u32(white))
	testing.expect_value(t, pixels[6 * 12], u32(white))
	testing.expect_value(t, pixels[6 * 12 + 6], u32(bg))
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_left(3), 2, white)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[11 * 12], u32(bg))
	testing.expect_value(t, pixels[11], u32(white))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(white))
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_right(3), 2, white)
	testing.expect_value(t, pixels[11], u32(bg))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(bg))
	testing.expect_value(t, pixels[0], u32(white))
	testing.expect_value(t, pixels[11 * 12], u32(white))
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_top(3), 2, white)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[11], u32(bg))
	testing.expect_value(t, pixels[11 * 12], u32(white))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(white))
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_bottom(3), 2, white)
	testing.expect_value(t, pixels[11 * 12], u32(bg))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(bg))
	testing.expect_value(t, pixels[0], u32(white))
	testing.expect_value(t, pixels[11], u32(white))
}

// test_stroke_corners_pill verifies a full-pill stroke and its centre.
@(test)
test_stroke_corners_pill :: proc(t: ^testing.T) {
	pixels: [200]u32
	c := canvas_make(pixels[:], 20, 10, 20)
	bg := Color(0xff000000)
	white := Color(0xffffffff)
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 20, 10}, corners_all(9999), 1, white)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[19], u32(bg))
	testing.expect_value(t, pixels[9 * 20 + 19], u32(bg))
	testing.expect_value(t, pixels[10], u32(white))
	testing.expect_value(t, pixels[5 * 20], u32(0xfff8f8f8))
	testing.expect_value(t, pixels[5 * 20 + 10], u32(bg))
}

// test_stroke_corners_large_radius verifies a radius past a half-side,
// where the arc crosses a centre line: pixel (4,2) is 1.48px inside the
// boundary, so a width-2 stroke covers it fully.
@(test)
test_stroke_corners_large_radius :: proc(t: ^testing.T) {
	pixels: [243]u32
	c := canvas_make(pixels[:], 9, 27, 9)
	clear(&c, Color(0xff000000))
	stroke_rounded_rect_corners(&c, {0, 0, 9, 27}, {8, 0, 4, 4}, 2, Color(0xffffffff))
	testing.expect_value(t, pixels[2 * 9 + 4], u32(0xffffffff))
	testing.expect_value(t, pixels[13 * 9 + 4], u32(0xff000000))
}

// test_stroke_corners_negative_degenerate verifies negatives act as sharp
// corners and bad widths or rects paint nothing.
@(test)
test_stroke_corners_negative_degenerate :: proc(t: ^testing.T) {
	pixels: [144]u32
	c := canvas_make(pixels[:], 12, 12, 12)
	bg := Color(0xff000000)
	white := Color(0xffffffff)
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, {-4, 2, 0, 0}, 2, white)
	testing.expect_value(t, pixels[0], u32(white))
	testing.expect_value(t, pixels[11 * 12], u32(white))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(white))
	testing.expect(t, pixels[11] != u32(white))
	testing.expect(t, pixels[11] != u32(bg))
	clear(&c, bg)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_all(3), 0, white)
	stroke_rounded_rect_corners(&c, {0, 0, 12, 12}, corners_all(3), -2, white)
	stroke_rounded_rect_corners(&c, {2, 2, 0, 8}, corners_all(3), 2, white)
	stroke_rounded_rect_corners(&c, {2, 2, 8, -1}, corners_all(3), 2, white)
	for pixel in pixels {
		testing.expect_value(t, pixel, u32(bg))
	}
}

// test_corners_clip verifies fills and strokes respect the canvas clip.
@(test)
test_corners_clip :: proc(t: ^testing.T) {
	pixels: [64]u32
	c := canvas_make(pixels[:], 8, 8, 8)
	bg := Color(0xff0000ff)
	red := Color(0xffff0000)
	clear(&c, bg)
	set_clip(&c, {2, 2, 4, 4})
	fill_rounded_rect_corners(&c, {0, 0, 8, 8}, {3, 0, 0, 0}, red)
	testing.expect_value(t, pixels[2 * 8 + 2], u32(red))
	testing.expect_value(t, pixels[4 * 8 + 1], u32(bg))
	testing.expect_value(t, pixels[4 * 8 + 6], u32(bg))
	reset_clip(&c)
	clear(&c, Color(0xff000000))
	set_clip(&c, {0, 3, 8, 2})
	stroke_rounded_rect_corners(&c, {0, 0, 8, 8}, {}, 2, Color(0xffffffff))
	testing.expect_value(t, pixels[4 * 8], u32(0xffffffff))
	testing.expect_value(t, pixels[0], u32(0xff000000))
}