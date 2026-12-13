// Scaled and rounded-clipped blitting: modes, crops, alpha, clips.
#+build !js
#+private
package canvas

import "core:mem"
import "core:testing"

// blit_scaled_expect_equal fails the test at the first differing pixel.
blit_scaled_expect_equal :: proc(t: ^testing.T, a, b: []u32) {
	testing.expect(t, len(a) == len(b), "buffer sizes differ")
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			testing.expect_value(t, a[i], b[i])
			return
		}
	}
}

// blit_scaled_gradient returns a 4x4 opaque source, pixel (x, y)
// holding the value y * 4 + x in its blue channel.
blit_scaled_gradient :: proc() -> [16]u32 {
	src: [16]u32
	for i in 0 ..< 16 {
		src[i] = 0xff000000 | u32(i)
	}
	return src
}

// test_blit_scaled_one_to_one verifies a 1:1 copy in both modes (and
// by default), honouring the source stride padding.
@(test)
test_blit_scaled_one_to_one :: proc(t: ^testing.T) {
	src := [8]u32{
		0xffff0000, 0xff00ff00, 0xdeadbeef, 0xdeadbeef,
		0xff0000ff, 0xffffffff, 0xdeadbeef, 0xdeadbeef,
	}
	pixels: [16]u32
	c := canvas_make(pixels[:], 4, 4, 4)
	bg := Color(0xff102030)
	for mode in ([2]Sample_Mode{.Nearest, .Bilinear}) {
		clear(&c, bg)
		blit_scaled(&c, {1, 1, 2, 2}, src[:], 2, 2, 4, {0, 0, 2, 2}, mode)
		testing.expect_value(t, pixels[1 * 4 + 1], u32(0xffff0000))
		testing.expect_value(t, pixels[1 * 4 + 2], u32(0xff00ff00))
		testing.expect_value(t, pixels[2 * 4 + 1], u32(0xff0000ff))
		testing.expect_value(t, pixels[2 * 4 + 2], u32(0xffffffff))
		testing.expect_value(t, pixels[0], u32(bg))
		testing.expect_value(t, pixels[3 * 4 + 3], u32(bg))
	}
	clear(&c, bg)
	blit_scaled(&c, {1, 1, 2, 2}, src[:], 2, 2, 4, {0, 0, 2, 2})
	testing.expect_value(t, pixels[2 * 4 + 2], u32(0xffffffff))
}

// test_blit_scaled_upscale_nearest verifies 2x replication.
@(test)
test_blit_scaled_upscale_nearest :: proc(t: ^testing.T) {
	src := [4]u32{0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff}
	pixels: [16]u32
	c := canvas_make(pixels[:], 4, 4, 4)
	clear(&c, Color(0xff102030))
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 2, {0, 0, 2, 2}, .Nearest)
	for y in 0 ..< 4 {
		for x in 0 ..< 4 {
			testing.expect_value(t, pixels[y * 4 + x], src[(y / 2) * 2 + (x / 2)])
		}
	}
}

// test_blit_scaled_upscale_bilinear verifies centre-aligned
// interpolation: corners stay exact, interior pixels blend.
@(test)
test_blit_scaled_upscale_bilinear :: proc(t: ^testing.T) {
	src := [4]u32{0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff}
	pixels: [16]u32
	c := canvas_make(pixels[:], 4, 4, 4)
	clear(&c, Color(0xff102030))
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	testing.expect_value(t, pixels[0], u32(0xffff0000))
	testing.expect_value(t, pixels[3], u32(0xff00ff00))
	testing.expect_value(t, pixels[3 * 4], u32(0xff0000ff))
	testing.expect_value(t, pixels[3 * 4 + 3], u32(0xffffffff))
	testing.expect_value(t, pixels[1], u32(0xffbf4000))
	testing.expect_value(t, pixels[1 * 4 + 1], u32(0xff9f4040))
	testing.expect_value(t, pixels[1 * 4 + 2], u32(0xff60bf40))
	testing.expect_value(t, pixels[2 * 4 + 2], u32(0xff9fbfbf))
}

// test_blit_scaled_downscale verifies nearest picks every other
// pixel and bilinear averages neighbouring pairs.
@(test)
test_blit_scaled_downscale :: proc(t: ^testing.T) {
	src := blit_scaled_gradient()
	pixels: [4]u32
	c := canvas_make(pixels[:], 2, 2, 2)
	clear(&c, Color(0xff102030))
	blit_scaled(&c, {0, 0, 2, 2}, src[:], 4, 4, 4, {0, 0, 4, 4}, .Nearest)
	testing.expect_value(t, pixels[0], u32(0xff000000))
	testing.expect_value(t, pixels[1], u32(0xff000002))
	testing.expect_value(t, pixels[2], u32(0xff000008))
	testing.expect_value(t, pixels[3], u32(0xff00000a))
	gray := [4]u32{0xff000000, 0xff404040, 0xff808080, 0xffffffff}
	row_pixels: [2]u32
	row := canvas_make(row_pixels[:], 2, 1, 2)
	clear(&row, Color(0xff102030))
	blit_scaled(&row, {0, 0, 2, 1}, gray[:], 4, 1, 4, {0, 0, 4, 1}, .Bilinear)
	testing.expect_value(t, row_pixels[0], u32(0xff202020))
	testing.expect_value(t, row_pixels[1], u32(0xffc0c0c0))
	pair := [2]u32{0xff000000, 0xffffffff}
	one_pixel: [1]u32
	one := canvas_make(one_pixel[:], 1, 1, 1)
	clear(&one, Color(0xff102030))
	blit_scaled(&one, {0, 0, 1, 1}, pair[:], 2, 1, 2, {0, 0, 2, 1}, .Bilinear)
	testing.expect_value(t, one_pixel[0], u32(0xff808080))
}

// test_blit_scaled_src_rect verifies sub-region crops and clamping
// of partially out-of-bounds source rectangles to the source.
@(test)
test_blit_scaled_src_rect :: proc(t: ^testing.T) {
	src := blit_scaled_gradient()
	pixels: [4]u32
	c := canvas_make(pixels[:], 2, 2, 2)
	bg := Color(0xff102030)
	for mode in ([2]Sample_Mode{.Nearest, .Bilinear}) {
		clear(&c, bg)
		blit_scaled(&c, {0, 0, 2, 2}, src[:], 4, 4, 4, {1, 1, 2, 2}, mode)
		testing.expect_value(t, pixels[0], u32(0xff000005))
		testing.expect_value(t, pixels[1], u32(0xff000006))
		testing.expect_value(t, pixels[2], u32(0xff000009))
		testing.expect_value(t, pixels[3], u32(0xff00000a))
	}
	clear(&c, bg)
	blit_scaled(&c, {0, 0, 2, 2}, src[:], 4, 4, 4, {-1, -2, 3, 4}, .Nearest)
	testing.expect_value(t, pixels[0], u32(0xff000000))
	testing.expect_value(t, pixels[1], u32(0xff000001))
	testing.expect_value(t, pixels[2], u32(0xff000004))
	testing.expect_value(t, pixels[3], u32(0xff000005))
	clear(&c, bg)
	blit_scaled(&c, {0, 0, 2, 2}, src[:], 4, 4, 4, {3, 3, 10, 10}, .Nearest)
	for pixel in pixels {
		testing.expect_value(t, pixel, u32(0xff00000f))
	}
	clear(&c, bg)
	blit_scaled(&c, {0, 0, 2, 2}, src[:], 4, 4, 4, {10, 10, 2, 2}, .Nearest)
	for pixel in pixels {
		testing.expect_value(t, pixel, u32(bg))
	}
}

// test_blit_scaled_alpha verifies transparent pixels leave the
// destination, translucent pixels composite over it, and a bilinear
// average of transparent with opaque red blends the same way.
@(test)
test_blit_scaled_alpha :: proc(t: ^testing.T) {
	src := [3]u32{0x00000000, 0x80800000, 0xff00ff00}
	pixels: [3]u32
	c := canvas_make(pixels[:], 3, 1, 3)
	clear(&c, Color(0xff0000ff))
	blit_scaled(&c, {0, 0, 3, 1}, src[:], 3, 1, 3, {0, 0, 3, 1}, .Nearest)
	testing.expect_value(t, pixels[0], u32(0xff0000ff))
	testing.expect_value(t, pixels[1], u32(0xff80007f))
	testing.expect_value(t, pixels[2], u32(0xff00ff00))
	pair := [2]u32{0x00000000, 0xffff0000}
	one_pixel: [1]u32
	one := canvas_make(one_pixel[:], 1, 1, 1)
	clear(&one, Color(0xff0000ff))
	blit_scaled(&one, {0, 0, 1, 1}, pair[:], 2, 1, 2, {0, 0, 2, 1}, .Bilinear)
	testing.expect_value(t, one_pixel[0], u32(0xff80007f))
}

// test_blit_scaled_rounded verifies pill and asymmetric corner
// masks leave corner pixels untouched.
@(test)
test_blit_scaled_rounded :: proc(t: ^testing.T) {
	red := [1]u32{0xffff0000}
	bg := Color(0xff0000ff)
	pill: [200]u32
	cp := canvas_make(pill[:], 20, 10, 20)
	clear(&cp, bg)
	blit_scaled_rounded(&cp, {0, 0, 20, 10}, corners_all(9999), red[:], 1, 1, 1, {0, 0, 1, 1}, .Bilinear)
	testing.expect_value(t, pill[0], u32(bg))
	testing.expect_value(t, pill[19], u32(bg))
	testing.expect_value(t, pill[9 * 20], u32(bg))
	testing.expect_value(t, pill[9 * 20 + 19], u32(bg))
	testing.expect_value(t, pill[10], u32(0xffff0000))
	testing.expect_value(t, pill[5 * 20 + 10], u32(0xffff0000))
	testing.expect(t, pill[5 * 20] != u32(bg))
	pixels: [144]u32
	c := canvas_make(pixels[:], 12, 12, 12)
	clear(&c, bg)
	blit_scaled_rounded(&c, {0, 0, 12, 12}, {6, 0, 6, 0}, red[:], 1, 1, 1, {0, 0, 1, 1}, .Nearest)
	testing.expect_value(t, pixels[0], u32(bg))
	testing.expect_value(t, pixels[11], u32(0xffff0000))
	testing.expect_value(t, pixels[11 * 12 + 11], u32(bg))
	testing.expect_value(t, pixels[11 * 12], u32(0xffff0000))
	testing.expect_value(t, pixels[6 * 12 + 6], u32(0xffff0000))
	testing.expect(t, pixels[12 + 1] != u32(bg) && pixels[12 + 1] != u32(0xffff0000))
}

// test_blit_scaled_rounded_matches_fill verifies the rounded mask
// matches fill_rounded_rect_corners pixel-for-pixel, opaque and
// translucent, including overlapping diagonal radii.
@(test)
test_blit_scaled_rounded_matches_fill :: proc(t: ^testing.T) {
	pa: [144]u32
	pb: [144]u32
	ca := canvas_make(pa[:], 12, 12, 12)
	cb := canvas_make(pb[:], 12, 12, 12)
	bg := Color(0xff0000ff)
	rect := Rect{1, 1, 10, 10}
	radii_list := ([7]Corner_Radii{
		Corner_Radii{},
		Corner_Radii{3, 3, 3, 3},
		Corner_Radii{9999, 9999, 9999, 9999},
		Corner_Radii{6, 0, 6, 0},
		Corner_Radii{8, 0, 8, 0},
		Corner_Radii{-5, 3, -1, 6},
		Corner_Radii{4, 0, 0, 4},
	})
	red := [1]u32{0xffff0000}
	half := [1]u32{0x80800000}
	for radii in radii_list {
		clear(&ca, bg)
		clear(&cb, bg)
		fill_rounded_rect_corners(&ca, rect, radii, Color(0xffff0000))
		blit_scaled_rounded(&cb, rect, radii, red[:], 1, 1, 1, {0, 0, 1, 1}, .Nearest)
		blit_scaled_expect_equal(t, pa[:], pb[:])
		clear(&ca, bg)
		clear(&cb, bg)
		fill_rounded_rect_corners(&ca, rect, radii, Color(0x80800000))
		blit_scaled_rounded(&cb, rect, radii, half[:], 1, 1, 1, {0, 0, 1, 1}, .Bilinear)
		blit_scaled_expect_equal(t, pa[:], pb[:])
	}
}

// test_blit_scaled_clip verifies the canvas clip, negative and
// overflowing destinations, and rounded blits under a clip.
@(test)
test_blit_scaled_clip :: proc(t: ^testing.T) {
	red := [1]u32{0xffff0000}
	bg := Color(0xff0000ff)
	pixels: [36]u32
	c := canvas_make(pixels[:], 6, 6, 6)
	clear(&c, bg)
	set_clip(&c, {2, 2, 3, 3})
	blit_scaled(&c, {0, 0, 6, 6}, red[:], 1, 1, 1, {0, 0, 1, 1}, .Nearest)
	testing.expect_value(t, pixels[2 * 6 + 2], u32(0xffff0000))
	testing.expect_value(t, pixels[4 * 6 + 4], u32(0xffff0000))
	testing.expect_value(t, pixels[4 * 6 + 1], u32(bg))
	testing.expect_value(t, pixels[4 * 6 + 5], u32(bg))
	testing.expect_value(t, pixels[5 * 6 + 2], u32(bg))
	reset_clip(&c)
	src := blit_scaled_gradient()
	neg: [16]u32
	cn := canvas_make(neg[:], 4, 4, 4)
	sentinel := Color(0xff102030)
	clear(&cn, sentinel)
	blit_scaled(&cn, {-2, -2, 4, 4}, src[:], 4, 4, 4, {0, 0, 4, 4}, .Nearest)
	testing.expect_value(t, neg[0], u32(0xff00000a))
	testing.expect_value(t, neg[1], u32(0xff00000b))
	testing.expect_value(t, neg[4], u32(0xff00000e))
	testing.expect_value(t, neg[5], u32(0xff00000f))
	testing.expect_value(t, neg[2], u32(sentinel))
	clear(&cn, sentinel)
	blit_scaled(&cn, {3, 3, 4, 4}, src[:], 4, 4, 4, {0, 0, 4, 4}, .Nearest)
	testing.expect_value(t, neg[15], u32(0xff000000))
	testing.expect_value(t, neg[14], u32(sentinel))
	testing.expect_value(t, neg[11], u32(sentinel))
	wide: [144]u32
	cw := canvas_make(wide[:], 12, 12, 12)
	clear(&cw, bg)
	set_clip(&cw, {6, 0, 6, 12})
	blit_scaled_rounded(&cw, {0, 0, 12, 12}, corners_all(6), red[:], 1, 1, 1, {0, 0, 1, 1}, .Nearest)
	testing.expect_value(t, wide[6 * 12 + 5], u32(bg))
	testing.expect_value(t, wide[6 * 12 + 6], u32(0xffff0000))
	testing.expect_value(t, wide[6 * 12 + 9], u32(0xffff0000))
}

// test_blit_scaled_degenerate verifies every bad input is a safe
// no-op, including stride products that would overflow i32.
@(test)
test_blit_scaled_degenerate :: proc(t: ^testing.T) {
	src := [4]u32{0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff}
	pixels: [16]u32
	c := canvas_make(pixels[:], 4, 4, 4)
	bg := Color(0xff102030)
	clear(&c, bg)
	blit_scaled(&c, {0, 0, 0, 4}, src[:], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 0}, src[:], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, -3, 4}, src[:], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, -3}, src[:], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 0, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, -1, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 1, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:3], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, nil, 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 2, {0, 0, 0, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 2, {0, 0, 2, -2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 2, {9, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 2, {-9, 0, 2, 2})
	blit_scaled(&c, {100, 100, 4, 4}, src[:], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {-100, 0, 4, 4}, src[:], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 1000000, 1000000, 1000000, {0, 0, 1, 1})
	blit_scaled(&c, {0, 0, 4, 4}, src[:], 2, 2, 2147483647, {0, 0, 2, 2})
	blit_scaled_rounded(&c, {0, 0, 4, 4}, corners_all(9999), src[:3], 2, 2, 2, {0, 0, 2, 2})
	blit_scaled_rounded(&c, {0, 0, 0, 4}, corners_all(2147483647), src[:], 2, 2, 2, {0, 0, 2, 2})
	empty: [0]u32
	ce := canvas_make(empty[:], 0, 0, 0)
	blit_scaled(&ce, {0, 0, 2, 2}, src[:], 2, 2, 2, {0, 0, 2, 2})
	for pixel in pixels {
		testing.expect_value(t, pixel, u32(bg))
	}
}

// test_blit_scaled_zero_allocations verifies no heap allocation in
// either mode or under the rounded mask.
@(test)
test_blit_scaled_zero_allocations :: proc(t: ^testing.T) {
	src := [4]u32{0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff}
	pixels: [64]u32
	c := canvas_make(pixels[:], 8, 8, 8)
	bg := Color(0xff102030)
	clear(&c, bg)
	original := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, original)
	context.allocator = mem.tracking_allocator(&track)
	blit_scaled(&c, {0, 0, 8, 8}, src[:], 2, 2, 2, {0, 0, 2, 2}, .Nearest)
	blit_scaled(&c, {0, 0, 8, 8}, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	blit_scaled_rounded(&c, {0, 0, 8, 8}, corners_all(3), src[:], 2, 2, 2, {0, 0, 2, 2})
	context.allocator = original
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	testing.expect(t, pixels[3 * 8 + 3] != u32(bg))
}
