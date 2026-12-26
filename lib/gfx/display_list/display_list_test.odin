#+build !js
// Targeted tests for clipping, layers, images, text, custom commands,
// opaque paint skipping, memory reuse and bounds safety.
package display_list

import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"

@(private)
pixels_equal :: proc(t: ^testing.T, a, b: []u32, msg := "") {
	testing.expect_value(t, len(a), len(b))
	if len(a) != len(b) {
		return
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			testing.expectf(t, false, "pixel %d differs (%08x vs %08x) %s", i, a[i], b[i], msg)
			return
		}
	}
}

@(test)
test_one_changed_rect_exact :: proc(t: ^testing.T) {
	W :: 32
	H :: 32
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	bg := canvas.rgba(10, 20, 30, 255)
	a := canvas.rgba(200, 40, 40, 255)
	b := canvas.rgba(40, 200, 40, 255)

	begin(&l, W, H)
	fill_rect(&l, {0, 0, W, H}, bg)
	fill_rect(&l, {10, 10, 8, 6}, a)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, len(canvas.damage_rects(&d)), 1)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)

	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	begin(&l, W, H)
	fill_rect(&l, {0, 0, W, H}, bg)
	fill_rect(&l, {10, 10, 8, 6}, b)
	testing.expect_value(t, changed(&l, &d), Error.None)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{10, 10, 8, 6})
	}
	testing.expect_value(t, paint(&l, &c, rects), Error.None)
	commit(&l)

	expected: [W * H]u32
	direct := canvas.canvas_make(expected[:], W, H, W)
	canvas.fill_rect(&direct, {0, 0, W, H}, bg)
	canvas.fill_rect(&direct, {10, 10, 8, 6}, b)
	pixels_equal(t, pixels[:], expected[:], "one changed rect")
}

@(private)
Opaque_Count :: struct {
	calls: int,
}

@(private)
opaque_custom_draw :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	st := (^Opaque_Count)(user)
	st.calls += 1
	canvas.fill_rect(c, rect, canvas.rgba(255, 255, 255, 255))
}

@(test)
test_paint_starts_after_opaque_cover :: proc(t: ^testing.T) {
	W :: 16
	H :: 16
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	st: Opaque_Count
	begin(&l, W, H)
	custom(&l, {1, 1, 10, 10}, 1, opaque_custom_draw, &st)
	fill_rect(&l, {0, 0, W, H}, canvas.rgba(1, 2, 3, 255))
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	testing.expect_value(t, st.calls, 0)
	commit(&l)
}

@(test)
test_clip_and_unbalanced_stacks :: proc(t: ^testing.T) {
	W :: 16
	H :: 16
	l: List
	init(&l)
	defer destroy(&l)
	store: [8]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)

	begin(&l, W, H)
	testing.expect(t, push_clip(&l, {20, 20, 4, 4}))
	fill_rect(&l, {0, 0, 10, 10}, canvas.rgba(9, 9, 9, 255))
	testing.expect(t, pop_clip(&l))
	testing.expect_value(t, len(l.current.offsets), 0)
	testing.expect_value(t, changed(&l, &d), Error.None)
	commit(&l)

	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	begin(&l, W, H)
	testing.expect(t, push_clip(&l, {0, 0, 8, 8}))
	testing.expect_value(t, changed(&l, &d), Error.Unbalanced)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{0, 0, W, H})
	}

	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	begin(&l, W, H)
	testing.expect(t, !pop_clip(&l))
	testing.expect_value(t, changed(&l, &d), Error.Unbalanced)
}

@(test)
test_layer_offset_change_covers_layer_and_content_equal :: proc(t: ^testing.T) {
	W :: 32
	H :: 32
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	bg := canvas.rgba(5, 5, 5, 255)
	fg := canvas.rgba(220, 120, 30, 255)

	record :: proc(l: ^List, offset: [2]i32, bg, fg: canvas.Color) {
		begin(l, W, H)
		fill_rect(l, {0, 0, W, H}, bg)
		if !push_layer(l, 7, {4, 4, 16, 16}, offset) {
			return
		}
		fill_rect(l, {4, 4, 8, 8}, fg)
		_ = pop_layer(l)
	}
	record(&l, {0, 0}, bg, fg)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)

	record(&l, {3, 2}, bg, fg)
	// Content hash excludes layer offset.
	testing.expect_value(t, len(l.current.hashes), 2)
	if len(l.current.hashes) == 2 {
		testing.expect_value(t, l.current.hashes[1], l.previous.hashes[1])
	}
	testing.expect_value(t, changed(&l, &d), Error.None)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{4, 4, 16, 16})
	}
	testing.expect_value(t, paint(&l, &c, rects), Error.None)
	commit(&l)

	expected: [W * H]u32
	direct := canvas.canvas_make(expected[:], W, H, W)
	canvas.fill_rect(&direct, {0, 0, W, H}, bg)
	old := direct.clip
	direct.clip = canvas.intersect(old, {4, 4, 16, 16})
	canvas.fill_rect(&direct, {4 + 3, 4 + 2, 8, 8}, fg)
	direct.clip = old
	pixels_equal(t, pixels[:], expected[:], "layer offset")
}

@(private)
Text_Test_State :: struct {
	calls: int,
	seen:  string,
	ok:    bool,
	color: canvas.Color,
	font:  u64,
}

@(private)
test_text_draw :: proc(user: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, color: canvas.Color, max_w: i32, font: u64) {
	st := (^Text_Test_State)(user)
	st.calls += 1
	st.seen = str
	st.ok = str == "Hello" && max_w == 30
	st.color = color
	st.font = font
	canvas.fill_rect(c, {x, baseline - 6, 12, 8}, color)
}

@(test)
test_text_copies_string_and_calls_back :: proc(t: ^testing.T) {
	W :: 24
	H :: 16
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [8]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	buf := [8]u8{'H', 'e', 'l', 'l', 'o', 0, 0, 0}
	str := string(buf[:5])
	st: Text_Test_State
	begin(&l, W, H)
	text(&l, {2, 2, 20, 12}, 4, 12, str, canvas.rgba(200, 10, 10, 255), 30, 0x1234)
	for &b in buf {
		b = 'x'
	}
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d), test_text_draw, &st), Error.None)
	commit(&l)
	testing.expect_value(t, st.calls, 1)
	testing.expect(t, st.ok)
	testing.expect_value(t, st.font, u64(0x1234))
	testing.expect_value(t, st.color, canvas.rgba(200, 10, 10, 255))
}

@(private)
Custom_Color_State :: struct {
	color: canvas.Color,
	calls: int,
}

@(private)
custom_color_draw :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	st := (^Custom_Color_State)(user)
	st.calls += 1
	canvas.fill_rect(c, rect, st.color)
}

@(test)
test_custom_version_is_change :: proc(t: ^testing.T) {
	W :: 16
	H :: 16
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [8]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	st := Custom_Color_State{color = canvas.rgba(10, 200, 30, 255)}
	begin(&l, W, H)
	custom(&l, {2, 2, 10, 10}, 1, custom_color_draw, &st)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)

	begin(&l, W, H)
	custom(&l, {2, 2, 10, 10}, 1, custom_color_draw, &st)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, len(canvas.damage_rects(&d)), 0)
	commit(&l)

	begin(&l, W, H)
	st.color = canvas.rgba(150, 10, 200, 255)
	custom(&l, {2, 2, 10, 10}, 2, custom_color_draw, &st)
	testing.expect_value(t, changed(&l, &d), Error.None)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{2, 2, 10, 10})
	}
	testing.expect_value(t, paint(&l, &c, rects), Error.None)
	commit(&l)
	expected: [W * H]u32
	direct := canvas.canvas_make(expected[:], W, H, W)
	canvas.fill_rect(&direct, {2, 2, 10, 10}, st.color)
	pixels_equal(t, pixels[:], expected[:], "custom version")
}

@(test)
test_image_version_and_rounded_blit :: proc(t: ^testing.T) {
	W :: 16
	H :: 16
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [8]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	src := [16]u32{}
	for y in 0 ..< 4 {
		for x in 0 ..< 4 {
			src[y * 4 + x] = u32(canvas.rgba(u8(x * 60), u8(y * 60), 100, 255))
		}
	}
	record :: proc(l: ^List, src: []u32, version: u64) {
		begin(l, W, H)
		blit_scaled_rounded(l, {0, 0, 16, 16}, canvas.corners_all(4), src, 4, 4, 4, {0, 0, 4, 4}, .Bilinear, version)
	}
	record(&l, src[:], 1)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)

	record(&l, src[:], 1)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, len(canvas.damage_rects(&d)), 0)
	commit(&l)

	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	record(&l, src[:], 2)
	testing.expect_value(t, changed(&l, &d), Error.None)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{0, 0, 16, 16})
	}
	testing.expect_value(t, paint(&l, &c, rects), Error.None)
	commit(&l)
	expected: [W * H]u32
	direct := canvas.canvas_make(expected[:], W, H, W)
	canvas.blit_scaled_rounded(&direct, {0, 0, 16, 16}, canvas.corners_all(4), src[:], 4, 4, 4, {0, 0, 4, 4}, .Bilinear)
	pixels_equal(t, pixels[:], expected[:], "image version")
}

@(test)
test_nan_and_huge_coordinates_do_not_crash :: proc(t: ^testing.T) {
	W :: 16
	H :: 16
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	nan := transmute(f32)u32(0x7fc00000)
	inf := transmute(f32)u32(0x7f800000)
	record :: proc(l: ^List, nan, inf: f32) {
		begin(l, W, H)
		fill_rect(l, {0, 0, 16, 16}, canvas.rgba(20, 30, 40, 255))
		fill_rounded_rect(l, {max(i32) - 2, max(i32) - 2, max(i32), max(i32)}, 4, canvas.rgba(200, 100, 50, 255))
		fill_circle(l, nan, 4, 3, canvas.rgba(255, 255, 255, 255))
		stroke_line(l, inf, 0, -inf, 10, 2, canvas.rgba(10, 255, 10, 255))
		pts := [2][2]f32{{nan, 1}, {2, inf}}
		stroke_polyline(l, pts[:], 2, canvas.rgba(10, 10, 255, 255), false)
	}
	record(&l, nan, inf)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)
	expected: [W * H]u32
	direct := canvas.canvas_make(expected[:], W, H, W)
	canvas.fill_rect(&direct, {0, 0, 16, 16}, canvas.rgba(20, 30, 40, 255))
	canvas.fill_rounded_rect(&direct, {max(i32) - 2, max(i32) - 2, max(i32), max(i32)}, 4, canvas.rgba(200, 100, 50, 255))
	canvas.fill_circle(&direct, nan, 4, 3, canvas.rgba(255, 255, 255, 255))
	canvas.stroke_line(&direct, inf, 0, -inf, 10, 2, canvas.rgba(10, 255, 10, 255))
	pts := [2][2]f32{{nan, 1}, {2, inf}}
	canvas.stroke_polyline(&direct, pts[:], 2, canvas.rgba(10, 10, 255, 255), false)
	pixels_equal(t, pixels[:], expected[:], "non-finite coordinates")
}

@(private)
record_repeat_frame :: proc(l: ^List, toggle: bool) {
	begin(l, 32, 32)
	fill_rect(l, {0, 0, 32, 32}, canvas.rgba(10, 10, 10, 255))
	fill_rounded_rect(l, {2, 2, 12, 12}, 3, canvas.rgba(200, 50, 50, 255))
	fill_rounded_rect_corners(l, {16, 2, 12, 12}, canvas.Corner_Radii{1, 2, 3, 4}, canvas.rgba(50, 200, 50, 255))
	stroke_rounded_rect(l, {2, 16, 12, 10}, 2, 1, canvas.rgba(80, 80, 200, 255))
	stroke_rounded_rect_corners(l, {16, 16, 12, 10}, canvas.Corner_Radii{1, 2, 3, 4}, 1, canvas.rgba(80, 200, 200, 255))
	fill_circle(l, 8, 8, 3, canvas.rgba(250, 250, 10, 255))
	stroke_circle(l, 24, 24, 4, 1.5, canvas.rgba(250, 10, 250, 255))
	stroke_line(l, 1, 1, 30, 4, 1, canvas.rgba(255, 255, 255, 255))
	pts := [3][2]f32{{3, 20}, {8, 26}, {14, 20}}
	stroke_polyline(l, pts[:], 1, canvas.rgba(100, 220, 160, 255), true)
	fill_triangle(l, {20, 20}, {28, 22}, {22, 29}, canvas.rgba(120, 80, 200, 255))
	draw_icon(l, .Search, 1, 1, 10, canvas.rgba(220, 220, 220, 255))
	col := canvas.rgba(240, 30, 30, 255) if toggle else canvas.rgba(30, 240, 30, 255)
	fill_rect(l, {12, 12, 4, 4}, col)
}

@(test)
test_repeated_frames_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	l: List
	init(&l, alloc)
	defer destroy(&l)
	pixels: [32 * 32]u32
	c := canvas.canvas_make(pixels[:], 32, 32, 32)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], 32, 32), canvas.Damage_Error.None)
	for f in 0 ..< 4 {
		record_repeat_frame(&l, f % 2 == 0)
		testing.expect_value(t, changed(&l, &d), Error.None)
		testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
		commit(&l)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	}
	allocs := track.total_allocation_count
	bytes := track.total_memory_allocated
	for f in 0 ..< 8 {
		record_repeat_frame(&l, f % 2 == 0)
		testing.expect_value(t, changed(&l, &d), Error.None)
		testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
		commit(&l)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	}
	testing.expect_value(t, track.total_allocation_count, allocs)
	testing.expect_value(t, track.total_memory_allocated, bytes)
}

@(test)
test_plain_shape_bytes_per_command :: proc(t: ^testing.T) {
	l: List
	init(&l)
	defer destroy(&l)
	record :: proc(l: ^List) {
		begin(l, 512, 512)
		for i in 0 ..< 1000 {
			x := i32((i * 37) % 480)
			y := i32((i * 29) % 480)
			switch i % 8 {
			case 0:
				fill_rect(l, {x, y, 16, 12}, canvas.rgba(10, 20, 30, 255))
			case 1:
				fill_rounded_rect(l, {x, y, 16, 12}, 3, canvas.rgba(10, 20, 30, 255))
			case 2:
				fill_rounded_rect_corners(l, {x, y, 16, 12}, canvas.Corner_Radii{1, 2, 3, 4}, canvas.rgba(10, 20, 30, 255))
			case 3:
				stroke_rounded_rect(l, {x, y, 16, 12}, 3, 1, canvas.rgba(10, 20, 30, 255))
			case 4:
				stroke_rounded_rect_corners(l, {x, y, 16, 12}, canvas.Corner_Radii{1, 2, 3, 4}, 1, canvas.rgba(10, 20, 30, 255))
			case 5:
				fill_circle(l, f32(x), f32(y), 5, canvas.rgba(10, 20, 30, 255))
			case 6:
				stroke_circle(l, f32(x), f32(y), 5, 1, canvas.rgba(10, 20, 30, 255))
			case 7:
				fill_triangle(l, {f32(x), f32(y)}, {f32(x) + 8, f32(y)}, {f32(x), f32(y) + 8}, canvas.rgba(10, 20, 30, 255))
			}
		}
	}
	record(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], 512, 512), canvas.Damage_Error.None)
	testing.expect_value(t, changed(&l, &d), Error.None)
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	record(&l)
	testing.expect_value(t, changed(&l, &d), Error.None)
	// Both frames now hold 200 commands; measure retained capacity.
	total := 0
	for f in ([]^Frame{&l.current, &l.previous}) {
		total += cap(f.commands) * size_of(u8)
		total += cap(f.offsets) * size_of(u32)
		total += cap(f.hashes) * size_of(u64)
		total += cap(f.data) * size_of(u8)
		total += cap(f.layers) * size_of(Layer_Info)
	}
	count := len(l.current.offsets) + len(l.previous.offsets)
	testing.expect(t, count == 2000)
	bpc := total / count
	testing.expect(t, bpc <= 64)
}
