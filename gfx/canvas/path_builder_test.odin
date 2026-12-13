// Path builder verbs, arc decomposition and adaptive flattening.
#+build !js
#+private
package canvas

import "core:math"
import "core:testing"

@(private)
builder_alpha_at :: proc(pixels: []u32, w, x, y: i32) -> u32 {
	return pixels[int(y) * int(w) + int(x)] >> 24
}

@(test)
test_path_builder_rect_fill :: proc(t: ^testing.T) {
	pixels: [256]u32
	c := canvas_make(pixels[:], 16, 16, 16)
	b: Path_Builder
	testing.expect(t, path_builder_init(&b))
	defer path_builder_free(&b)
	testing.expect(t, path_rect(&b, 4, 4, 8, 8))
	fill_path_builder(&c, &b, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 8, 8), u32(255))
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 4, 4), u32(255))
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 2, 8), u32(0))
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 12, 12), u32(0))
}

@(test)
test_path_builder_zero_value_and_clear :: proc(t: ^testing.T) {
	pixels: [256]u32
	c := canvas_make(pixels[:], 16, 16, 16)
	// No path_builder_init: the zero builder must still work.
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_move_to(&b, {2, 2}))
	testing.expect(t, path_line_to(&b, {14, 2}))
	testing.expect(t, path_line_to(&b, {2, 14}))
	testing.expect(t, path_close(&b))
	fill_path_builder(&c, &b, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 4, 4), u32(255))
	path_builder_clear(&b)
	testing.expect_value(t, path_builder_count(&b), 0)
	clear(&c, Color(0))
	fill_path_builder(&c, &b, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 4, 4), u32(0))
}

@(test)
test_path_builder_quad_flatten :: proc(t: ^testing.T) {
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_move_to(&b, {0, 0}))
	testing.expect(t, path_quad_to(&b, {5, 10}, {10, 0}))
	loose, ok_loose := path_builder_flatten(&b, 2.0)
	testing.expect(t, ok_loose)
	defer flattened_path_free(&loose)
	testing.expect_value(t, len(loose.subpaths), 1)
	testing.expect(t, len(loose.points) >= 2 && len(loose.points) < 12, "loose flattening stays coarse")
	tight, ok_tight := path_builder_flatten(&b, 0.05)
	testing.expect(t, ok_tight)
	defer flattened_path_free(&tight)
	testing.expect(t, len(tight.points) > len(loose.points) * 2, "tight tolerance subdivides more")
	pts := tight.subpaths[0].points
	testing.expect(t, pts[0] == [2]f32{0, 0}, "starts at the move point")
	testing.expect(t, pts[len(pts) - 1] == [2]f32{10, 0}, "ends at the curve end")
	apex: f32
	for p in pts {
		apex = max(apex, p[1])
		testing.expect(t, p[1] <= 5.01, "curve stays within tolerance of y=5 apex")
	}
	testing.expect(t, apex > 4.5, "flattening reaches the curve apex")
}

@(test)
test_path_builder_cubic_flatten :: proc(t: ^testing.T) {
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_move_to(&b, {0, 0}))
	testing.expect(t, path_cubic_to(&b, {0, 10}, {10, -10}, {10, 0}))
	loose, ok_loose := path_builder_flatten(&b, 1.0)
	testing.expect(t, ok_loose)
	defer flattened_path_free(&loose)
	tight, ok_tight := path_builder_flatten(&b, 0.05)
	testing.expect(t, ok_tight)
	defer flattened_path_free(&tight)
	testing.expect(t, len(tight.points) > len(loose.points), "tighter tolerance subdivides more")
	pts := tight.subpaths[0].points
	testing.expect(t, pts[0] == [2]f32{0, 0})
	testing.expect(t, pts[len(pts) - 1] == [2]f32{10, 0})
}

@(test)
test_path_builder_arc_flatten :: proc(t: ^testing.T) {
	b: Path_Builder
	defer path_builder_free(&b)
	// Clockwise (y-down) from angle 0 to pi is the lower semicircle.
	testing.expect(t, path_arc_to(&b, {10, 10}, 5, 0, f32(math.PI), true))
	flat, ok := path_builder_flatten(&b, 0.1)
	testing.expect(t, ok)
	defer flattened_path_free(&flat)
	pts := flat.subpaths[0].points
	testing.expect(t, len(pts) > 4, "arc flattens to several points")
	for p in pts {
		testing.expect(t, p[1] >= 9.99, "lower semicircle stays below centre")
		dist := math.sqrt((p[0] - 10) * (p[0] - 10) + (p[1] - 10) * (p[1] - 10))
		testing.expect(t, abs(dist - 5) < 0.15, "points lie on the circle")
	}
	testing.expect(t, abs(pts[0][0] - 15) < 0.001 && abs(pts[0][1] - 10) < 0.001, "arc starts at angle 0")
	last := pts[len(pts) - 1]
	testing.expect(t, abs(last[0] - 5) < 0.001 && abs(last[1] - 10) < 0.001, "arc ends at angle pi")
}

@(test)
test_path_builder_arc_implicit_line :: proc(t: ^testing.T) {
	pixels: [400]u32
	c := canvas_make(pixels[:], 20, 20, 20)
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_move_to(&b, {2, 18}))
	// Arc start (15,10) differs from the current point: a line joins.
	testing.expect(t, path_arc_to(&b, {10, 10}, 5, 0, f32(math.TAU), true))
	testing.expect(t, path_close(&b))
	fill_path_builder(&c, &b, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, builder_alpha_at(pixels[:], 20, 10, 10), u32(255))
	testing.expect_value(t, builder_alpha_at(pixels[:], 20, 19, 2), u32(0))
}

@(test)
test_path_builder_first_line_is_move :: proc(t: ^testing.T) {
	pixels: [256]u32
	c := canvas_make(pixels[:], 16, 16, 16)
	b: Path_Builder
	defer path_builder_free(&b)
	// No move: the first line_to acts as the move (fill closes it).
	testing.expect(t, path_line_to(&b, {2, 2}))
	testing.expect(t, path_line_to(&b, {14, 2}))
	testing.expect(t, path_line_to(&b, {2, 14}))
	fill_path_builder(&c, &b, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 4, 4), u32(255))
	testing.expect_value(t, builder_alpha_at(pixels[:], 16, 14, 14), u32(0))
}

@(test)
test_path_builder_rejects_bad_input :: proc(t: ^testing.T) {
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, !path_move_to(&b, {math.INF_F32, 0}), "non-finite move rejected")
	testing.expect(t, !path_circle(&b, {0, 0}, -1), "negative radius rejected")
	testing.expect(t, !path_arc_to(&b, {0, 0}, -1, 0, 1, true), "negative arc radius rejected")
	testing.expect_value(t, path_builder_count(&b), 0)
	testing.expect(t, path_close(&b), "closing an empty builder is a no-op")
	testing.expect_value(t, path_builder_count(&b), 0)
}

// test_path_builder_circle_fill fills a full cubic circle.
@(test)
test_path_builder_circle_fill :: proc(t: ^testing.T) {
	pixels: [1024]u32
	c := canvas_make(pixels[:], 32, 32, 32)
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_circle(&b, {16, 16}, 10))
	fill_path_builder(&c, &b, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, builder_alpha_at(pixels[:], 32, 16, 16), u32(255))
	testing.expect_value(t, builder_alpha_at(pixels[:], 32, 16, 7), u32(255))
	testing.expect_value(t, builder_alpha_at(pixels[:], 32, 16, 5), u32(0))
	testing.expect_value(t, builder_alpha_at(pixels[:], 32, 2, 2), u32(0))
}
