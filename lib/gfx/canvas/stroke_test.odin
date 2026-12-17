// C3 stroker: joins, caps, dashes, hairlines, transforms.
#+build !js
package canvas

import "core:math"
import "core:testing"

@(private)
stroke_test_canvas :: proc(w, h: i32) -> (Canvas, []u32) {
	pixels := make([]u32, int(w) * int(h), context.temp_allocator)
	c := canvas_make(pixels, w, h, w)
	clear(&c, Color(0))
	return c, pixels
}

@(private)
stroke_alpha :: proc(pixels: []u32, w, x, y: i32) -> u32 {
	return pixels[int(y) * int(w) + int(x)] >> 24
}

@(test)
test_stroke_caps_round_square_butt :: proc(t: ^testing.T) {
	pts := [][2]f32{{8, 16}, {24, 16}}
	subs := []Path_Subpath{{points = pts}}
	// Round cap extends half width (2px) past the endpoint.
	c, pixels := stroke_test_canvas(40, 32)
	stroke_path_paint(&c, subs, stroke_style_make(4, .Miter, .Round), paint_solid(Color(0xffffffff)))
	testing.expect(t, stroke_alpha(pixels, 40, 25, 16) > 64, "round cap paints past endpoint")
	testing.expect_value(t, stroke_alpha(pixels, 40, 26, 16), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 40, 27, 16), u32(0))
	// Butt cap stops flush at the endpoint.
	c2, p2 := stroke_test_canvas(40, 32)
	stroke_path_paint(&c2, subs, stroke_style_make(4, .Miter, .Butt), paint_solid(Color(0xffffffff)))
	testing.expect_value(t, stroke_alpha(p2, 40, 23, 16), u32(255))
	testing.expect_value(t, stroke_alpha(p2, 40, 24, 16), u32(0))
	// Square cap extends half width with flat corners.
	c3, p3 := stroke_test_canvas(40, 32)
	stroke_path_paint(&c3, subs, stroke_style_make(4, .Miter, .Square), paint_solid(Color(0xffffffff)))
	testing.expect_value(t, stroke_alpha(p3, 40, 25, 14), u32(255))
	testing.expect_value(t, stroke_alpha(p3, 40, 26, 16), u32(0))
}

@(test)
test_stroke_miter_bevel_round_and_limit :: proc(t: ^testing.T) {
	// Spike pointing east: vertex (30,16), arms to (10,26) and
	// (10,6). Interior angle ~53 degrees, miter ratio ~2.24.
	// Bevel edge is the vertical-ish line near x=30.9; the miter
	// tip reaches x~34.5; a round join reaches x=32 (radius 2).
	// Pixel (32,16) is inside only the miter.
	pts := [][2]f32{{10, 26}, {30, 16}, {10, 6}}
	subs := []Path_Subpath{{points = pts}}
	paint := paint_solid(Color(0xffffffff))
	cm, pm := stroke_test_canvas(48, 32)
	stroke_path_paint(&cm, subs, stroke_style_make(4, .Miter, .Butt, 10), paint)
	testing.expect(t, stroke_alpha(pm, 48, 32, 16) > 30, "miter tip paints beyond bevel edge")
	cb, pb := stroke_test_canvas(48, 32)
	stroke_path_paint(&cb, subs, stroke_style_make(4, .Bevel, .Butt), paint)
	testing.expect_value(t, stroke_alpha(pb, 48, 32, 16), u32(0))
	testing.expect(t, stroke_alpha(pb, 48, 30, 16) > 100, "bevel join paints up to its edge")
	// Miter limit below the ratio (2.24) falls back to bevel.
	cl, pl := stroke_test_canvas(48, 32)
	stroke_path_paint(&cl, subs, stroke_style_make(4, .Miter, .Butt, 1.5), paint)
	testing.expect_value(t, stroke_alpha(pl, 48, 32, 16), u32(0))
	// Round join fills between bevel edge and radius.
	cr, pr := stroke_test_canvas(48, 32)
	stroke_path_paint(&cr, subs, stroke_style_make(4, .Round, .Butt), paint)
	testing.expect(t, stroke_alpha(pr, 48, 31, 16) > 20, "round join paints past bevel edge")
	testing.expect_value(t, stroke_alpha(pr, 48, 32, 16), u32(0))
	_ = math.PI
}

@(test)
test_stroke_dash_pattern_and_offset :: proc(t: ^testing.T) {
	pts := [][2]f32{{4, 10}, {36, 10}}
	subs := []Path_Subpath{{points = pts}}
	paint := paint_solid(Color(0xffffffff))
	// Dash [6,4]: on x in [4,10], off [10,14], on [14,20].
	c, pixels := stroke_test_canvas(40, 20)
	style := stroke_style_make(2, .Miter, .Butt)
	style.dash = []f32{6, 4}
	stroke_path_paint(&c, subs, style, paint)
	testing.expect_value(t, stroke_alpha(pixels, 40, 6, 10), u32(255))
	testing.expect_value(t, stroke_alpha(pixels, 40, 9, 10), u32(255))
	testing.expect_value(t, stroke_alpha(pixels, 40, 10, 10), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 40, 12, 10), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 40, 15, 10), u32(255))
	// Offset 3: on [4,7], off [7,11], on [11,17].
	c2, p2 := stroke_test_canvas(40, 20)
	style2 := style
	style2.dash_offset = 3
	stroke_path_paint(&c2, subs, style2, paint)
	testing.expect_value(t, stroke_alpha(p2, 40, 5, 10), u32(255))
	testing.expect_value(t, stroke_alpha(p2, 40, 9, 10), u32(0))
	testing.expect_value(t, stroke_alpha(p2, 40, 12, 10), u32(255))
	// Offset wraps by the pattern total (10): offset 13 == 3.
	c3, p3 := stroke_test_canvas(40, 20)
	style3 := style
	style3.dash_offset = 13
	stroke_path_paint(&c3, subs, style3, paint)
	testing.expect_value(t, stroke_alpha(p3, 40, 5, 10), u32(255))
	testing.expect_value(t, stroke_alpha(p3, 40, 9, 10), u32(0))
}

@(test)
test_stroke_dash_walker_intervals :: proc(t: ^testing.T) {
	pts := [][2]f32{{0, 0}, {20, 0}}
	style := stroke_style_make(2)
	style.dash = []f32{4, 2}
	style.dash_offset = 1
	transform := AFFINE_IDENTITY
	norm, ok := stroke_normalize(style, transform)
	testing.expect(t, ok, "dash style normalizes")
	walk: Stroke_Dash_Walk
	stroke_dash_walk_init(&walk, pts[:], false, 20, &norm)
	want := [4][2]f32{{0, 3}, {5, 9}, {11, 15}, {17, 20}}
	for w in want {
		a, b, iok := stroke_dash_next_interval(&walk)
		testing.expect(t, iok, "dash interval present")
		testing.expect(t, abs(a - w[0]) < 0.001 && abs(b - w[1]) < 0.001, "dash interval bounds")
	}
	_, _, iok := stroke_dash_next_interval(&walk)
	testing.expect(t, !iok, "dash walker exhausted")
}

@(test)
test_stroke_hairlines :: proc(t: ^testing.T) {
	// Width 0 is a 1-device-pixel hairline: line on the y=16
	// pixel boundary splits coverage evenly between rows 15/16.
	c, pixels := stroke_test_canvas(32, 32)
	pts := [][2]f32{{4, 16}, {28, 16}}
	hairline_style := stroke_style_make(0, .Round, .Round)
	stroke_path_paint(&c, []Path_Subpath{{points = pts}}, hairline_style, paint_solid(Color(0xffffffff)))
	for y in ([2]i32{15, 16}) {
		a := stroke_alpha(pixels, 32, 16, y)
		testing.expect(t, a > 100 && a < 160, "hairline splits boundary row coverage")
	}
	testing.expect_value(t, stroke_alpha(pixels, 32, 16, 14), u32(0))
	// Fractional width 0.5 centred on row 12 covers it by half.
	c2, p2 := stroke_test_canvas(32, 32)
	pts2 := [][2]f32{{4, 12.5}, {28, 12.5}}
	style := stroke_style_make(0.5, .Miter, .Butt)
	stroke_path_paint(&c2, []Path_Subpath{{points = pts2}}, style, paint_solid(Color(0xffffffff)))
	a := stroke_alpha(p2, 32, 16, 12)
	testing.expect(t, a > 100 && a < 160, "0.5px line covers centred row by half")
	testing.expect_value(t, stroke_alpha(p2, 32, 16, 11), u32(0))
	testing.expect_value(t, stroke_alpha(p2, 32, 16, 13), u32(0))
}

@(test)
test_stroke_width_is_user_space_under_transform :: proc(t: ^testing.T) {
	c, pixels := stroke_test_canvas(64, 32)
	testing.expect(t, canvas_push_transform(&c))
	canvas_scale(&c, 2, 2)
	pts := [][2]f32{{4, 8}, {20, 8}}
	stroke_path(&c, []Path_Subpath{{points = pts}}, 2, Color(0xffffffff))
	testing.expect(t, canvas_pop_transform(&c))
	// Device: y=16, width 4 (user 2 * scale 2): rows 14..17.
	testing.expect_value(t, stroke_alpha(pixels, 64, 16, 17), u32(255))
	testing.expect_value(t, stroke_alpha(pixels, 64, 16, 18), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 64, 16, 13), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 64, 16, 14), u32(255))
}

@(test)
test_stroke_closed_ring_and_dot :: proc(t: ^testing.T) {
	c, pixels := stroke_test_canvas(32, 32)
	square := [][2]f32{{8, 8}, {24, 8}, {24, 24}, {8, 24}}
	stroke_path(&c, []Path_Subpath{{points = square, closed = true}}, 3, Color(0xffffffff))
	testing.expect_value(t, stroke_alpha(pixels, 32, 16, 16), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 32, 16, 8), u32(255))
	testing.expect(t, stroke_alpha(pixels, 32, 8, 8) > 0, "closed corner miter/round paints")
	// Zero-length subpath with round cap draws a dot.
	c2, p2 := stroke_test_canvas(32, 32)
	dot := [][2]f32{{16, 16}}
	style := stroke_style_make(4, .Miter, .Round)
	stroke_path_paint(&c2, []Path_Subpath{{points = dot}}, style, paint_solid(Color(0xffffffff)))
	testing.expect(t, stroke_alpha(p2, 32, 16, 16) == 255, "dot centre painted")
	testing.expect_value(t, stroke_alpha(p2, 32, 20, 16), u32(0))
}

@(private)
stroke_render :: proc(points: [][2]f32, closed: bool, style: Stroke_Style, w, h: i32) -> []u32 {
	c, pixels := stroke_test_canvas(w, h)
	stroke_path_paint(&c, []Path_Subpath{{points = points, closed = closed}}, style, paint_solid(Color(0xffffffff)))
	return pixels
}

// stroke_expect_same asserts two renders are byte-identical, naming
// the first differing pixel.
@(private)
stroke_expect_same :: proc(t: ^testing.T, msg: string, want, got: []u32) {
	testing.expect_value(t, len(got), len(want))
	for i in 0 ..< min(len(want), len(got)) {
		if got[i] != want[i] {
			testing.expectf(t, false, "%s: pixel %d is %#08x, want %#08x", msg, i, got[i], want[i])
			return
		}
	}
}

@(test)
test_stroke_closed_duplicate_point_circle :: proc(t: ^testing.T) {
	// A closed contour whose last point repeats the first (common
	// SVG output: M a ... L a Z) must stroke pixel-identically to
	// the same contour without the duplicate. The duplicate is a
	// zero-length closing segment: joins are taken between real
	// neighbouring segments, including at the seam.
	CIRCLE_N :: 64
	circle: [CIRCLE_N][2]f32
	repeated: [CIRCLE_N + 1][2]f32
	for i in 0 ..< CIRCLE_N {
		angle := f32(math.TAU) * f32(i) / f32(CIRCLE_N)
		circle[i] = {48 + 32 * math.cos(angle), 48 + 32 * math.sin(angle)}
		repeated[i] = circle[i]
	}
	repeated[CIRCLE_N] = circle[0]
	for join in ([2]Line_Join{.Miter, .Round}) {
		style := stroke_style_make(7, join, .Butt)
		stroke_expect_same(
			t,
			"circle with duplicated closing point",
			stroke_render(circle[:], true, style, 96, 96),
			stroke_render(repeated[:], true, style, 96, 96),
		)
	}
}

@(test)
test_stroke_closed_duplicate_point_polygon :: proc(t: ^testing.T) {
	// The 4-point square with a repeated closing point must match
	// the plain square (this used to lose half its outline), and a
	// repeated interior point must be merged the same way.
	square := [][2]f32{{16, 16}, {80, 16}, {80, 80}, {16, 80}}
	closing_dup := [][2]f32{{16, 16}, {80, 16}, {80, 80}, {16, 80}, {16, 16}}
	interior_dup := [][2]f32{{16, 16}, {80, 16}, {80, 16}, {80, 80}, {16, 80}}
	for join in ([2]Line_Join{.Miter, .Round}) {
		style := stroke_style_make(7, join, .Butt)
		plain := stroke_render(square, true, style, 96, 96)
		stroke_expect_same(
			t,
			"square with duplicated closing point",
			plain,
			stroke_render(closing_dup, true, style, 96, 96),
		)
		stroke_expect_same(
			t,
			"square with repeated interior point",
			plain,
			stroke_render(interior_dup, true, style, 96, 96),
		)
	}
}

@(test)
test_stroke_closed_duplicate_point_dash :: proc(t: ^testing.T) {
	// Dashed closed contours walk arclength, and a zero-length
	// closing segment adds no length: the seams must match too.
	rect := [][2]f32{{16, 16}, {80, 16}, {80, 80}, {16, 80}}
	repeated := [][2]f32{{16, 16}, {80, 16}, {80, 80}, {16, 80}, {16, 16}}
	style := stroke_style_make(6, .Miter, .Butt)
	style.dash = []f32{9, 5}
	style.dash_offset = 3
	stroke_expect_same(
		t,
		"dashed square with duplicated closing point",
		stroke_render(rect, true, style, 96, 96),
		stroke_render(repeated, true, style, 96, 96),
	)
}

@(test)
test_stroke_degenerate_repeated_points :: proc(t: ^testing.T) {
	// A contour of repeated identical points is a zero-length
	// subpath: no crash. By cap rule a butt cap draws nothing and
	// round/square caps draw the zero-length dot, for open and
	// closed contours alike.
	same := [][2]f32{{48, 48}, {48, 48}, {48, 48}, {48, 48}}
	for closed in ([2]bool{false, true}) {
		butt := stroke_render(same, closed, stroke_style_make(8, .Miter, .Butt), 96, 96)
		for alpha in butt {
			testing.expect_value(t, alpha, u32(0))
		}
		round := stroke_render(same, closed, stroke_style_make(8, .Miter, .Round), 96, 96)
		testing.expect_value(t, stroke_alpha(round, 96, 48, 48), u32(255))
		testing.expect_value(t, stroke_alpha(round, 96, 54, 48), u32(0))
		square := stroke_render(same, closed, stroke_style_make(8, .Miter, .Square), 96, 96)
		testing.expect_value(t, stroke_alpha(square, 96, 51, 48), u32(255))
		testing.expect_value(t, stroke_alpha(square, 96, 53, 48), u32(0))
	}
	// A closed contour with only two distinct vertices (a there and
	// back line) has no loop to outline; it strokes as the single
	// line between them, with caps.
	line := [][2]f32{{16, 48}, {80, 48}}
	back := [][2]f32{{16, 48}, {80, 48}, {16, 48}}
	for cap in ([2]Line_Cap{.Butt, .Round}) {
		style := stroke_style_make(8, .Round, cap)
		stroke_expect_same(
			t,
			"collapsed closed contour strokes as a line",
			stroke_render(line, false, style, 96, 96),
			stroke_render(back, true, style, 96, 96),
		)
	}
}

@(test)
test_stroke_builder :: proc(t: ^testing.T) {
	c, pixels := stroke_test_canvas(32, 32)
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_rect(&b, 8, 8, 16, 16))
	style := stroke_style_make(2, .Miter, .Butt)
	ok := stroke_path_builder_paint(&c, &b, style, paint_solid(Color(0xffffffff)), context.temp_allocator)
	testing.expect(t, ok, "builder stroke succeeds")
	testing.expect_value(t, stroke_alpha(pixels, 32, 16, 16), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 32, 16, 8), u32(255))
}


@(test)
test_stroke_closed_dash_seam_merges :: proc(t: ^testing.T) {
	// Perimeter 64, dash [10,6] offset 4: a dash run crosses the
	// seam corner (8,10). The merged run joins there with a
	// miter, painting the outer corner pixel (7,9) that two
	// butt-capped pieces would leave empty.
	c, pixels := stroke_test_canvas(32, 40)
	rect := [][2]f32{{8, 10}, {24, 10}, {24, 26}, {8, 26}}
	style := stroke_style_make(2, .Miter, .Butt)
	style.dash = []f32{10, 6}
	style.dash_offset = 4
	stroke_path_paint(&c, []Path_Subpath{{points = rect, closed = true}}, style, paint_solid(Color(0xffffffff)))
	testing.expect_value(t, stroke_alpha(pixels, 32, 7, 9), u32(255))
	testing.expect_value(t, stroke_alpha(pixels, 32, 10, 10), u32(255))
	testing.expect_value(t, stroke_alpha(pixels, 32, 16, 10), u32(0))
	testing.expect_value(t, stroke_alpha(pixels, 32, 8, 20), u32(255))
	testing.expect_value(t, stroke_alpha(pixels, 32, 24, 20), u32(0))
}

@(test)
test_stroke_negative_offset_and_bad_width :: proc(t: ^testing.T) {
	pts := [][2]f32{{4, 10}, {36, 10}}
	subs := []Path_Subpath{{points = pts}}
	paint := paint_solid(Color(0xffffffff))
	// Offset -7 wraps to offset 3 for pattern total 10.
	c, pixels := stroke_test_canvas(40, 20)
	style := stroke_style_make(2, .Miter, .Butt)
	style.dash = []f32{6, 4}
	style.dash_offset = -7
	stroke_path_paint(&c, subs, style, paint)
	testing.expect_value(t, stroke_alpha(pixels, 40, 5, 10), u32(255))
	testing.expect_value(t, stroke_alpha(pixels, 40, 9, 10), u32(0))
	// Negative width draws nothing.
	c2, p2 := stroke_test_canvas(40, 20)
	stroke_path_paint(&c2, subs, stroke_style_make(-2, .Miter, .Butt), paint)
	testing.expect_value(t, stroke_alpha(p2, 40, 16, 10), u32(0))
}

@(test)
test_stroke_legacy_width_zero_draws_nothing :: proc(t: ^testing.T) {
	pts := [][2]f32{{4, 16}, {28, 16}}
	subs := []Path_Subpath{{points = pts}}
	white := Color(0xffffffff)
	c, pixels := stroke_test_canvas(32, 32)
	stroke_path(&c, subs, 0, white)
	stroke_polyline(&c, pts, 0, white)
	stroke_line(&c, 4, 16, 28, 16, 0, white)
	for yi in 0 ..< 32 {
		for xi in 0 ..< 32 {
			testing.expect_value(t, stroke_alpha(pixels, 32, i32(xi), i32(yi)), u32(0))
		}
	}
	// The new API keeps the hairline-at-0 behaviour, and a
	// positive legacy width still draws.
	style := stroke_style_make(0, .Miter, .Butt)
	stroke_path_paint(&c, subs, style, paint_solid(white))
	testing.expect(t, stroke_alpha(pixels, 32, 16, 16) > 0, "new API hairline at width 0 draws")
	clear(&c, Color(0))
	stroke_path(&c, subs, 2, white)
	testing.expect_value(t, stroke_alpha(pixels, 32, 16, 16), u32(255))
}
