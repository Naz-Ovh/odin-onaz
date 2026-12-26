#+build !js
// Allocation failure coverage: every allocation point in a two-frame
// workload must fail cleanly through changed/paint and free everything.
package display_list

import "base:runtime"
import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"

@(private)
Fail_Alloc :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
}

@(private)
fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Fail_Alloc)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.count
		st.count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
alloc_custom_draw :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	_ = user
	canvas.fill_rect(c, rect, canvas.rgba(12, 34, 56, 255))
}

@(private)
alloc_record_frame :: proc(
	l: ^List,
	frame: int,
	src: []u32,
) {
	begin(l, 64, 48)
	base := u8(10 + frame * 60)
	fill_rect(l, {0, 0, 64, 48}, canvas.rgba(base, 20, 30, 255))
	if !push_clip(l, {2, 2, 58, 42}) {}
	pts := [4][2]f32{{4, 4}, {20 + f32(frame), 12}, {30, 28}, {44, 8}}
	stroke_polyline(l, pts[:], 1.5, canvas.rgba(200, u8(80 + frame * 40), 20, 255), true)
	sub_pts := [3][2]f32{{0, 0}, {12, 4}, {6, 16}}
	subs := [1]canvas.Path_Subpath{{points = sub_pts[:], closed = false}}
	draw_line_icon(l, subs[:], 4 + i32(frame) * 3, 4, 16, 24, 1.5, canvas.rgba(250, 250, 20, 255))
	text(l, {8, 4, 40, 22}, 8, 18, "hello", canvas.rgba(240, 240, 240, 255), 36, u64(7 + frame))
	blit_scaled_rounded(l, {20, 10, 16, 16}, canvas.corners_all(3), src, 8, 8, 8, {0, 0, 8, 8}, .Bilinear, u64(frame))
	custom(l, {36, 20, 14, 14}, u64(frame + 1), alloc_custom_draw, nil)
	for i in 0 ..< 40 {
		x := i32((i * 5 + frame) % 40)
		col := canvas.rgba(u8(30 + i * 15 + frame * 30), u8(200 - i * 9), 100, 255)
		fill_rounded_rect(l, {x, 30 + i32(i % 3) * 4, 8, 5}, 2, col)
	}
	if !pop_clip(l) {}
	if !push_layer(l, 9, {10, 10, 36, 30}, {i32(frame), 1}) {}
	fill_circle(l, 20 + f32(frame), 20, 4, canvas.rgba(20, 220, 180, 255))
	stroke_line(l, 12, 12, 40, 32, 1, canvas.rgba(200, 100, 250, 255))
	if !pop_layer(l) {}
}

@(private)
alloc_run_once :: proc(
	alloc: runtime.Allocator,
	src: []u32,
	imgs: ^Test_Image_Set,
) -> (changed_err, paint_err: Error) {
	_ = imgs
	l: List
	init(&l, alloc)
	defer destroy(&l)
	pixels: [64 * 48]u32
	c := canvas.canvas_make(pixels[:], 64, 48, 64)
	store: [32]canvas.Rect
	d: canvas.Damage
	if err := canvas.damage_init(&d, store[:], 64, 48); err != .None {
		return .Bad_Damage, .Bad_Damage
	}
	for frame in 0 ..< 2 {
		alloc_record_frame(&l, frame, src)
		_ = canvas.damage_reset(&d)
		ce := changed(&l, &d)
		if ce != .None && changed_err == .None {
			changed_err = ce
		}
		pe := paint(&l, &c, canvas.damage_rects(&d), nil, nil)
		if pe != .None && paint_err == .None {
			paint_err = pe
		}
		if ce == .None && pe == .None {
			commit(&l)
		}
	}
	return changed_err, paint_err
}

@(test)
test_allocator_fails_at_every_point :: proc(t: ^testing.T) {
	src: [64]u32
	for &p, i in src {
		p = u32(canvas.rgba(u8(i * 7), u8(i * 13), u8(i * 29), 255))
	}
	imgs: Test_Image_Set
	image_init(&imgs)
	// First count every allocation point in the complete workload.
	count_state := Fail_Alloc{backing = context.allocator, fail_at = -1}
	count_alloc := runtime.Allocator{procedure = fail_alloc_proc, data = &count_state}
	ce, pe := alloc_run_once(count_alloc, src[:], &imgs)
	testing.expect_value(t, ce, Error.None)
	testing.expect_value(t, pe, Error.None)
	total_points := count_state.count
	testing.expect(t, total_points > 8)
	for fail_at in 0 ..< total_points {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		backing := mem.tracking_allocator(&track)
		st := Fail_Alloc{backing = backing, fail_at = fail_at}
		fail_alloc := runtime.Allocator{procedure = fail_alloc_proc, data = &st}
		cerr, perr := alloc_run_once(fail_alloc, src[:], &imgs)
		testing.expectf(t, cerr != .None || perr != .None,
			"failure at allocation %d of %d returned no error", fail_at, total_points)
		if cerr == .Out_Of_Memory {
			// claimed full damage; checked in the targeted test below.
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_oom_reports_full_damage :: proc(t: ^testing.T) {
	src: [64]u32
	for &p, i in src {
		p = u32(canvas.rgba(u8(i * 7), u8(i * 13), u8(i * 29), 255))
	}
	imgs: Test_Image_Set
	image_init(&imgs)
	count_state := Fail_Alloc{backing = context.allocator, fail_at = -1}
	count_alloc := runtime.Allocator{procedure = fail_alloc_proc, data = &count_state}
	_, _ = alloc_run_once(count_alloc, src[:], &imgs)
	total_points := count_state.count
	found_oom := false
	for fail_at in 0 ..< total_points {
		st := Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		fail_alloc := runtime.Allocator{procedure = fail_alloc_proc, data = &st}
		l: List
		init(&l, fail_alloc)
		pixels: [64 * 48]u32
		c := canvas.canvas_make(pixels[:], 64, 48, 64)
		store: [32]canvas.Rect
		d: canvas.Damage
		testing.expect_value(t, canvas.damage_init(&d, store[:], 64, 48), canvas.Damage_Error.None)
		alloc_record_frame(&l, 0, src[:])
		ce := changed(&l, &d)
		if ce == .Out_Of_Memory {
			found_oom = true
			rects := canvas.damage_rects(&d)
			testing.expect(t, len(rects) >= 1)
			if len(rects) > 0 {
				testing.expect_value(t, rects[0], canvas.Rect{0, 0, 64, 48})
			}
		}
		pe := paint(&l, &c, canvas.damage_rects(&d), nil, nil)
		if ce == .None && pe == .None {
			commit(&l)
		}
		destroy(&l)
	}
	testing.expect(t, found_oom)
}

@(private)
One_Fail :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
	failed:  bool,
}

@(private)
one_fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^One_Fail)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.count
		st.count += 1
		if !st.failed && st.fail_at >= 0 && idx == st.fail_at {
			st.failed = true
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
one_fail_run :: proc(
	alloc: runtime.Allocator,
	src: []u32,
	cmd_counts: ^[2]int,
	pixels_out: []u32,
) -> (changed_err, paint_err: Error) {
	l: List
	init(&l, alloc)
	defer destroy(&l)
	pixels: [64 * 48]u32
	c := canvas.canvas_make(pixels[:], 64, 48, 64)
	store: [32]canvas.Rect
	d: canvas.Damage
	if err := canvas.damage_init(&d, store[:], 64, 48); err != .None {
		return .Bad_Damage, .Bad_Damage
	}
	for frame in 0 ..< 2 {
		alloc_record_frame(&l, frame, src)
		cmd_counts[frame] = len(l.current.offsets)
		_ = canvas.damage_reset(&d)
		ce := changed(&l, &d)
		if ce != .None && changed_err == .None {
			changed_err = ce
		}
		pe := paint(&l, &c, canvas.damage_rects(&d), nil, nil)
		if pe != .None && paint_err == .None {
			paint_err = pe
		}
		if ce == .None && pe == .None {
			commit(&l)
		}
	}
	copy(pixels_out, pixels[:])
	return changed_err, paint_err
}

@(test)
test_single_allocation_failure_never_loses_commands :: proc(t: ^testing.T) {
	src: [64]u32
	for &p, i in src {
		p = u32(canvas.rgba(u8(i * 7), u8(i * 13), u8(i * 29), 255))
	}
	base_state := One_Fail{backing = context.allocator, fail_at = -1}
	base_alloc := runtime.Allocator{procedure = one_fail_proc, data = &base_state}
	baseline_cmds: [2]int
	baseline_pixels: [64 * 48]u32
	ce, pe := one_fail_run(base_alloc, src[:], &baseline_cmds, baseline_pixels[:])
	testing.expect_value(t, ce, Error.None)
	testing.expect_value(t, pe, Error.None)
	testing.expect(t, baseline_cmds[0] > 10 && baseline_cmds[1] > 10)
	total_points := base_state.count
	testing.expect(t, total_points > 8)
	for fail_at in 0 ..< total_points {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		backing := mem.tracking_allocator(&track)
		st := One_Fail{backing = backing, fail_at = fail_at}
		fail_alloc := runtime.Allocator{procedure = one_fail_proc, data = &st}
		cmds: [2]int
		pixels: [64 * 48]u32
		cerr, perr := one_fail_run(fail_alloc, src[:], &cmds, pixels[:])
		if cerr == .None && perr == .None {
			testing.expectf(t, cmds[0] == baseline_cmds[0] && cmds[1] == baseline_cmds[1],
				"single fail at %d lost commands: %v vs %v", fail_at, cmds, baseline_cmds)
			testing.expectf(t, mem.compare(mem.slice_to_bytes(pixels[:]), mem.slice_to_bytes(baseline_pixels[:])) == 0,
				"single fail at %d produced an incomplete frame", fail_at)
		} else {
			testing.expectf(t, cerr != .None || perr != .None, "single fail %d", fail_at)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_init_failure_keeps_given_allocator :: proc(t: ^testing.T) {
	st := One_Fail{backing = context.allocator, fail_at = 0}
	fail_alloc := runtime.Allocator{procedure = one_fail_proc, data = &st}
	l: List
	init(&l, fail_alloc)
	testing.expect(t, !l.initialized)
	testing.expect(t, l.allocator.procedure == one_fail_proc)
	testing.expect(t, l.allocator.data == rawptr(&st))
	// begin must retry with the given allocator, not context.allocator.
	before := st.count
	begin(&l, 8, 8)
	testing.expect(t, l.initialized)
	testing.expect(t, st.count > before)
	destroy(&l)
}
