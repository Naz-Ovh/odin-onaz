// Group input: Pointer_Move hit/hover dispatch on a committed rows20 tree.
package main

import "core:time"
import ui "onaz:ui"

INPUT_POINTS :: 64

Input_Point :: struct {
	x, y: i32,
}

Input_Case :: struct {
	count: int,
}

INPUT_CASES := [?]Input_Case{
	{count = 1000},
	{count = 10000},
}

@(require_results)
input_paint_frame :: proc(w: ^World, v: Build_Variant, name: string, handles: []ui.Node_Handle = nil) -> (area: i64, ok: bool) {
	if err := ui.frame_begin(&w.ctx, w.surface, w.w, w.h, 1000); err != nil {
		fail_case_err(name, "frame_begin", err)
		return 0, false
	}
	if err := build_tree(&w.ctx, v, handles); err != nil {
		fail_case_err(name, "build", err)
		return 0, false
	}
	committed, ferr := ui.frame_end(&w.ctx)
	if !committed || ferr != nil {
		if ferr != nil {
			fail_case_err(name, "frame_end did not commit", ferr)
		} else {
			fail_case(name, "frame_end did not commit")
		}
		return 0, false
	}
	area = damage_area(&w.ctx)
	if err := ack_frame(&w.ctx); err != nil {
		fail_case_err(name, "ack", err)
		return 0, false
	}
	free_all(context.temp_allocator)
	return area, true
}

@(require_results)
input_collect_points :: proc(ctx: ^ui.Context, handles: []ui.Node_Handle, points: ^[INPUT_POINTS]Input_Point) -> int {
	n := 0
	for h in handles {
		r, ok := ui.node_rect(ctx, h)
		if !ok || r.w <= 0 || r.h <= 0 {
			continue
		}
		cx := r.x + r.w / 2
		cy := r.y + r.h / 2
		if cx <= 0 || cx >= BUILD_W || cy <= 0 || cy >= BUILD_H {
			continue
		}
		points[n] = Input_Point{x = cx, y = cy}
		n += 1
		if n == INPUT_POINTS {
			break
		}
	}
	return n
}

@(require_results)
run_input_case :: proc(c: Input_Case, frame_override: int) -> (Result, bool) {
	res := result_make("input/pointer_move/%d", c.count)
	name := result_name(&res)
	frames := frames_for_case(name, frame_override)
	v := Build_Variant{slug = "", count = c.count, row_groups = c.count / 20}
	cap_nodes := c.count + v.row_groups + 64
	cap_strings := c.count * 32 + v.row_groups * 32 + 2048
	st: Stub_Text
	st.char_w = 7
	w: World
	if err := world_init(&w, BUILD_W, BUILD_H, stub_iface(&st), context.allocator, cap_nodes, cap_strings, 64, 0); err != nil {
		fail_case_err(name, "world init", err)
		return res, false
	}
	defer world_destroy(&w)

	handles := make([]ui.Node_Handle, c.count, context.allocator)
	defer delete(handles)
	if area, ok := input_paint_frame(&w, v, name, handles); !ok {
		return res, false
	} else if area <= 0 {
		fail_case(name, "prime frame painted nothing")
		return res, false
	}
	if !surface_nonzero(w.pixels) {
		fail_case(name, "prime frame left a blank surface")
		return res, false
	}
	points: [INPUT_POINTS]Input_Point
	npoints := input_collect_points(&w.ctx, handles, &points)
	if npoints < 2 {
		fail_case(name, "needs at least two committed button points")
		return res, false
	}

	samples := make([]f64, frames, context.allocator)
	defer delete(samples)
	painted := make([]i64, frames, context.allocator)
	defer delete(painted)
	total := WARMUP_FRAMES + frames
	for iter in 0 ..< total {
		p := points[iter % npoints]
		t0 := time.tick_now()
		_, derr := ui.dispatch(&w.ctx, ui.Event(ui.Pointer_Move{x = p.x, y = p.y}))
		elapsed := time.duration_microseconds(time.tick_since(t0))
		if derr != nil {
			fail_case_err(name, "pointer dispatch", derr)
			return res, false
		}
		area, ok := input_paint_frame(&w, v, name)
		if !ok {
			return res, false
		}
		if area <= 0 {
			fail_case(name, "pointer move painted nothing")
			return res, false
		}
		if iter >= WARMUP_FRAMES {
			i := iter - WARMUP_FRAMES
			samples[i] = elapsed
			painted[i] = area
		}
	}
	res.median_us, res.min_us, res.p99_us = finalize_timing(samples)
	res.painted_px = median_i64(painted)
	res.checksum = checksum_pixels(w.pixels)
	return res, true
}

@(require_results)
run_input_cases :: proc(frame_override: int, filter: string, results: ^[dynamic]Result) -> bool {
	for c in INPUT_CASES {
		probe := result_make("input/pointer_move/%d", c.count)
		if !contains_text(result_name(&probe), filter) {
			continue
		}
		res, ok := run_input_case(c, frame_override)
		if !ok {
			return false
		}
		append(results, res)
	}
	return true
}
