#+build !js
// Opacity group tests: rewritten records equal hand-scaled recording,
// stack errors, change detection, scroll blits, failures and allocation.
package display_list

import "base:builtin"
import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"

// hand_scale is the per-channel reference for scale_color.
@(private)
hand_scale :: proc(color: canvas.Color, opacity: u8) -> canvas.Color {
	out: u32
	for shift := u32(0); shift < 32; shift += 8 {
		x := ((u32(color) >> shift) & 255) * u32(opacity) + 128
		out |= ((x + (x >> 8)) >> 8) << shift
	}
	return canvas.Color(out)
}

@(test)
test_opacity_scale_color_rounds_like_reference :: proc(t: ^testing.T) {
	for value in 0 ..< 256 {
		for opacity in 0 ..< 256 {
			color := u32(value) * 0x00010001 | u32(255 - value) * 0x01000100
			want := u32(hand_scale(canvas.Color(color), u8(opacity)))
			if got := scale_color(color, u32(opacity)); got != want {
				testing.expectf(t, false, "color %08x opacity %d: %08x, want %08x", color, opacity, got, want)
				return
			}
		}
	}
}

@(private)
Fade :: struct {
	color: canvas.Color,
	group: bool,
}

// record_every_color records one command of each kind with a colour, at
// the root and inside a clipped layer; group fades it or scales by hand.
@(private)
record_every_color :: proc(l: ^List, fade: Fade, opacity: u8) {
	col := fade.color if fade.group else hand_scale(fade.color, opacity)
	begin(l, 64, 64)
	if fade.group && !push_opacity(l, opacity) {}
	for pass in 0 ..< 2 {
		if pass == 1 {
			if !push_layer(l, 7, {4, 4, 56, 56}, {3, -2}) {}
			if !push_clip(l, {0, 0, 40, 40}) {}
		}
		fill_rect(l, {1, 1, 20, 20}, col)
		fill_rounded_rect(l, {2, 2, 20, 20}, 4, col)
		fill_rounded_rect_corners(l, {3, 3, 20, 20}, {1, 2, 3, 4}, col)
		stroke_rounded_rect(l, {4, 4, 20, 20}, 3, 2, col)
		stroke_rounded_rect_corners(l, {5, 5, 20, 20}, {1, 2, 3, 4}, 2, col)
		fill_circle(l, 20, 20, 8, col)
		stroke_circle(l, 24, 24, 8, 2, col)
		stroke_line(l, 2, 2, 40, 30, 2, col)
		pts := [3][2]f32{{3, 30}, {18, 40}, {30, 22}}
		stroke_polyline(l, pts[:], 2, col, true)
		fill_triangle(l, {30, 30}, {50, 32}, {34, 50}, col)
		draw_icon(l, .Search, 6, 6, 16, col)
		sub := [3][2]f32{{0, 0}, {12, 4}, {6, 16}}
		subs := [1]canvas.Path_Subpath{{points = sub[:]}}
		draw_line_icon(l, subs[:], 8, 8, 20, 24, 2, col)
		text(l, {2, 2, 50, 30}, 4, 24, "fade", col, 40, 3)
		text(l, {2, 2, 50, 30}, 4, 24, "", col, 40, 3)
		if pass == 1 {
			if !pop_clip(l) {}
			if !pop_layer(l) {}
		}
	}
	if fade.group && !pop_opacity(l) {}
}

@(test)
test_opacity_records_equal_hand_scaled_colors :: proc(t: ^testing.T) {
	a, b: List
	init(&a)
	init(&b)
	defer destroy(&a)
	defer destroy(&b)
	color := canvas.rgba(201, 119, 53, 230)
	for opacity in ([]u8{3, 64, 128, 254, 255}) {
		record_every_color(&a, {color, true}, opacity)
		record_every_color(&b, {color, false}, opacity)
		testing.expect_value(t, frame_count(&a.current), 28)
		testing.expectf(t, frame_exact_equal(&a.current, &b.current), "records differ at opacity %d", opacity)
		testing.expect_value(t, len(a.current.hashes), len(b.current.hashes))
		for h, i in a.current.hashes {
			testing.expectf(t, h == b.current.hashes[i], "hash %d differs at opacity %d", i, opacity)
		}
	}
}

@(test)
test_opacity_zero_paints_nothing :: proc(t: ^testing.T) {
	pixels: [64 * 64]u32
	c := canvas.canvas_make(pixels[:], 64, 64, 64)
	l: List
	init(&l)
	defer destroy(&l)
	record_every_color(&l, {canvas.rgba(201, 119, 53, 255), true}, 0)
	full := []canvas.Rect{{0, 0, 64, 64}}
	testing.expect_value(t, paint(&l, &c, full, render_test_text), Error.None)
	for p, i in pixels {
		if p != 0 {
			testing.expectf(t, false, "pixel %d is %08x", i, p)
			return
		}
	}
}

// Colour glyphs ignore the text colour, so opacity 0 must skip the call.
@(test)
test_opacity_zero_never_calls_text_proc :: proc(t: ^testing.T) {
	pixels: [64 * 64]u32
	c := canvas.canvas_make(pixels[:], 64, 64, 64)
	l: List
	init(&l)
	defer destroy(&l)
	colour_glyph :: proc(user: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, color: canvas.Color, max_w: i32, font: u64) {
		(^int)(user)^ += 1
	}
	full := []canvas.Rect{{0, 0, 64, 64}}
	for opacity in ([]u8{0, 1}) {
		calls := 0
		record_every_color(&l, {canvas.rgba(201, 119, 53, 255), true}, opacity)
		testing.expect_value(t, paint(&l, &c, full, colour_glyph, &calls), Error.None)
		testing.expect_value(t, calls > 0, opacity == 1)
	}
}

@(test)
test_opacity_keeps_clear_image_and_custom :: proc(t: ^testing.T) {
	a, b: List
	init(&a)
	init(&b)
	defer destroy(&a)
	defer destroy(&b)
	src: [16]u32 = 0xff808080
	record :: proc(l: ^List, src: []u32, group: bool) {
		begin(l, 16, 16)
		if group && !push_opacity(l, 10) {}
		clear(l, canvas.rgba(1, 2, 3, 255))
		blit_scaled(l, {0, 0, 8, 8}, src, 4, 4, 4, {0, 0, 4, 4})
		custom(l, {0, 0, 8, 8}, 1, opaque_custom_draw, nil)
		if group && !pop_opacity(l) {}
	}
	record(&a, src[:], true)
	record(&b, src[:], false)
	testing.expect(t, frame_exact_equal(&a.current, &b.current))
}

@(test)
test_opacity_stack_errors :: proc(t: ^testing.T) {
	l: List
	init(&l)
	defer destroy(&l)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], 32, 32), canvas.Damage_Error.None)
	testing.expect(t, !push_opacity(&l, 1))
	testing.expect(t, !pop_opacity(&l))

	begin(&l, 32, 32)
	testing.expect(t, !pop_opacity(&l))
	testing.expect_value(t, changed(&l, &d), Error.Unbalanced)

	begin(&l, 32, 32)
	testing.expect(t, push_opacity(&l, 9))
	testing.expect_value(t, changed(&l, &d), Error.Unbalanced)

	begin(&l, 32, 32)
	testing.expect(t, push_opacity(&l, 9))
	testing.expect(t, push_clip(&l, {0, 0, 8, 8}))
	testing.expect(t, !pop_opacity(&l))
	testing.expect(t, pop_clip(&l))
	testing.expect(t, !pop_clip(&l))
	testing.expect(t, !pop_layer(&l))
	testing.expect(t, pop_opacity(&l))
	testing.expect_value(t, changed(&l, &d), Error.Unbalanced)

	begin(&l, 32, 32)
	for _ in 0 ..< MAX_DEPTH {
		testing.expect(t, push_opacity(&l, 200))
	}
	testing.expect(t, !push_opacity(&l, 200))
}

@(test)
test_opacity_change_damages_only_group :: proc(t: ^testing.T) {
	l: List
	init(&l)
	defer destroy(&l)
	pixels: [64 * 64]u32
	c := canvas.canvas_make(pixels[:], 64, 64, 64)
	store: [16]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], 64, 64), canvas.Damage_Error.None)
	record :: proc(l: ^List, opacity: u8) {
		begin(l, 64, 64)
		fill_rect(l, {0, 0, 64, 64}, canvas.rgba(10, 20, 30, 255))
		if !push_opacity(l, opacity) {}
		fill_rect(l, {8, 8, 16, 16}, canvas.rgba(200, 100, 50, 255))
		if !pop_opacity(l) {}
		fill_rect(l, {40, 40, 8, 8}, canvas.rgba(1, 200, 1, 255))
	}
	record(&l, 255)
	testing.expect_value(t, changed(&l, &d), Error.None)
	testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
	testing.expect(t, command_opaque_covers(&l.current, 1, {8, 8, 16, 16}))
	commit(&l)
	testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
	record(&l, 128)
	testing.expect(t, !command_opaque_covers(&l.current, 1, {8, 8, 16, 16}))
	testing.expect_value(t, changed(&l, &d), Error.None)
	rects := canvas.damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], canvas.Rect{8, 8, 16, 16})
	}
}

@(test)
test_opacity_scroll_blit_equals_full_paint :: proc(t: ^testing.T) {
	W :: 96
	H :: 96
	record :: proc(l: ^List, offset: i32, opacity: u8) {
		begin(l, W, H)
		fill_rect(l, {0, 0, W, H}, canvas.rgba(10, 20, 30, 255))
		if !push_layer(l, 5, {8, 8, 80, 80}, {0, offset}) {}
		if !push_opacity(l, opacity) {}
		for i in 0 ..< 12 {
			fill_rect(l, {12, 8 + i32(i) * 12, 60, 10}, canvas.rgba(u8(40 + i * 17), 90, 200, 255))
		}
		if !pop_opacity(l) {}
		if !pop_layer(l) {}
	}
	inc_pixels, ref_pixels: [W * H]u32
	inc := canvas.canvas_make(inc_pixels[:], W, H, W)
	ref := canvas.canvas_make(ref_pixels[:], W, H, W)
	l, full: List
	init(&l)
	init(&full)
	defer destroy(&l)
	defer destroy(&full)
	store: [32]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	opacities := [8]u8{200, 200, 200, 90, 90, 255, 0, 0}
	blits := 0
	for opacity, frame in opacities {
		record(&l, -i32(frame) * 3, opacity)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
		testing.expect_value(t, changed(&l, &d), Error.None)
		blits += l.blit_count
		testing.expect_value(t, paint(&l, &inc, canvas.damage_rects(&d)), Error.None)
		commit(&l)
		record(&full, -i32(frame) * 3, opacity)
		ref_pixels = 0
		testing.expect_value(t, paint(&full, &ref, []canvas.Rect{{0, 0, W, H}}), Error.None)
		testing.expectf(t, mem.compare(mem.slice_to_bytes(inc_pixels[:]), mem.slice_to_bytes(ref_pixels[:])) == 0, "frame %d differs", frame)
	}
	testing.expect(t, blits > 0)
}

@(private)
Test_Group :: struct {
	first, last: int,
	opacity:     u8,
}

// op_depth_change is the marker nesting step of one scene op.
@(private)
op_depth_change :: proc(k: Op_Kind) -> int {
	#partial switch k {
	case .Push_Clip, .Push_Layer:
		return 1
	case .Pop_Clip, .Pop_Layer:
		return -1
	}
	return 0
}

// random_groups picks op ranges that are balanced in clips and layers and
// nest properly with each other, listed outer first.
@(private)
random_groups :: proc(ops: []Op, r: ^Test_Rng, groups: []Test_Group) -> int {
	n := 0
	outer: for _ in 0 ..< 12 {
		if n == len(groups) || len(ops) == 0 {
			break
		}
		first := rng_int(r, len(ops))
		last := first + rng_int(r, len(ops) - first)
		depth := 0
		for op in ops[first:last + 1] {
			depth += op_depth_change(op.kind)
			if depth < 0 {
				continue outer
			}
		}
		if depth != 0 {
			continue
		}
		at := n
		for g, i in groups[:n] {
			disjoint := last < g.first || first > g.last
			inside := first >= g.first && last <= g.last
			around := first <= g.first && last >= g.last
			if !disjoint && !inside && !around {
				continue outer
			}
			if around && at == n {
				at = i
			}
		}
		for i := n; i > at; i -= 1 {
			groups[i] = groups[i - 1]
		}
		values := [5]u8{0, 1, 128, 255, 77}
		groups[at] = {first, last, values[rng_int(r, len(values))]}
		n += 1
	}
	return n
}

@(private)
record_grouped :: proc(l: ^List, ops: []Op, groups: []Test_Group, imgs: ^Test_Image_Set) -> bool {
	for _, i in ops {
		for g in groups {
			if g.first == i {
				push_opacity(l, g.opacity) or_return
			}
		}
		record_ops(l, ops[i:i + 1], imgs)
		for g in groups {
			if g.last == i {
				pop_opacity(l) or_return
			}
		}
	}
	return true
}

// scale_ops applies each group's opacity to the colours by hand, innermost
// first; Clear and Custom keep their own.
@(private)
scale_ops :: proc(ops: []Op, groups: []Test_Group) {
	for &op, i in ops {
		if op.kind == .Clear || op.kind == .Custom {
			continue
		}
		#reverse for g in groups {
			if i >= g.first && i <= g.last {
				op.color = hand_scale(op.color, g.opacity)
			}
		}
	}
}

@(test)
test_random_opacity_groups :: proc(t: ^testing.T) {
	W :: RANDOM_W
	H :: RANDOM_H
	inc_pixels, full_pixels, ref_pixels: [W * H]u32
	inc := canvas.canvas_make(inc_pixels[:], W, H, W)
	full := canvas.canvas_make(full_pixels[:], W, H, W)
	l, hand: List
	init(&l)
	init(&hand)
	defer destroy(&l)
	defer destroy(&hand)
	imgs: Test_Image_Set
	image_init(&imgs)
	r := Test_Rng{s = 0xfade0fade0fade}
	ops, scaled: [dynamic]Op
	defer delete(ops)
	defer delete(scaled)
	build_scene(&ops, &r)
	store: [32]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	groups: [6]Test_Group
	count := 0
	for frame in 0 ..< RANDOM_FRAMES {
		// Some frames change only opacities, others the scene too.
		if frame % 3 == 0 || count == 0 {
			mutate_scene(&ops, &r)
			count = random_groups(ops[:], &r, groups[:])
		} else {
			groups[rng_int(&r, count)].opacity = u8(rng_int(&r, 256))
		}
		begin(&l, W, H)
		testing.expect(t, record_grouped(&l, ops[:], groups[:count], &imgs))
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
		if err := changed(&l, &d); err != Error.None {
			testing.expectf(t, false, "frame %d changed error %v", frame, err)
			return
		}
		if err := paint(&l, &inc, canvas.damage_rects(&d), render_test_text); err != Error.None {
			testing.expectf(t, false, "frame %d paint error %v", frame, err)
			return
		}
		commit(&l)

		builtin.clear(&scaled)
		append(&scaled, ..ops[:])
		scale_ops(scaled[:], groups[:count])
		begin(&hand, W, H)
		record_ops(&hand, scaled[:], &imgs)
		full_pixels = 0
		testing.expect_value(t, paint(&hand, &full, []canvas.Rect{{0, 0, W, H}}, render_test_text), Error.None)
		ref_pixels = 0
		ref_canvas := canvas.canvas_make(ref_pixels[:], W, H, W)
		ref_render(scaled[:], &ref_canvas, &imgs)
		for p, i in inc_pixels {
			if p != full_pixels[i] || p != ref_pixels[i] {
				testing.expectf(t, false, "frame %d pixel %d: group %08x hand %08x direct %08x", frame, i, p, full_pixels[i], ref_pixels[i])
				return
			}
		}
	}
}

@(test)
test_opacity_survives_allocation_failures :: proc(t: ^testing.T) {
	for fail_at in 0 ..< 200 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		st := Fail_Alloc{backing = mem.tracking_allocator(&track), fail_at = fail_at}
		l: List
		init(&l, {procedure = fail_alloc_proc, data = &st})
		record_every_color(&l, {canvas.rgba(200, 100, 50, 255), true}, 90)
		for i in 0 ..< 200 {
			if !push_opacity(&l, 90) {
				break
			}
			fill_rect(&l, {0, 0, 8 + i32(i % 8), 8}, canvas.rgba(9, 9, 9, 255))
			text(&l, {0, 0, 40, 20}, 0, 12, "a longer string to grow data", canvas.rgba(9, 9, 9, 255), 40, 1)
			testing.expect(t, pop_opacity(&l))
		}
		destroy(&l)
		testing.expect_value(t, len(track.allocation_map), 0)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_opacity_repeated_frames_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	l: List
	init(&l, mem.tracking_allocator(&track))
	defer destroy(&l)
	color := canvas.rgba(200, 100, 50, 255)
	for _ in 0 ..< 3 {
		record_every_color(&l, {color, true}, 100)
		commit(&l)
	}
	allocs := track.total_allocation_count
	for frame in 0 ..< 8 {
		record_every_color(&l, {color, true}, u8(frame * 30))
		commit(&l)
	}
	testing.expect_value(t, track.total_allocation_count, allocs)
}
