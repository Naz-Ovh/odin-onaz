// C5 clipping: path/mask/rect clip stack, nesting, pop restore.
#+build !js
package canvas

import "core:mem"
import "core:testing"

@(private)
clip_alpha :: proc(pixels: []u32, w, x, y: i32) -> u32 {
	return pixels[int(y) * int(w) + int(x)] >> 24
}

@(private)
clip_test_canvas :: proc(w, h: i32) -> (Canvas, []u32) {
	pixels := make([]u32, int(w) * int(h), context.temp_allocator)
	c := canvas_make(pixels, w, h, w)
	clear(&c, Color(0))
	return c, pixels
}

@(test)
test_clip_path_restricts_fill :: proc(t: ^testing.T) {
	c, pixels := clip_test_canvas(32, 32)
	mask: [1024]u8
	rect := [][2]f32{{8, 8}, {24, 8}, {24, 24}, {8, 24}}
	subs := []Path_Subpath{{points = rect, closed = true}}
	testing.expect(t, canvas_clip_path(&c, subs, .Nonzero, mask[:]), "path clip pushes")
	testing.expect_value(t, canvas_clip_depth(&c), 1)
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 12, 12), u32(255))
	testing.expect_value(t, clip_alpha(pixels, 32, 23, 23), u32(255))
	testing.expect_value(t, clip_alpha(pixels, 32, 4, 12), u32(0))
	testing.expect_value(t, clip_alpha(pixels, 32, 24, 12), u32(0))
	testing.expect_value(t, clip_alpha(pixels, 32, 12, 24), u32(0))
	// Pop restores the unclipped state.
	testing.expect(t, canvas_pop_clip(&c))
	testing.expect_value(t, canvas_clip_depth(&c), 0)
	clear(&c, Color(0))
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 4, 12), u32(255))
	// Pop on an empty stack is a no-op false.
	testing.expect(t, !canvas_pop_clip(&c))
}

@(test)
test_clip_nested_intersects :: proc(t: ^testing.T) {
	c, pixels := clip_test_canvas(32, 32)
	mask_a: [1024]u8
	mask_b: [1024]u8
	a := [][2]f32{{0, 0}, {24, 0}, {24, 24}, {0, 24}}
	b := [][2]f32{{12, 12}, {32, 12}, {32, 32}, {12, 32}}
	testing.expect(t, canvas_clip_path(&c, []Path_Subpath{{points = a, closed = true}}, .Nonzero, mask_a[:]))
	testing.expect(t, canvas_clip_path(&c, []Path_Subpath{{points = b, closed = true}}, .Nonzero, mask_b[:]))
	testing.expect_value(t, canvas_clip_depth(&c), 2)
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 16, 16), u32(255))
	testing.expect_value(t, clip_alpha(pixels, 32, 6, 16), u32(0))
	testing.expect_value(t, clip_alpha(pixels, 32, 28, 28), u32(0))
	// One pop: only clip A applies now.
	testing.expect(t, canvas_pop_clip(&c))
	clear(&c, Color(0))
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 6, 16), u32(255))
	testing.expect_value(t, clip_alpha(pixels, 32, 28, 28), u32(0))
	testing.expect(t, canvas_pop_clip(&c))
	testing.expect_value(t, canvas_clip_depth(&c), 0)
}

@(test)
test_clip_rect_stack_and_mask_levels :: proc(t: ^testing.T) {
	c, pixels := clip_test_canvas(32, 32)
	// Rect pushes intersect (unlike set_clip, which replaces).
	testing.expect(t, canvas_push_clip_rect(&c, {4, 4, 8, 8}))
	testing.expect(t, canvas_push_clip_rect(&c, {8, 0, 20, 20}))
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 10, 6), u32(255))
	testing.expect_value(t, clip_alpha(pixels, 32, 6, 6), u32(0))
	testing.expect_value(t, clip_alpha(pixels, 32, 14, 6), u32(0))
	testing.expect(t, canvas_pop_clip(&c))
	clear(&c, Color(0))
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 6, 6), u32(255))
	testing.expect_value(t, clip_alpha(pixels, 32, 14, 6), u32(0))
	canvas_clip_reset(&c)
	testing.expect_value(t, canvas_clip_depth(&c), 0)
	// A half-coverage mask level halves the painted alpha.
	clear(&c, Color(0))
	half: [1024]u8
	for i in 0 ..< len(half) {
		half[i] = 128
	}
	testing.expect(t, canvas_push_clip_mask(&c, half[:]))
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	a := clip_alpha(pixels, 32, 16, 16)
	testing.expect(t, a > 110 && a < 145, "half mask gives half coverage")
	testing.expect(t, canvas_pop_clip(&c))
	// Bad masks are rejected without state change.
	bad: [16]u8
	testing.expect(t, !canvas_push_clip_mask(&c, bad[:]))
	testing.expect_value(t, canvas_clip_depth(&c), 0)
}

@(test)
test_clip_path_builder_restricts_stroke_and_fill :: proc(t: ^testing.T) {
	c, pixels := clip_test_canvas(32, 32)
	mask: [1024]u8
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_rect(&b, 0, 8, 32, 16))
	testing.expect(t, canvas_clip_path_builder(&c, &b, .Nonzero, mask[:]))
	line := [][2]f32{{2, 16}, {30, 16}}
	stroke_path(&c, []Path_Subpath{{points = line}}, 4, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 16, 16), u32(255))
	clear(&c, Color(0))
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect_value(t, clip_alpha(pixels, 32, 16, 4), u32(0))
	testing.expect_value(t, clip_alpha(pixels, 32, 16, 12), u32(255))
	testing.expect(t, canvas_pop_clip(&c))
}

@(test)
test_clip_paint_stroke_no_allocation :: proc(t: ^testing.T) {
	pixels: [1024]u32
	c := canvas_make(pixels[:], 32, 32, 32)
	clear(&c, Color(0))
	mask: [1024]u8
	stops := [2]Gradient_Stop{
		{offset = 0, color = rgba(0, 0, 0, 255)},
		{offset = 1, color = rgba(255, 255, 255, 255)},
	}
	grad := paint_linear(0, 0, 32, 0, stops[:])
	rect_pts := [][2]f32{{2, 2}, {30, 2}, {30, 30}, {2, 30}}
	rect_subs := []Path_Subpath{{points = rect_pts, closed = true}}
	line_pts := [][2]f32{{4, 16}, {28, 16}}
	line_subs := []Path_Subpath{{points = line_pts}}
	dash := []f32{4, 3}
	style := stroke_style_make(3, .Miter, .Butt)
	style.dash = dash
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_rect(&b, 4, 4, 24, 24))
	// Setup-state before the tracked region.
	canvas_set_blend_mode(&c, .Multiply)
	canvas_set_global_alpha(&c, 200)
	clip_rect := [][2]f32{{8, 8}, {24, 8}, {24, 24}, {8, 24}}
	clip_subs := []Path_Subpath{{points = clip_rect, closed = true}}
	original := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, original)
	context.allocator = mem.tracking_allocator(&track)
	fill_path_paint(&c, rect_subs, grad)
	stroke_path_paint(&c, line_subs, style, grad)
	fill_rect_paint(&c, {2, 2, 28, 28}, grad)
	fill_path_builder_paint(&c, &b, grad, .Nonzero)
	testing.expect(t, canvas_clip_path(&c, clip_subs, .Nonzero, mask[:]))
	fill_rect(&c, {0, 0, 32, 32}, Color(0xffffffff))
	testing.expect(t, canvas_pop_clip(&c))
	context.allocator = original
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
}

