#+build !js
package canvas

import "core:testing"

@(private)
path_test_canvas :: proc(w, h: i32) -> (Canvas, []u32) {
	pixels := make([]u32, int(w) * int(h), context.temp_allocator)
	c := canvas_make(pixels, w, h, w)
	return c, pixels
}

@(private)
alpha_at :: proc(pixels: []u32, w: i32, x, y: i32) -> u32 {
	return pixels[int(y) * int(w) + int(x)] >> 24
}

@(test)
test_fill_path_coverage :: proc(t: ^testing.T) {
	c, pixels := path_test_canvas(32, 32)
	pts := [][2]f32{{4, 4}, {28, 4}, {4, 28}}
	fill_path(&c, []Path_Subpath{{points = pts, closed = true}}, Color(0xffffffff))
	testing.expect_value(t, alpha_at(pixels, 32, 8, 8), u32(255))
	testing.expect_value(t, alpha_at(pixels, 32, 28, 28), u32(0))
	// Pixel (16,15) centre is on the hypotenuse: about half coverage.
	edge := alpha_at(pixels, 32, 16, 15)
	testing.expect(t, edge > 64 && edge < 192, "hypotenuse pixel partially covered")
}

@(test)
test_fill_path_hole_nonzero :: proc(t: ^testing.T) {
	c, pixels := path_test_canvas(32, 32)
	outer := [][2]f32{{4, 4}, {28, 4}, {28, 28}, {4, 28}}
	inner := [][2]f32{{10, 10}, {10, 22}, {22, 22}, {22, 10}}
	fill_path(&c, []Path_Subpath{{points = outer, closed = true}, {points = inner, closed = true}}, Color(0xffffffff))
	testing.expect_value(t, alpha_at(pixels, 32, 16, 16), u32(0))
	testing.expect_value(t, alpha_at(pixels, 32, 7, 16), u32(255))
}

@(test)
test_stroke_path_width_and_caps :: proc(t: ^testing.T) {
	c, pixels := path_test_canvas(36, 36)
	pts := [][2]f32{{4, 18}, {28, 18}}
	stroke_path(&c, []Path_Subpath{{points = pts}}, 3, Color(0xffffffff))
	testing.expect_value(t, alpha_at(pixels, 36, 16, 18), u32(255))
	testing.expect_value(t, alpha_at(pixels, 36, 16, 12), u32(0))
	// One pixel below centreline (dist 1.5 from stroke centre, half=1.5): partial to full.
	below := alpha_at(pixels, 36, 16, 19)
	testing.expect(t, below >= 127, "stroke edge pixel covered")
	// Round cap: just past the endpoint on the centreline is partial, far past is empty.
	cap := alpha_at(pixels, 36, 29, 18)
	testing.expect(t, cap > 0 && cap < 255, "round cap partial coverage")
	testing.expect_value(t, alpha_at(pixels, 36, 32, 18), u32(0))
}

@(test)
test_fill_path_respects_clip :: proc(t: ^testing.T) {
	c, pixels := path_test_canvas(32, 32)
	set_clip(&c, Rect{8, 8, 8, 8})
	pts := [][2]f32{{2, 2}, {30, 2}, {30, 30}, {2, 30}}
	fill_path(&c, []Path_Subpath{{points = pts, closed = true}}, Color(0xffffffff))
	testing.expect_value(t, alpha_at(pixels, 32, 12, 12), u32(255))
	testing.expect_value(t, alpha_at(pixels, 32, 4, 12), u32(0))
	testing.expect_value(t, alpha_at(pixels, 32, 12, 4), u32(0))
	reset_clip(&c)
}

@(test)
test_icon_cache_roundtrip :: proc(t: ^testing.T) {
	cache: Icon_Cache
	testing.expect(t, icon_cache_init(&cache), "cache init")
	defer icon_cache_destroy(&cache)
	builds := 0
	build := proc(user: rawptr, mask: []u8, w, h: i32) {
		counts := cast(^int)user
		counts^ += 1
		for &b in mask {
			b = 255
		}
	}
	m1 := icon_cache_mask(&cache, 7, 4, 4, build, &builds)
	m2 := icon_cache_mask(&cache, 7, 4, 4, build, &builds)
	testing.expect_value(t, builds, 1)
	testing.expect(t, raw_data(m1) == raw_data(m2), "same mask on hit")
	testing.expect_value(t, len(m1), 16)
	_ = icon_cache_mask(&cache, 8, 4, 4, build, &builds)
	testing.expect_value(t, builds, 2)
}