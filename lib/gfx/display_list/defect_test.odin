#+build !js
// Round 2 regression tests: skipped commits, unified stacks, nested
// layer coordinates, and clipping text/custom to their own bounds.
package display_list

import "core:testing"
import "onaz:gfx/canvas"

@(test)
test_painted_without_commit_forces_full_repaint :: proc(t: ^testing.T) {
	W :: 24
	H :: 24
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	base :: proc(l: ^List) {
		begin(l, W, H)
		fill_rect(l, {0, 0, W, H}, canvas.rgba(10, 20, 30, 255))
		fill_rect(l, {4, 4, 8, 8}, canvas.rgba(200, 50, 60, 255))
	}
	// Commit a base frame.
	base(&l)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)

	// Paint another frame but skip commit.
	_ = canvas.damage_reset(&d)
	begin(&l, W, H)
	fill_rect(&l, {0, 0, W, H}, canvas.rgba(10, 20, 30, 255))
	fill_rect(&l, {4, 4, 8, 8}, canvas.rgba(60, 200, 70, 255))
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)

	// Record the old content again: changed must report the full surface
	// because the last painted pixels are not the committed frame.
	_ = canvas.damage_reset(&d)
	base(&l)
	testing.expect_value(t, changed(&l, &d), Error.None)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{0, 0, W, H})
	}
	testing.expect_value(t, paint(&l, &c, rects), Error.None)
	commit(&l)
	expected: [W * H]u32
	direct := canvas.canvas_make(expected[:], W, H, W)
	canvas.fill_rect(&direct, {0, 0, W, H}, canvas.rgba(10, 20, 30, 255))
	canvas.fill_rect(&direct, {4, 4, 8, 8}, canvas.rgba(200, 50, 60, 255))
	pixels_equal(t, pixels[:], expected[:], "skipped commit forced repaint")

	// A frame cancelled before paint still compares normally.
	_ = canvas.damage_reset(&d)
	base(&l)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, len(canvas.damage_rects(&d)), 0)
	commit(&l)
}

@(test)
test_crossed_clip_and_layer_pops_are_errors :: proc(t: ^testing.T) {
	l: List
	init(&l)
	defer destroy(&l)
	store: [8]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], 32, 32), canvas.Damage_Error.None)
	begin(&l, 32, 32)
	testing.expect(t, push_clip(&l, {0, 0, 20, 20}))
	testing.expect(t, push_layer(&l, 1, {0, 0, 10, 10}, {1, 1}))
	testing.expect(t, !pop_clip(&l))
	testing.expect(t, pop_layer(&l))
	testing.expect_value(t, changed(&l, &d), Error.Unbalanced)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{0, 0, 32, 32})
	}
}

@(test)
test_nested_clips_and_layers_use_current_layer_coords :: proc(t: ^testing.T) {
	W :: 64
	H :: 48
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [8]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	bg := canvas.rgba(8, 8, 8, 255)
	c1 := canvas.rgba(220, 40, 40, 255)
	c2 := canvas.rgba(40, 220, 40, 255)
	begin(&l, W, H)
	fill_rect(&l, {0, 0, W, H}, bg)
	// Outer layer visible rect (10,10,40,28), offset (4,2).
	testing.expect(t, push_layer(&l, 10, {10, 10, 40, 28}, {4, 2}))
	// Clip rect in layer coords -> screen (12,10,20,18), shifted by (4,2).
	testing.expect(t, push_clip(&l, {8, 8, 20, 18}))
	fill_rect(&l, {8, 8, 30, 10}, c1) // screen (12,10,30,10), clipped to (12,10,20,10)
	testing.expect(t, pop_clip(&l))
	// Nested layer rect in outer-layer coords -> screen (22,14,20,16).
	testing.expect(t, push_layer(&l, 11, {18, 12, 20, 16}, {-2, 3}))
	// Total offset (2,5): local (20,10,10,10) paints at screen (22,15,10,10).
	fill_rect(&l, {20, 10, 10, 10}, c2)
	testing.expect(t, pop_layer(&l))
	testing.expect(t, pop_layer(&l))
	testing.expect_value(t, changed(&l, &d), Error.None)
	full := [1]canvas.Rect{{0, 0, W, H}}
	testing.expect_value(t, paint(&l, &c, full[:]), Error.None)
	commit(&l)

	expected: [W * H]u32
	direct := canvas.canvas_make(expected[:], W, H, W)
	canvas.fill_rect(&direct, {0, 0, W, H}, bg)
	old := direct.clip
	direct.clip = canvas.intersect(old, {12, 10, 20, 18})
	canvas.fill_rect(&direct, {12, 10, 30, 10}, c1)
	direct.clip = canvas.intersect(old, {22, 14, 20, 16})
	canvas.fill_rect(&direct, {22, 15, 10, 10}, c2)
	direct.clip = old
	pixels_equal(t, pixels[:], expected[:], "nested layer clips")
}

@(private)
Text_Outside_Bounds :: struct {
	color: canvas.Color,
	calls: int,
}

@(private)
draw_outside_bounds :: proc(user: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, color: canvas.Color, max_w: i32, font: u64) {
	_ = x
	_ = baseline
	_ = str
	_ = color
	_ = max_w
	_ = font
	st := (^Text_Outside_Bounds)(user)
	st.calls += 1
	canvas.fill_rect(c, {0, 0, 32, 32}, st.color)
}

@(test)
test_text_is_clipped_to_its_bounds :: proc(t: ^testing.T) {
	W :: 32
	H :: 32
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [8]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	bg := canvas.rgba(5, 6, 7, 255)
	x1 := canvas.rgba(200, 10, 20, 255)
	x2 := canvas.rgba(20, 200, 10, 255)
	st := Text_Outside_Bounds{color = x1}
	begin(&l, W, H)
	fill_rect(&l, {0, 0, W, H}, bg)
	text(&l, {8, 8, 8, 8}, 8, 12, "x", x1, 8, 1)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d), draw_outside_bounds, &st), Error.None)
	commit(&l)
	testing.expect_value(t, st.calls, 1)
	for y in 0 ..< H {
		for x in 0 ..< W {
			p := pixels[y * W + x]
			if x >= 8 && x < 16 && y >= 8 && y < 16 {
				testing.expect_value(t, p, u32(x1))
			} else {
				testing.expect_value(t, p, u32(bg))
			}
		}
	}
	// Change the out-of-bounds draw: only the stored bounds may change.
	_ = canvas.damage_reset(&d)
	st.color = x2
	begin(&l, W, H)
	fill_rect(&l, {0, 0, W, H}, bg)
	text(&l, {8, 8, 8, 8}, 8, 12, "x", x1, 8, 2)
	testing.expect_value(t, changed(&l, &d), Error.None)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{8, 8, 8, 8})
	}
	testing.expect_value(t, paint(&l, &c, rects, draw_outside_bounds, &st), Error.None)
	commit(&l)
	for y in 0 ..< H {
		for x in 0 ..< W {
			p := pixels[y * W + x]
			if x >= 8 && x < 16 && y >= 8 && y < 16 {
				testing.expect_value(t, p, u32(x2))
			} else {
				testing.expect_value(t, p, u32(bg))
			}
		}
	}
}
