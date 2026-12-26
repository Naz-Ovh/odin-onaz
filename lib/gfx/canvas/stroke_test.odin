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

@(private)
stroke_test_join_unbounded :: proc(v, d_in, d_out: [2]f32, side, half: f32, norm: ^Stroke_Norm, buf: ^[24][2]f32) -> int {
	cross := d_in[0] * d_out[1] - d_in[1] * d_out[0]
	is_outer := (side > 0 && cross < 0) || (side < 0 && cross > 0)
	if !(abs(cross) < 1e-9) && !is_outer {
		buf[0] = stroke_offset_intersect(v, d_in, d_out, side, half)
		return 1
	}
	return stroke_join_points(v, d_in, d_out, side, half, math.INF_F32, norm, buf)
}

@(private)
stroke_test_join_spikes :: proc(v, d_in, d_out: [2]f32, side, half, min_len: f32) -> bool {
	cross := d_in[0] * d_out[1] - d_in[1] * d_out[0]
	if abs(cross) < 1e-9 {
		return false
	}
	is_outer := (side > 0 && cross < 0) || (side < 0 && cross > 0)
	if is_outer {
		return false
	}
	p_in := stroke_side_point(v, d_in, side, half)
	ip := stroke_offset_intersect(v, d_in, d_out, side, half)
	dx := ip[0] - p_in[0]
	dy := ip[1] - p_in[1]
	return !(dx * dx + dy * dy <= min_len * min_len)
}

@(private)
stroke_test_poly_has_spike :: proc(points: [][2]f32, closed: bool, half: f32) -> bool {
	n := len(points)
	if n < 3 {
		return false
	}
	if closed {
		for i in 0 ..< n {
			pi := (i - 1 + n) % n
			ni := (i + 1) % n
			v := points[i]
			d_in, len_in := stroke_dir(points[pi], v)
			d_out, len_out := stroke_dir(v, points[ni])
			if d_in == {} || d_out == {} {
				continue
			}
			min_len := min(len_in, len_out)
			if stroke_test_join_spikes(v, d_in, d_out, 1, half, min_len) {
				return true
			}
			if stroke_test_join_spikes(v, -d_out, -d_in, 1, half, min_len) {
				return true
			}
		}
		return false
	}
	for i in 1 ..< n - 1 {
		v := points[i]
		d_in, len_in := stroke_dir(points[i - 1], v)
		d_out, len_out := stroke_dir(v, points[i + 1])
		if d_in == {} || d_out == {} {
			continue
		}
		min_len := min(len_in, len_out)
		if stroke_test_join_spikes(v, d_in, d_out, 1, half, min_len) {
			return true
		}
		if stroke_test_join_spikes(v, -d_out, -d_in, 1, half, min_len) {
			return true
		}
	}
	return false
}

@(private)
Stroke_Test_Ref_Src :: struct {
	points:    [][2]f32,
	closed:    bool,
	norm:      Stroke_Norm,
	transform: Affine,
}

@(private)
stroke_test_walk_side_unbounded :: proc(em: ^Stroke_Emitter, norm: ^Stroke_Norm, pts: [][2]f32, reverse: bool, is_open: bool) -> (first_dir, last_dir, last_pt: [2]f32) {
	n := len(pts)
	start_pt := pts[n - 1] if reverse else pts[0]
	curr := start_pt
	dir_in: [2]f32
	has_prev := false
	for step in 1 ..< n {
		p := pts[n - 1 - step] if reverse else pts[step]
		if !has_prev {
			d, _ := stroke_dir(curr, p)
			if d == {} {
				continue
			}
			first_dir = d
			if !reverse && is_open {
				pt := stroke_side_point(curr, d, 1, norm.half)
				if norm.cap == .Square {
					pt -= d * norm.half
				}
				stroke_emitter_point(em, pt)
			}
			curr = p
			dir_in = d
			has_prev = true
			continue
		}
		d_out, _ := stroke_dir(curr, p)
		if d_out == {} {
			continue
		}
		buf: [24][2]f32
		count := stroke_test_join_unbounded(curr, dir_in, d_out, 1, norm.half, norm, &buf)
		for i in 0 ..< count {
			stroke_emitter_point(em, buf[i])
		}
		curr = p
		dir_in = d_out
	}
	if has_prev && is_open {
		pt := stroke_side_point(curr, dir_in, 1, norm.half)
		if norm.cap == .Square {
			pt += dir_in * norm.half
		}
		stroke_emitter_point(em, pt)
	}
	return first_dir, dir_in, curr
}

@(private)
stroke_test_ref_emit :: proc(user: rawptr, sink: ^Raster_Sink) {
	src := cast(^Stroke_Test_Ref_Src)user
	ctx := Stroke_Emit_Ctx{transform = src.transform, sink = sink}
	em := Stroke_Emitter{emit = stroke_emit_edge, user = &ctx}
	pts := src.points
	n := len(pts)
	if src.closed {
		for i in 0 ..< n {
			pi := (i - 1 + n) % n
			ni := (i + 1) % n
			d_in, _ := stroke_dir(pts[pi], pts[i])
			d_out, _ := stroke_dir(pts[i], pts[ni])
			buf: [24][2]f32
			count := stroke_test_join_unbounded(pts[i], d_in, d_out, 1, src.norm.half, &src.norm, &buf)
			for j in 0 ..< count {
				stroke_emitter_point(&em, buf[j])
			}
		}
		stroke_emitter_close(&em)
		for k in 0 ..< n {
			i := (n - k) % n
			pi := (i - 1 + n) % n
			ni := (i + 1) % n
			d_in, _ := stroke_dir(pts[ni], pts[i])
			d_out, _ := stroke_dir(pts[i], pts[pi])
			buf: [24][2]f32
			count := stroke_test_join_unbounded(pts[i], d_in, d_out, 1, src.norm.half, &src.norm, &buf)
			for j in 0 ..< count {
				stroke_emitter_point(&em, buf[j])
			}
		}
		stroke_emitter_close(&em)
		return
	}
	first_dir, last_dir, last_pt := stroke_test_walk_side_unbounded(&em, &src.norm, pts, false, true)
	st := Stroke_Open{em = &em, norm = &src.norm, start_pt = pts[0], first_dir = first_dir, dir_in = last_dir, last_pt = last_pt}
	stroke_open_end_cap(&st)
	_, _, _ = stroke_test_walk_side_unbounded(&em, &src.norm, pts, true, true)
	stroke_open_start_cap(&st)
	stroke_emitter_close(&em)
}

@(private)
stroke_test_render_unbounded :: proc(points: [][2]f32, closed: bool, style: Stroke_Style, w, h: i32) -> []u32 {
	c, pixels := stroke_test_canvas(w, h)
	transform := canvas_current_transform(&c)
	norm, _ := stroke_normalize(style, transform)
	ctx, _ := paint_ctx_make(paint_solid(Color(0xffffffff)), transform)
	src := Stroke_Test_Ref_Src{points = points, closed = closed, norm = norm, transform = transform}
	raster_fill(&c, {0, 0, w, h}, &ctx, .Nonzero, stroke_test_ref_emit, &src)
	return pixels
}

@(test)
test_stroke_inner_join_no_spike_handover :: proc(t: ^testing.T) {
	// Exact handover line icon: open line [17,13] [9,20] [26,7] [6,17] [2,12],
	// size 12, design size 11.5, stroke 2.5 scaled to icon box.
	pts := [][2]f32{{17, 13}, {9, 20}, {26, 7}, {6, 17}, {2, 12}}
	size: i32 = 12
	design: f32 = 11.5
	stroke_w: f32 = 2.5
	ox: i32 = 32
	oy: i32 = 32
	k := f32(size) / design
	minx, miny := f32(ox) + pts[0][0] * k, f32(oy) + pts[0][1] * k
	maxx, maxy := minx, miny
	for p in pts[1:] {
		px := f32(ox) + p[0] * k
		py := f32(oy) + p[1] * k
		minx = min(minx, px)
		miny = min(miny, py)
		maxx = max(maxx, px)
		maxy = max(maxy, py)
	}
	pad := stroke_w * k / 2 + 1
	bx0 := i32(math.floor(minx - pad))
	by0 := i32(math.floor(miny - pad))
	bx1 := i32(math.ceil(maxx + pad))
	by1 := i32(math.ceil(maxy + pad))
	W :: 128
	H :: 128
	c, pixels := stroke_test_canvas(W, H)
	testing.expect(t, canvas_push_transform(&c))
	canvas_concat_transform(&c, transform_multiply(
		transform_translate(f32(ox), f32(oy)),
		transform_scale(k, k)))
	style := stroke_style_make(stroke_w, .Round, .Round, 4)
	subs := []Path_Subpath{{points = pts, closed = false}}
	stroke_path_paint(&c, subs, style, paint_solid(Color(0xffffffff)))
	testing.expect(t, canvas_pop_transform(&c))
	drawn := 0
	for yi in i32(0) ..< H {
		for xi in i32(0) ..< W {
			if pixels[int(yi) * W + int(xi)] == 0 {
				continue
			}
			drawn += 1
			if xi < bx0 || yi < by0 || xi >= bx1 || yi >= by1 {
				testing.expectf(t, false, "pixel (%d,%d) drawn outside bounds [%d,%d)-[%d,%d)", xi, yi, bx0, by0, bx1, by1)
				return
			}
		}
	}
	testing.expect(t, drawn > 0, "handover line icon draws pixels")
	testing.expect(t, stroke_test_poly_has_spike(pts, false, stroke_w / 2), "handover polyline triggers inner-join spike guard")
}

@(test)
test_stroke_inner_join_non_spike_bit_identical :: proc(t: ^testing.T) {
	// Random open and closed polylines with no inner-join spike must
	// render bit-identically to the old unbounded inner-join behavior.
	rng: u64 = 0x9e3779b97f4a7c15
	next_u32 :: proc(s: ^u64) -> u32 {
		x := s^
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
		s^ = x
		return u32(x)
	}
	next_coord :: proc(s: ^u64, lo, hi: f32) -> f32 {
		return lo + (hi - lo) * f32(next_u32(s) & 0xffffff) / f32(0x1000000)
	}
	W :: 64
	H :: 64
	checked := 0
	joins := [3]Line_Join{.Miter, .Round, .Bevel}
	caps := [3]Line_Cap{.Butt, .Square, .Round}
	for trial in 0 ..< 160 {
		closed := trial % 2 == 1
		count := 3 + int(next_u32(&rng) % 5)
		pts: [8][2]f32
		for i in 0 ..< count {
			pts[i] = {next_coord(&rng, 10, 54), next_coord(&rng, 10, 54)}
		}
		all_distinct := true
		for i in 0 ..< count {
			j := (i + 1) % count
			if !closed && i == count - 1 {
				break
			}
			_, dlen := stroke_dir(pts[i], pts[j])
			if dlen < 1.0 {
				all_distinct = false
				break
			}
		}
		if !all_distinct {
			continue
		}
		width := next_coord(&rng, 0.5, 4.0)
		if stroke_test_poly_has_spike(pts[:count], closed, width / 2) {
			continue
		}
		style := stroke_style_make(width, joins[trial % 3], caps[(trial / 3) % 3], 4)
		got := stroke_render(pts[:count], closed, style, W, H)
		want := stroke_test_render_unbounded(pts[:count], closed, style, W, H)
		stroke_expect_same(t, "non-spike random polyline matches unbounded inner join", want, got)
		checked += 1
	}
	testing.expect(t, checked >= 20, "checked sufficient non-spike random polylines")
}
