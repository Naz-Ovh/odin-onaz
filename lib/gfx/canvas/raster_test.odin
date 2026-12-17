// Scanline coverage rasterizer: fill rules, exact coverage,
// transforms, clipping, damage and zero allocation per fill.
#+build !js
#+private
package canvas

import "core:math"
import "core:mem"
import "core:testing"

@(private)
raster_alpha_at :: proc(pixels: []u32, w, x, y: i32) -> u32 {
	return pixels[int(y) * int(w) + int(x)] >> 24
}

@(private)
raster_canvas :: proc(pixels: []u32, w, h: i32) -> Canvas {
	c := canvas_make(pixels, w, h, w)
	clear(&c, Color(0))
	return c
}

@(test)
test_raster_half_pixel_coverage :: proc(t: ^testing.T) {
	pixels: [1024]u32
	c := raster_canvas(pixels[:], 32, 32)
	// Left edge at x=2.5: column 2 is exactly half covered.
	pts := [][2]f32{{2.5, 4}, {20, 4}, {20, 20}, {2.5, 20}}
	fill_path(&c, []Path_Subpath{{points = pts, closed = true}}, Color(0xffffffff))
	edge := raster_alpha_at(pixels[:], 32, 2, 10)
	testing.expect(t, edge > 110 && edge < 145, "half-covered edge pixel alpha")
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 3, 10), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 1, 10), u32(0))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 20, 10), u32(0))
}

@(test)
test_raster_square_hole_rules :: proc(t: ^testing.T) {
	outer := [][2]f32{{4, 4}, {28, 4}, {28, 28}, {4, 28}}
	// Inner square wound the same way as the outer.
	inner_same := [][2]f32{{10, 10}, {22, 10}, {22, 22}, {10, 22}}
	pixels: [1024]u32
	c := raster_canvas(pixels[:], 32, 32)
	fill_path_rule(&c, []Path_Subpath{{points = outer, closed = true}, {points = inner_same, closed = true}}, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 16, 16), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 7, 16), u32(255))
	clear(&c, Color(0))
	fill_path_rule(&c, []Path_Subpath{{points = outer, closed = true}, {points = inner_same, closed = true}}, Color(0xffffffff), .Even_Odd)
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 16, 16), u32(0))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 7, 16), u32(255))
}

@(test)
test_raster_star_fill_rules :: proc(t: ^testing.T) {
	// Pentagram: every second pentagon vertex, one closed contour.
	// The centre is wound twice.
	pts: [5][2]f32
	for i in 0 ..< 5 {
		angle := -f32(math.PI) / 2 + f32(i) * 4 * f32(math.PI) / 5
		pts[i] = {32 + 13 * math.cos(angle), 32 + 13 * math.sin(angle)}
	}
	pixels: [4096]u32
	c := raster_canvas(pixels[:], 64, 64)
	fill_path_rule(&c, []Path_Subpath{{points = pts[:], closed = true}}, Color(0xffffffff), .Nonzero)
	testing.expect_value(t, raster_alpha_at(pixels[:], 64, 32, 32), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 64, 32, 25), u32(255))
	clear(&c, Color(0))
	fill_path_rule(&c, []Path_Subpath{{points = pts[:], closed = true}}, Color(0xffffffff), .Even_Odd)
	testing.expect_value(t, raster_alpha_at(pixels[:], 64, 32, 32), u32(0))
	testing.expect_value(t, raster_alpha_at(pixels[:], 64, 32, 25), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 64, 2, 2), u32(0))
}

@(test)
test_raster_circle_cubics_match_sdf :: proc(t: ^testing.T) {
	pa: [1600]u32
	pb: [1600]u32
	ca := raster_canvas(pa[:], 40, 40)
	cb := raster_canvas(pb[:], 40, 40)
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_circle(&b, {20, 20}, 12))
	fill_path_builder(&ca, &b, Color(0xffffffff), .Nonzero)
	fill_circle(&cb, 20, 20, 12, Color(0xffffffff))
	worst: u32
	for y in 0 ..< 40 {
		for x in 0 ..< 40 {
			a := raster_alpha_at(pa[:], 40, i32(x), i32(y))
			s := raster_alpha_at(pb[:], 40, i32(x), i32(y))
			diff := a - s
			if s > a {
				diff = s - a
			}
			worst = max(worst, diff)
			dx := f32(x) + 0.5 - 20
			dy := f32(y) + 0.5 - 20
			dist := math.sqrt(dx * dx + dy * dy)
			if dist < 11 {
				testing.expect_value(t, a, u32(255))
			}
			if dist > 13 {
				testing.expect_value(t, a, u32(0))
			}
		}
	}
	testing.expect(t, worst <= 100, "cubic circle within tolerance of the SDF circle")
}

@(test)
test_raster_rotated_rect_via_transform :: proc(t: ^testing.T) {
	// fill_rect under rotation.
	pixels: [1024]u32
	c := raster_canvas(pixels[:], 32, 32)
	testing.expect(t, canvas_push_transform(&c))
	canvas_translate(&c, 16, 16)
	canvas_rotate(&c, f32(math.PI) / 4)
	fill_rect(&c, {-8, -8, 16, 16}, Color(0xffffffff))
	testing.expect(t, canvas_pop_transform(&c))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 16, 16), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 16, 24), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 16, 29), u32(0))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 2, 2), u32(0))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 29, 16), u32(0))
	// Builder rect under the same transform must agree.
	pb: [1024]u32
	cb := raster_canvas(pb[:], 32, 32)
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_rect(&b, -8, -8, 16, 16))
	testing.expect(t, canvas_push_transform(&cb))
	canvas_translate(&cb, 16, 16)
	canvas_rotate(&cb, f32(math.PI) / 4)
	fill_path_builder(&cb, &b, Color(0xffffffff), .Nonzero)
	testing.expect(t, canvas_pop_transform(&cb))
	for i in 0 ..< len(pixels) {
		testing.expect_value(t, pb[i], pixels[i])
	}
}

@(test)
test_raster_transformed_shapes :: proc(t: ^testing.T) {
	pixels: [576]u32
	c := raster_canvas(pixels[:], 24, 24)
	// Ellipse: a circle through a non-uniform scale.
	testing.expect(t, canvas_push_transform(&c))
	canvas_scale(&c, 2, 1)
	fill_circle(&c, 6, 12, 4, Color(0xffffffff))
	testing.expect(t, canvas_pop_transform(&c))
	testing.expect_value(t, raster_alpha_at(pixels[:], 24, 18, 12), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 24, 6, 17), u32(0))
	// Translated triangle.
	clear(&c, Color(0))
	testing.expect(t, canvas_push_transform(&c))
	canvas_translate(&c, 5, 0)
	fill_triangle(&c, {1, 1}, {8, 1}, {1, 8}, Color(0xffffffff))
	testing.expect(t, canvas_pop_transform(&c))
	testing.expect_value(t, raster_alpha_at(pixels[:], 24, 7, 2), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 24, 2, 2), u32(0))
	// Rotated rounded rect.
	clear(&c, Color(0))
	testing.expect(t, canvas_push_transform(&c))
	canvas_translate(&c, 12, 12)
	canvas_rotate(&c, f32(math.PI) / 4)
	fill_rounded_rect_corners(&c, {-8, -5, 16, 10}, corners_all(3), Color(0xffffffff))
	testing.expect(t, canvas_pop_transform(&c))
	testing.expect_value(t, raster_alpha_at(pixels[:], 24, 12, 12), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 24, 1, 1), u32(0))
}

@(test)
test_raster_clip_respected :: proc(t: ^testing.T) {
	pixels: [1024]u32
	c := raster_canvas(pixels[:], 32, 32)
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_rect(&b, 0, 0, 32, 32))
	set_clip(&c, {8, 8, 8, 8})
	fill_path_builder(&c, &b, Color(0xffffffff), .Even_Odd)
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 12, 12), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 7, 12), u32(0))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 12, 7), u32(0))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 16, 16), u32(0))
	reset_clip(&c)
}

@(test)
test_raster_damage_bounds :: proc(t: ^testing.T) {
	pixels: [1024]u32
	c := raster_canvas(pixels[:], 32, 32)
	storage: [4]Rect
	d: Damage
	testing.expect_value(t, damage_init(&d, storage[:], 32, 32), Damage_Error.None)
	canvas_set_damage(&c, &d)
	pts := [][2]f32{{4, 4}, {10, 4}, {10, 10}, {4, 10}}
	fill_path(&c, []Path_Subpath{{points = pts, closed = true}}, Color(0xffffffff))
	rects := damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0], Rect{4, 4, 6, 6})
	testing.expect_value(t, damage_reset(&d), Damage_Error.None)
	// Rotated fill: damage covers the centre, stays in bounds.
	testing.expect(t, canvas_push_transform(&c))
	canvas_translate(&c, 16, 16)
	canvas_rotate(&c, f32(math.PI) / 4)
	fill_rect(&c, {-8, -8, 16, 16}, Color(0xffffffff))
	testing.expect(t, canvas_pop_transform(&c))
	rects = damage_rects(&d)
	testing.expect(t, len(rects) >= 1, "rotated fill damages painted bounds")
	covers_centre := false
	for r in rects {
		testing.expect(t, r.x >= 0 && r.y >= 0 && r.x + r.w <= 32 && r.y + r.h <= 32)
		if 16 >= r.x && 16 < r.x + r.w && 16 >= r.y && 16 < r.y + r.h {
			covers_centre = true
		}
	}
	testing.expect(t, covers_centre, "damage covers the painted centre")
	canvas_set_damage(&c, nil)
}

@(test)
test_raster_tiny_scratch_window :: proc(t: ^testing.T) {
	// One caller cell forces x-windowed scanlines; coverage must
	// stay exact.
	pixels: [1024]u32
	c := raster_canvas(pixels[:], 32, 32)
	cell: Raster_Cell
	canvas_set_raster_scratch(&c, []Raster_Cell{cell})
	pts := [][2]f32{{2.5, 4}, {20, 4}, {20, 20}, {2.5, 20}}
	fill_path(&c, []Path_Subpath{{points = pts, closed = true}}, Color(0xffffffff))
	edge := raster_alpha_at(pixels[:], 32, 2, 10)
	testing.expect(t, edge > 110 && edge < 145, "windowed half coverage")
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 10, 10), u32(255))
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 21, 10), u32(0))
}

@(test)
test_raster_no_allocation_per_fill :: proc(t: ^testing.T) {
	pixels: [1024]u32
	c := raster_canvas(pixels[:], 32, 32)
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_circle(&b, {16, 16}, 10))
	pts := [][2]f32{{2, 2}, {14, 2}, {2, 14}}
	subs := []Path_Subpath{{points = pts, closed = true}}
	original := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, original)
	context.allocator = mem.tracking_allocator(&track)
	fill_path(&c, subs, Color(0xffffffff))
	fill_path_rule(&c, subs, Color(0xffffffff), .Even_Odd)
	fill_path_builder(&c, &b, Color(0xffffffff), .Nonzero)
	stroke_path(&c, subs, 2, Color(0xffffffff))
	testing.expect(t, canvas_push_transform(&c))
	canvas_rotate(&c, 0.5)
	fill_rect(&c, {4, 4, 8, 8}, Color(0xffffffff))
	testing.expect(t, canvas_pop_transform(&c))
	context.allocator = original
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	testing.expect_value(t, raster_alpha_at(pixels[:], 32, 16, 16), u32(255))
}

// test_raster_tiny_scratch_matches_full compares a 1-cell scratch
// (window per pixel) pixel-for-pixel against the default buffer
// on a diagonal-edged shape whose edges span many windows.
@(test)
test_raster_tiny_scratch_matches_full :: proc(t: ^testing.T) {
	pa: [4096]u32
	pb: [4096]u32
	ca := raster_canvas(pa[:], 64, 64)
	cb := raster_canvas(pb[:], 64, 64)
	cell: Raster_Cell
	canvas_set_raster_scratch(&cb, []Raster_Cell{cell})
	pts := [][2]f32{{4, 60}, {60, 8}, {58, 58}, {10, 30}}
	fill_path_rule(&ca, []Path_Subpath{{points = pts, closed = true}}, Color(0xffffffff), .Nonzero)
	fill_path_rule(&cb, []Path_Subpath{{points = pts, closed = true}}, Color(0xffffffff), .Nonzero)
	for i in 0 ..< len(pa) {
		testing.expect_value(t, pb[i], pa[i])
	}
	painted := false
	for px in pa {
		if px != 0 {
			painted = true
		}
	}
	testing.expect(t, painted, "shape painted something")
}
