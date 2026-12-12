// Adapted from opaste (clipboard-manager/src/render/render_test.odin); see README.md.
#+build !js
#+private
package canvas

import "core:testing"

// test_color verifies premultiplication and rounded division.
@(test)
test_color :: proc(t: ^testing.T) {
	testing.expect_value(t, u32(rgba(255, 0, 0, 128)), u32(0x80800000))
	for x in u32(0) ..= u32(255 * 255) {
		testing.expect_value(t, div255(x), (x + 127) / 255)
	}
}

// test_fills verifies blending, clipping, and rounded corners.
@(test)
test_fills :: proc(t: ^testing.T) {
	pixels: [36]u32
	c := canvas_make(pixels[:], 6, 6, 6)
	clear(&c, Color(0xff0000ff))
	set_clip(&c, {1, 1, 3, 3})
	fill_rect(&c, {-2, -2, 4, 4}, Color(0xffff0000))
	testing.expect_value(t, pixels[7], u32(0xffff0000))
	testing.expect_value(t, pixels[0], u32(0xff0000ff))
	fill_rect(&c, {2, 2, 1, 1}, rgba(255, 0, 0, 128))
	testing.expect_value(t, pixels[14], u32(0xff80007f))
	reset_clip(&c)
	large: [64]u32
	rounded := canvas_make(large[:], 8, 8, 8)
	clear(&rounded, Color(0xff0000ff))
	fill_rounded_rect(&rounded, {0, 0, 8, 8}, 3, Color(0xffff0000))
	testing.expect_value(t, large[0], u32(0xff0000ff))
	testing.expect_value(t, large[3], u32(0xffff0000))
	testing.expect_value(t, large[27], u32(0xffff0000))
	set_clip(&c, {100, 0, 1, 1})
	clear(&c, Color(0))
}

// test_blits verifies mask and bitmap alpha fast paths and clipping.
@(test)
test_blits :: proc(t: ^testing.T) {
	pixels := [3]u32{0xff0000ff, 0xff0000ff, 0xff0000ff}
	c := canvas_make(pixels[:], 3, 1, 3)
	mask := [4]u8{255, 0, 128, 255}
	blend_mask(&c, -1, 0, mask[:], 4, 1, 4, Color(0xffff0000))
	testing.expect_value(t, pixels[0], u32(0xff0000ff))
	testing.expect_value(t, pixels[1], u32(0xff80007f))
	testing.expect_value(t, pixels[2], u32(0xffff0000))
	clear(&c, Color(0xff0000ff))
	src := [3]u32{0, 0x80800000, 0xffff0000}
	blend_bitmap(&c, 0, 0, src[:], 3, 1, 3)
	testing.expect_value(t, pixels[0], u32(0xff0000ff))
	testing.expect_value(t, pixels[1], u32(0xff80007f))
	testing.expect_value(t, pixels[2], u32(0xffff0000))
}

// test_images verifies aspect fitting and premultiplied area averages.
@(test)
test_images :: proc(t: ^testing.T) {
	w, h := fit_size(400, 200, 100, 100)
	testing.expect(t, w == 100 && h == 50)
	w, h = fit_size(50, 20, 100, 100)
	testing.expect(t, w == 50 && h == 20)
	w, h = fit_size(1000, 1, 10, 10)
	testing.expect(t, w == 10 && h == 1)
	dst: [1]u32
	rgb := [12]u8{255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255}
	scale_image(dst[:], 1, 1, rgb[:], 2, 2, 3)
	testing.expect_value(t, dst[0], u32(0xff808080))
	rgba_pixels := [8]u8{255, 0, 0, 0, 0, 0, 255, 255}
	scale_image(dst[:], 1, 1, rgba_pixels[:], 2, 1, 4)
	testing.expect_value(t, dst[0], u32(0x80000080))
}

// test_scale_bitmap verifies premultiplied area averaging and source stride.
@(test)
test_scale_bitmap :: proc(t: ^testing.T) {
	src := [6]u32{0x80800000, 0, 0xffffffff, 0xff0000ff, 0, 0xffffffff}
	dst: [1]u32
	scale_bitmap(dst[:], 1, 1, src[:], 2, 2, 3)
	testing.expect_value(t, dst[0], u32(0x60200040))
}

// test_stroke_line verifies the capsule and its antialiased cap.
@(test)
test_stroke_line :: proc(t: ^testing.T) {
	pixels: [100]u32
	c := canvas_make(pixels[:], 10, 10, 10)
	clear(&c, Color(0xff000000))
	stroke_line(&c, 2, 5, 8, 5, 2, Color(0xffffffff))
	testing.expect_value(t, pixels[45], u32(0xffffffff))
	testing.expect_value(t, pixels[55], u32(0xffffffff))
	testing.expect_value(t, pixels[15], u32(0xff000000))
	testing.expect(t, pixels[41] > 0xff000000 && pixels[41] < 0xffffffff)
}

// test_shape_circles verifies filled and stroked circles.
@(test)
test_shape_circles :: proc(t: ^testing.T) {
	pixels: [256]u32
	c := canvas_make(pixels[:], 16, 16, 16)
	clear(&c, Color(0xff000000))
	fill_circle(&c, 5, 5, 3, Color(0xffffffff))
	testing.expect_value(t, pixels[5 * 16 + 5], u32(0xffffffff))
	testing.expect_value(t, pixels[0], u32(0xff000000))
	clear(&c, Color(0xff000000))
	stroke_circle(&c, 8.5, 8.5, 5, 1, Color(0xffffffff))
	testing.expect_value(t, pixels[8 * 16 + 8], u32(0xff000000))
	testing.expect(t, (pixels[8 * 16 + 13] >> 16) & 255 > 0x80)
}

// test_triangle verifies triangle interior and exterior coverage.
@(test)
test_triangle :: proc(t: ^testing.T) {
	pixels: [100]u32
	c := canvas_make(pixels[:], 10, 10, 10)
	clear(&c, Color(0xff000000))
	fill_triangle(&c, {1, 1}, {8, 1}, {1, 8}, Color(0xffffffff))
	testing.expect_value(t, pixels[22], u32(0xffffffff))
	testing.expect_value(t, pixels[99], u32(0xff000000))
}

// test_stroke_rounded_rect verifies the border and rounded corner.
@(test)
test_stroke_rounded_rect :: proc(t: ^testing.T) {
	pixels: [144]u32
	c := canvas_make(pixels[:], 12, 12, 12)
	clear(&c, Color(0xff000000))
	stroke_rounded_rect(&c, {1, 1, 10, 10}, 3, 1, Color(0xffffffff))
	testing.expect_value(t, pixels[17], u32(0xffffffff))
	testing.expect_value(t, pixels[65], u32(0xff000000))
	testing.expect(t, pixels[13] != 0xffffffff)
	clear(&c, Color(0xff000000))
	stroke_rounded_rect(&c, {1, 1, 9, 9}, 3, 5, Color(0xffffffff))
	testing.expect_value(t, pixels[65], u32(0xffffffff))
}

// test_shape_clip verifies strokes respect the canvas clip.
@(test)
test_shape_clip :: proc(t: ^testing.T) {
	pixels: [100]u32
	c := canvas_make(pixels[:], 10, 10, 10)
	clear(&c, Color(0xff000000))
	set_clip(&c, {3, 3, 2, 2})
	stroke_line(&c, 0, 4, 10, 4, 2, Color(0xffffffff))
	testing.expect_value(t, pixels[42], u32(0xff000000))
	testing.expect_value(t, pixels[43], u32(0xffffffff))
}

// test_icons verifies every icon draws at multiple sizes and clipped positions.
@(test)
test_icons :: proc(t: ^testing.T) {
	pixels: [576]u32
	c := canvas_make(pixels[:], 24, 24, 24)
	for icon in Icon {
		clear(&c, Color(0xff000000))
		draw_icon(&c, icon, 0, 0, 24, Color(0xffffffff))
		changed := false
		for pixel in pixels {
			if pixel != 0xff000000 {
				changed = true
			}
		}
		testing.expect(t, changed)
		draw_icon(&c, icon, 0, 0, 12, Color(0xffffffff))
		draw_icon(&c, icon, -5, 0, 24, Color(0xffffffff))
	}
}

@(test)
test_icon_cache_rejects_huge_mask :: proc(t: ^testing.T) {
	cache: Icon_Cache
	testing.expect(t, icon_cache_init(&cache), "cache init")
	defer icon_cache_destroy(&cache)
	build := proc(user: rawptr, mask: []u8, w, h: i32) {}
	mask := icon_cache_mask(&cache, 1, 100000, 100000, build, nil)
	testing.expect(t, mask == nil, "huge mask rejected")
}
