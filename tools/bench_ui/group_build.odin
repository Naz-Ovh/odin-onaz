// Group build: stub-text sibling button layouts measured as build and
// frame_end, built by string id (build/) and by call site (build_at/).
package main

import "core:time"
import "onaz:gfx/canvas"
import ui "onaz:ui"

BUILD_W :: 800
BUILD_H :: 600

// Stub_Text is the deterministic no-font Text_Iface for build cases.
Stub_Text :: struct {
	char_w: i32,
}

stub_measure :: proc(ctx: rawptr, text: string, style: ui.Text_Style) -> (w, h: i32, err: ui.Error) {
	st := cast(^Stub_Text)ctx
	return i32(len(text)) * st.char_w, style.size_px, nil
}

stub_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x: i32, baseline: i32, text: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (w: i32, err: ui.Error) {
	_ = ctx
	_ = c
	_ = x
	_ = baseline
	_ = style
	_ = color
	w = min(i32(len(text)) * 7, max_w)
	return w, nil
}

stub_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (ascent, descent, line_h: i32) {
	_ = ctx
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

stub_iface :: proc(st: ^Stub_Text) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx     = rawptr(st),
		measure = stub_measure,
		draw    = stub_draw,
		metrics = stub_metrics,
	}
}

Build_Variant :: struct {
	slug:       string,
	count:      int,
	row_groups: int, // 0 = flat siblings; otherwise horizontal rows of count/row_groups
}

BUILD_VARIANTS := [?]Build_Variant{
	{slug = "flat/100", count = 100, row_groups = 0},
	{slug = "flat/1000", count = 1000, row_groups = 0},
	{slug = "flat/2000", count = 2000, row_groups = 0},
	{slug = "flat/10000", count = 10000, row_groups = 0},
	{slug = "rows20/1000", count = 1000, row_groups = 50},
	{slug = "rows20/10000", count = 10000, row_groups = 500},
}

@(require_results)
build_checksum_ok :: proc(pixels: []u32) -> bool {
	return surface_nonzero(pixels)
}

// build_tree emits the requested layout; it returns ui.Error like any frame build.
@(require_results)
build_tree :: proc(ctx: ^ui.Context, fx: ^Fixtures, v: Build_Variant) -> ui.Error {
	ui.column(ctx, "root", {pad = 8, gap = 4, grow = 1}) or_return
	if v.row_groups == 0 {
		for i in 0 ..< v.count {
			_, err := ui.button(ctx, fx.build_ids.items[i], "Button")
			if err != nil {
				return err
			}
		}
	} else {
		per := v.count / v.row_groups
		for g in 0 ..< v.row_groups {
			ui.row(ctx, fx.row_ids.items[g], {gap = 4}) or_return
			for i in 0 ..< per {
				idx := g * per + i
				_, err := ui.button(ctx, fx.build_ids.items[idx], "Button")
				if err != nil {
					return err
				}
			}
			ui.end(ctx) or_return
		}
	}
	ui.end(ctx) or_return
	return nil
}

// build_tree_at is build_tree through the call-site forms: rows carry a
// key, buttons are told apart by order. Failures surface at frame_end.
@(require_results)
build_tree_at :: proc(ctx: ^ui.Context, v: Build_Variant) -> ui.Error {
	ui.column_at(ctx, {pad = 8, gap = 4, grow = 1})
	if v.row_groups == 0 {
		for _ in 0 ..< v.count {
			_ = ui.button_at(ctx, "Button")
		}
	} else {
		per := v.count / v.row_groups
		for g in 0 ..< v.row_groups {
			ui.row_at(ctx, {key = g, gap = 4, pad = 0})
			for _ in 0 ..< per {
				_ = ui.button_at(ctx, "Button")
			}
			ui.end(ctx) or_return
		}
	}
	ui.end(ctx) or_return
	return nil
}

// Build_Form picks the signatures a build case goes through.
Build_Form :: enum {
	Id,
	At,
}

BUILD_GROUPS := [Build_Form]string{.Id = "build", .At = "build_at"}

@(require_results)
run_build_variant :: proc(fx: ^Fixtures, v: Build_Variant, form: Build_Form, frame_override: int) -> (build_res, end_res: Result, ok: bool) {
	build_name := result_make("%s/%s", BUILD_GROUPS[form], v.slug)
	end_name := result_make("%s/%s/frame_end", BUILD_GROUPS[form], v.slug)
	build_res = build_name
	end_res = end_name
	frames := frames_for_case(result_name(&build_name), frame_override)

	cap_nodes := v.count + v.row_groups + 64
	cap_strings := v.count * 32 + v.row_groups * 32 + 2048
	st: Stub_Text
	st.char_w = 7
	w: World
	if err := world_init(&w, BUILD_W, BUILD_H, stub_iface(&st), context.allocator, cap_nodes, cap_strings, 64, 0); err != nil {
		fail_case_err(result_name(&build_name), "world init", err)
		return build_res, end_res, false
	}
	defer world_destroy(&w)

	samples_build := make([]f64, frames, context.allocator)
	defer delete(samples_build)
	samples_end := make([]f64, frames, context.allocator)
	defer delete(samples_end)
	painted := make([]i64, frames, context.allocator)
	defer delete(painted)

	total := 1 + WARMUP_FRAMES + frames
	for f in 0 ..< total {
		t0 := time.tick_now()
		if err := ui.frame_begin(&w.ctx, w.surface, w.w, w.h, 1000); err != nil {
			fail_case_err(result_name(&build_name), "frame_begin", err)
			return build_res, end_res, false
		}
		berr: ui.Error
		switch form {
		case .Id:
			berr = build_tree(&w.ctx, fx, v)
		case .At:
			berr = build_tree_at(&w.ctx, v)
		}
		if err := berr; err != nil {
			fail_case_err(result_name(&build_name), "build", err)
			return build_res, end_res, false
		}
		t1 := time.tick_now()
		committed, ferr := ui.frame_end(&w.ctx)
		t2 := time.tick_now()
		if !committed || ferr != nil {
			fail_case(result_name(&build_name), "frame_end did not commit")
			return build_res, end_res, false
		}
		area := damage_area(&w.ctx)
		if f == 0 && area <= 0 {
			fail_case(result_name(&build_name), "prime frame painted nothing")
			return build_res, end_res, false
		}
		if f > WARMUP_FRAMES {
			i := f - WARMUP_FRAMES - 1
			samples_build[i] = time.duration_microseconds(time.tick_diff(t0, t1))
			samples_end[i] = time.duration_microseconds(time.tick_diff(t1, t2))
			painted[i] = area
			if area != 0 {
				fail_case(result_name(&build_name), "unchanged frame painted unexpectedly")
				return build_res, end_res, false
			}
		}
		if err := ack_frame(&w.ctx); err != nil {
			fail_case_err(result_name(&build_name), "ack", err)
			return build_res, end_res, false
		}
		free_all(context.temp_allocator)
	}
	if !build_checksum_ok(w.pixels) {
		fail_case(result_name(&build_name), "surface is blank")
		return build_res, end_res, false
	}
	build_res.median_us, build_res.min_us, build_res.p99_us = finalize_timing(samples_build)
	end_res.median_us, end_res.min_us, end_res.p99_us = finalize_timing(samples_end)
	build_res.painted_px = median_i64(painted)
	end_res.painted_px = build_res.painted_px
	build_res.checksum = checksum_pixels(w.pixels)
	end_res.checksum = build_res.checksum
	return build_res, end_res, true
}

@(require_results)
run_build_cases :: proc(fx: ^Fixtures, frame_override: int, filter: string, results: ^[dynamic]Result) -> bool {
	for form in Build_Form {
		for v in BUILD_VARIANTS {
			build_name := result_make("%s/%s", BUILD_GROUPS[form], v.slug)
			end_name := result_make("%s/%s/frame_end", BUILD_GROUPS[form], v.slug)
			need_build := filter == "" || contains_text(result_name(&build_name), filter)
			need_end := filter == "" || contains_text(result_name(&end_name), filter)
			if !need_build && !need_end {
				continue
			}
			br, er, ok := run_build_variant(fx, v, form, frame_override)
			if !ok {
				return false
			}
			if need_build {
				append(results, br)
			}
			if need_end {
				append(results, er)
			}
		}
	}
	return true
}
