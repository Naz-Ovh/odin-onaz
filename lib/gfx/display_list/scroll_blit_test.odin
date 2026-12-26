#+build !js
// Tests for scroll-blit planning, pixel shifting, overlays, clips,
// 2-buffer swaps, non-uniform fallback, border shrink and zero allocs.
package display_list

import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"

@(private)
sb_render_direct :: proc(
	buf: []u32, w, h: i32,
	view: canvas.Rect,
	offset: [2]i32,
	bg: canvas.Color,
	hover_idx: int,
	draw_popup: bool,
	draw_border: bool,
) {
	c := canvas.canvas_make(buf, w, h, w)
	canvas.clear(&c, bg)
	if draw_border {
		canvas.stroke_rounded_rect(&c, view, 4, 1, canvas.rgba(120, 130, 140, 255))
		canvas.stroke_line(&c, f32(view.x + 4), f32(view.y + view.h) - 0.5, f32(view.x + view.w - 5), f32(view.y + view.h) - 0.5, 1, canvas.rgba(80, 90, 100, 255))
	}
	saved := c.clip
	c.clip = canvas.intersect(saved, view)
	for i in 0 ..< 10 {
		row_y := view.y + i32(i) * 12 + offset[1]
		row_x := view.x + 4 + offset[0]
		col := canvas.rgba(u8(40 + i * 18), u8(90 + i * 10), u8(200 - i * 12), 255)
		if i == hover_idx {
			col = canvas.rgba(255, 220, 40, 255)
		}
		canvas.fill_rect(&c, {row_x, row_y, 70, 10}, col)
		canvas.fill_rect(&c, {row_x + 4, row_y + 2, 16, 6}, canvas.rgba(255, 255, 255, 255))
	}
	c.clip = saved
	if draw_popup {
		canvas.fill_rect(&c, {view.x + 18, view.y + 18, 28, 28}, canvas.rgba(220, 40, 160, 255))
	}
}

@(private)
sb_record_screen :: proc(
	l: ^List, w, h: i32,
	view: canvas.Rect,
	offset: [2]i32,
	bg: canvas.Color,
	hover_idx: int,
	draw_popup: bool,
	draw_border: bool,
	clip_child: bool,
) {
	begin(l, w, h)
	clear(l, bg)
	if draw_border {
		stroke_rounded_rect(l, view, 4, 1, canvas.rgba(120, 130, 140, 255))
		stroke_line(l, f32(view.x + 4), f32(view.y + view.h) - 0.5, f32(view.x + view.w - 5), f32(view.y + view.h) - 0.5, 1, canvas.rgba(80, 90, 100, 255))
	}
	if !push_layer_screen(l, 101, view, offset) {
		return
	}
	for i in 0 ..< 10 {
		row_y := view.y + i32(i) * 12 + offset[1]
		row_x := view.x + 4 + offset[0]
		col := canvas.rgba(u8(40 + i * 18), u8(90 + i * 10), u8(200 - i * 12), 255)
		if i == hover_idx {
			col = canvas.rgba(255, 220, 40, 255)
		}
		if clip_child {
			if push_clip(l, {row_x, row_y, 70, 10}) {
				fill_rect(l, {row_x, row_y, 70, 10}, col)
				fill_rect(l, {row_x + 4, row_y + 2, 16, 6}, canvas.rgba(255, 255, 255, 255))
				_ = pop_clip(l)
			}
		} else {
			fill_rect(l, {row_x, row_y, 70, 10}, col)
			fill_rect(l, {row_x + 4, row_y + 2, 16, 6}, canvas.rgba(255, 255, 255, 255))
		}
	}
	_ = pop_layer(l)
	if draw_popup {
		fill_rect(l, {view.x + 18, view.y + 18, 28, 28}, canvas.rgba(220, 40, 160, 255))
	}
}

@(test)
test_scroll_blit_directions_exact :: proc(t: ^testing.T) {
	W :: 96
	H :: 96
	view := canvas.Rect{8, 8, 80, 80}
	bg := canvas.rgba(20, 24, 30, 255)
	cases := [5][2]i32{
		{0, -14},  // up
		{0, 14},   // down
		{-10, 0},  // left
		{10, 0},   // right
		{-7, -11}, // diagonal
	}
	for delta in cases {
		pixels: [W * H]u32
		expected: [W * H]u32
		c := canvas.canvas_make(pixels[:], W, H, W)
		l: List
		init(&l)
		defer destroy(&l)
		store: [32]canvas.Rect
		d: canvas.Damage
		testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)

		start_off := [2]i32{-12, -20}
		end_off := [2]i32{start_off[0] + delta[0], start_off[1] + delta[1]}

		sb_record_screen(&l, W, H, view, start_off, bg, -1, false, false, false)
		testing.expect_value(t, changed(&l, &d), Error.None)
		testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
		commit(&l)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)

		sb_record_screen(&l, W, H, view, end_off, bg, -1, false, false, false)
		testing.expect_value(t, changed(&l, &d), Error.None)
		testing.expect(t, l.has_blit_plan && l.blit_count == 1)
		// Present damage keeps full layer visible rect.
		rects := canvas.damage_rects(&d)
		testing.expect(t, len(rects) == 1 && rects[0] == view)
		testing.expect_value(t, paint(&l, &c, rects), Error.None)
		commit(&l)

		sb_render_direct(expected[:], W, H, view, end_off, bg, -1, false, false)
		pixels_equal(t, pixels[:], expected[:], "scroll direction")
	}
}

@(test)
test_scroll_blit_clipped_child_overlay_hover_and_border :: proc(t: ^testing.T) {
	W :: 96
	H :: 96
	view := canvas.Rect{8, 8, 80, 80}
	bg := canvas.rgba(16, 20, 26, 255)
	pixels: [W * H]u32
	expected: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [32]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)

	// Frame 0: scrolled to -10 with hover=2, popup overlay, border, and clipped children.
	sb_record_screen(&l, W, H, view, {0, -10}, bg, 2, true, true, true)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)

	// Frame 1: scroll down (dy=-15), hover moves 2->4, popup stays unchanged.
	sb_record_screen(&l, W, H, view, {0, -25}, bg, 4, true, true, true)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect(t, l.has_blit_plan && l.blit_count == 1)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)

	sb_render_direct(expected[:], W, H, view, {0, -25}, bg, 4, true, true)
	pixels_equal(t, pixels[:], expected[:], "clipped child + overlay + hover + border")
}

@(test)
test_scroll_blit_two_buffer_swap_with_stale :: proc(t: ^testing.T) {
	W :: 96
	H :: 96
	view := canvas.Rect{8, 8, 80, 80}
	bg := canvas.rgba(30, 34, 40, 255)
	buf_a: [W * H]u32
	buf_b: [W * H]u32
	expected: [W * H]u32
	// Poison buf_b to prove stale subtraction + blit fills it cleanly.
	for &p in buf_b {
		p = 0xffff00ff
	}
	ca := canvas.canvas_make(buf_a[:], W, H, W)
	cb := canvas.canvas_make(buf_b[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [32]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)

	// Frame 0 into buf_a.
	sb_record_screen(&l, W, H, view, {0, -8}, bg, 1, true, true, false)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint_with_prev(&l, &ca, nil, canvas.damage_rects(&d)), Error.None)
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)

	// Frame 1 into buf_b with prev=buf_a and full surface stale (simulating fresh 2nd Wayland slot).
	sb_record_screen(&l, W, H, view, {0, -22}, bg, 1, true, true, false)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect(t, l.has_blit_plan && l.blit_count == 1)
	stale := [1]canvas.Rect{{0, 0, W, H}}
	testing.expect_value(t, paint_with_prev(&l, &cb, &ca, canvas.damage_rects(&d), nil, nil, stale[:]), Error.None)
	commit(&l)

	sb_render_direct(expected[:], W, H, view, {0, -22}, bg, 1, true, true)
	pixels_equal(t, buf_b[:], expected[:], "two-buffer swap with stale")
}

@(test)
test_scroll_blit_non_uniform_background_fallback :: proc(t: ^testing.T) {
	W :: 64
	H :: 64
	view := canvas.Rect{4, 4, 56, 56}
	pixels: [W * H]u32
	expected: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	direct := canvas.canvas_make(expected[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)

	record :: proc(l: ^List, view: canvas.Rect, off: [2]i32) {
		begin(l, W, H)
		// Non-uniform background (circle under layer) must disable scroll blit.
		fill_circle(l, 32, 32, 24, canvas.rgba(80, 120, 180, 255))
		if push_layer_screen(l, 55, view, off) {
			fill_rect(l, {view.x + 8, view.y + 8 + off[1], 24, 16}, canvas.rgba(220, 80, 40, 255))
			_ = pop_layer(l)
		}
	}
	record(&l, view, {0, 0})
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)

	record(&l, view, {0, 10})
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect(t, !l.has_blit_plan)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	commit(&l)

	canvas.fill_circle(&direct, 32, 32, 24, canvas.rgba(80, 120, 180, 255))
	direct.clip = view
	canvas.fill_rect(&direct, {view.x + 8, view.y + 18, 24, 16}, canvas.rgba(220, 80, 40, 255))
	pixels_equal(t, pixels[:], expected[:], "non-uniform fallback")
}

@(test)
test_scroll_blit_steady_frames_zero_alloc :: proc(t: ^testing.T) {
	W :: 96
	H :: 96
	view := canvas.Rect{8, 8, 80, 80}
	bg := canvas.rgba(20, 24, 30, 255)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	l: List
	init(&l, alloc)
	defer destroy(&l)
	pixels: [W * H]u32
	c := canvas.canvas_make(pixels[:], W, H, W)
	store: [32]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)

	for f in 0 ..< 4 {
		sb_record_screen(&l, W, H, view, {0, -i32(f * 6)}, bg, 1, true, true, true)
		testing.expect_value(t, changed(&l, &d), Error.None)
		testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
		commit(&l)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	}
	a0 := track.total_allocation_count
	b0 := track.total_memory_allocated
	for f in 4 ..< 12 {
		sb_record_screen(&l, W, H, view, {0, -i32(f * 6)}, bg, 1, true, true, true)
		testing.expect_value(t, changed(&l, &d), Error.None)
		testing.expect(t, l.has_blit_plan && l.blit_count == 1)
		testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
		commit(&l)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	}
	testing.expect_value(t, track.total_allocation_count, a0)
	testing.expect_value(t, track.total_memory_allocated, b0)
}
