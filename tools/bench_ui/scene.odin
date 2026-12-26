// Group scene: real-font UI frames, timing and the separate allocation pass.
package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:time"
import "onaz:gfx/text"
import text_bridge "onaz:ui/text_bridge"
import ui "onaz:ui"

Point :: struct {
	x, y: i32,
}

Scene_Def :: struct {
	slug:        string,
	setup:       proc(s: ^Ui_Scene) -> ui.Error,
	prepare:     proc(s: ^Ui_Scene, frame: int) -> ui.Error,
	build:       proc(s: ^Ui_Scene) -> ui.Error,
	after_frame: proc(s: ^Ui_Scene, frame: int) -> ui.Error,
	cleanup:     proc(s: ^Ui_Scene),
}

Ui_Scene :: struct {
	def:          ^Scene_Def,
	fx:           ^Fixtures,
	bridge:       ^text_bridge.Bridge,
	alloc:        runtime.Allocator,
	w, h:         i32,
	world:        World,
	hover_center: [2]Point,
	hover_ready:  bool,
	ta_buf:       [512]u8,
	ta:           strings.Builder, // over ta_buf
	name_buf:     [64]u8,
	name_text:    strings.Builder,
	find_buf:     [64]u8,
	find_text:    strings.Builder,
	combo_buf:    [64]u8,
	combo_text:   strings.Builder,
	typing_char:  [1]u8,
}

Screen_Size :: struct {
	w, h: i32,
	tag:  string,
}

SCREEN_SIZES := [?]Screen_Size{
	{w = 1920, h = 1080, tag = "1080p"},
	{w = 3840, h = 2160, tag = "2160p"},
}

Scene_Run :: struct {
	def:      ^Scene_Def,
	w, h:     i32,
	tag:      string,
	name_buf: [96]u8,
	name_len: int,
}

Scene_Alloc :: struct {
	allocs: i64,
	bytes:  i64,
}

SCENE_DEFS := [?]Scene_Def{
	{slug = "list_scroll", setup = scene_setup_world, prepare = scene_prepare_scroll, build = scene_build_list, after_frame = scene_after_none, cleanup = scene_cleanup_world},
	{slug = "scroll_labels", setup = scene_setup_world, prepare = scene_prepare_scroll, build = scene_build_labels, after_frame = scene_after_none, cleanup = scene_cleanup_world},
	{slug = "scroll_buttons", setup = scene_setup_world, prepare = scene_prepare_scroll, build = scene_build_buttons, after_frame = scene_after_none, cleanup = scene_cleanup_world},
	{slug = "form_repaint", setup = scene_setup_world, prepare = scene_prepare_form, build = scene_build_form, after_frame = scene_after_none, cleanup = scene_cleanup_world},
	{slug = "hover_buttons", setup = scene_setup_world, prepare = scene_prepare_hover, build = scene_build_hover, after_frame = scene_after_hover, cleanup = scene_cleanup_world},
	{slug = "type_text_area", setup = scene_setup_world, prepare = scene_prepare_typing, build = scene_build_typing, after_frame = scene_after_typing, cleanup = scene_cleanup_world},
	{slug = "popup_over_list", setup = scene_setup_world, prepare = scene_prepare_scroll, build = scene_build_popup, after_frame = scene_after_none, cleanup = scene_cleanup_world},
}

@(require_results)
scene_run_name :: proc(r: ^Scene_Run) -> string {
	return string(r.name_buf[:r.name_len])
}


@(require_results)
scene_make_runs :: proc(alloc: runtime.Allocator) -> []Scene_Run {
	runs := make([]Scene_Run, len(SCENE_DEFS) * len(SCREEN_SIZES), alloc)
	k := 0
	for i in 0 ..< len(SCENE_DEFS) {
		for sz in SCREEN_SIZES {
			r := &runs[k]
			r.def = &SCENE_DEFS[i]
			r.w = sz.w
			r.h = sz.h
			r.tag = sz.tag
			s := fmt.bprintf(r.name_buf[:], "scene/%s/%s", r.def.slug, r.tag)
			r.name_len = min(len(s), len(r.name_buf))
			k += 1
		}
	}
	return runs
}

// scene_step_frame runs one prepared frame and returns its timed span.
@(require_results)
scene_step_frame :: proc(s: ^Ui_Scene, frame: int, name: string) -> (elapsed_us: f64, area: i64, ok: bool) {
	if s.world.anims != nil {
		_ = ui.context_tick(&s.world.ctx, fixed_ms(frame))
	}
	if err := s.def.prepare(s, frame); err != nil {
		fail_case_err(name, "prepare", err)
		return 0, 0, false
	}
	t0 := time.tick_now()
	if err := ui.frame_begin(&s.world.ctx, s.world.surface, s.world.w, s.world.h, 1000); err != nil {
		fail_case_err(name, "frame_begin", err)
		return 0, 0, false
	}
	if err := s.def.build(s); err != nil {
		fail_case_err(name, "build", err)
		return 0, 0, false
	}
	committed, ferr := ui.frame_end(&s.world.ctx)
	elapsed_us = time.duration_microseconds(time.tick_since(t0))
	if !committed || ferr != nil {
		if ferr != nil {
			fail_case_err(name, "frame_end did not commit", ferr)
		} else {
			fail_case(name, "frame_end did not commit")
		}
		return 0, 0, false
	}
	area = damage_area(&s.world.ctx)
	if err := ack_frame(&s.world.ctx); err != nil {
		fail_case_err(name, "ack", err)
		return 0, 0, false
	}
	if err := s.def.after_frame(s, frame); err != nil {
		fail_case_err(name, "after frame", err)
		return 0, 0, false
	}
	free_all(context.temp_allocator)
	return elapsed_us, area, true
}

@(require_results)
run_scene_timing :: proc(run: ^Scene_Run, fx: ^Fixtures, bridge: ^text_bridge.Bridge, frame_override: int) -> (Result, bool) {
	name := scene_run_name(run)
	res := result_make("%s", name)
	frames := frames_for_case(name, frame_override)
	s: Ui_Scene
	s.def = run.def
	s.fx = fx
	s.bridge = bridge
	s.alloc = context.allocator
	s.w = run.w
	s.h = run.h
	if err := run.def.setup(&s); err != nil {
		fail_case_err(name, "setup", err)
		return res, false
	}
	defer run.def.cleanup(&s)
	samples := make([]f64, frames, context.allocator)
	defer delete(samples)
	painted := make([]i64, frames, context.allocator)
	defer delete(painted)
	total := 1 + WARMUP_FRAMES + frames
	for f in 0 ..< total {
		elapsed, area, ok := scene_step_frame(&s, f, name)
		if !ok {
			return res, false
		}
		if area <= 0 && (f == 0 || f > WARMUP_FRAMES) {
			fail_case(name, "painted nothing on a scene frame")
			return res, false
		}
		if f > WARMUP_FRAMES {
			i := f - WARMUP_FRAMES - 1
			samples[i] = elapsed
			painted[i] = area
		}
	}
	if !surface_nonzero(s.world.pixels) {
		fail_case(name, "surface is blank")
		return res, false
	}
	res.median_us, res.min_us, res.p99_us = finalize_timing(samples)
	res.painted_px = median_i64(painted)
	res.checksum = checksum_pixels(s.world.pixels)
	return res, true
}

// scene_alloc_pass counts steady-frame heap allocations in a fresh tracked pass.
@(require_results)
scene_alloc_pass :: proc(runs: []Scene_Run, fx: ^Fixtures, filter: string) -> ([]Scene_Alloc, bool) {
	out := make([]Scene_Alloc, len(runs), context.allocator)
	base := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	context.allocator = tracked
	bridge: text_bridge.Bridge
	load_err: text.Error = text_bridge.load(&bridge, tracked)
	ok := load_err == nil
	if ok {
		for i in 0 ..< len(runs) {
			run := &runs[i]
			scene_name := scene_run_name(run)
			if !contains_text(scene_name, filter) {
				continue
			}
			s: Ui_Scene
			s.def = run.def
			s.fx = fx
			s.bridge = &bridge
			s.alloc = tracked
			s.w = run.w
			s.h = run.h
			if err := run.def.setup(&s); err != nil {
				fail_case_err(scene_name, "alloc setup", err)
				ok = false
				break
			}
			total := 1 + WARMUP_FRAMES + ALLOC_FRAMES
			a0, b0: i64
			failed := false
			for f in 0 ..< total {
				if f == WARMUP_FRAMES + 1 {
					a0 = track.total_allocation_count
					b0 = track.total_memory_allocated
				}
				_, area, step_ok := scene_step_frame(&s, f, scene_name)
				if !step_ok {
					failed = true
					break
				}
				if area <= 0 && (f == 0 || f > WARMUP_FRAMES) {
					fail_case(scene_name, "painted nothing in alloc pass")
					failed = true
					break
				}
			}
			run.def.cleanup(&s)
			if failed {
				ok = false
				break
			}
			a1 := track.total_allocation_count
			b1 := track.total_memory_allocated
			out[i] = Scene_Alloc{
				allocs = (a1 - a0) / ALLOC_FRAMES,
				bytes  = (b1 - b0) / ALLOC_FRAMES,
			}
		}
	}
	text_bridge.unload(&bridge)
	context.allocator = base
	if !ok {
		if load_err != nil {
			fmt.eprintfln("bench_ui: font load failed: %v", load_err)
		}
		delete(out, base)
		return nil, false
	}
	return out, true
}

@(require_results)
run_scene_timing_pass :: proc(runs: []Scene_Run, fx: ^Fixtures, bridge: ^text_bridge.Bridge, frame_override: int, filter: string) -> ([dynamic]Result, bool) {
	out: [dynamic]Result
	for i in 0 ..< len(runs) {
		run := &runs[i]
		name := scene_run_name(run)
		if !contains_text(name, filter) {
			continue
		}
		res, ok := run_scene_timing(run, fx, bridge, frame_override)
		if !ok {
			delete(out)
			return nil, false
		}
		append(&out, res)
	}
	return out, true
}
