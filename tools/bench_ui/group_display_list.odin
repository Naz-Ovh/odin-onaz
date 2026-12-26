// Group display_list: record, compare and paint at 1,000 and 10,000
// fill_rect commands for unchanged, one changed, one inserted at the
// start, and all-changed frames.
package main

import "core:time"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

DL_W :: 1920
DL_H :: 1080
DL_COLS :: 158
DL_CELL_W :: 12
DL_CELL_H :: 16

DL_Count :: struct {
	count: int,
}

DL_COUNTS := [?]DL_Count{
	{count = 1000},
	{count = 10000},
}

DL_Scenario :: enum {
	Nothing_Changed,
	One_Changed,
	One_Inserted_Start,
	All_Changed,
}

DL_SCENARIOS := [?]DL_Scenario{
	.Nothing_Changed,
	.One_Changed,
	.One_Inserted_Start,
	.All_Changed,
}

DL_Op :: enum {
	Record,
	Compare,
	Paint,
}

DL_OPS := [?]DL_Op{.Record, .Compare, .Paint}

@(require_results)
dl_scenario_slug :: proc(s: DL_Scenario) -> string {
	switch s {
	case .Nothing_Changed:
		return "nothing_changed"
	case .One_Changed:
		return "one_changed"
	case .One_Inserted_Start:
		return "one_inserted_start"
	case .All_Changed:
		return "all_changed"
	}
	return ""
}

@(require_results)
dl_op_slug :: proc(o: DL_Op) -> string {
	switch o {
	case .Record:
		return "record"
	case .Compare:
		return "compare"
	case .Paint:
		return "paint"
	}
	return ""
}

@(require_results)
dl_base_color :: proc(i: int) -> canvas.Color {
	return canvas.rgba(
		u8(20 + (i * 7) % 180),
		u8(40 + (i * 13) % 200),
		u8(60 + (i * 17) % 190),
		255,
	)
}

@(require_results)
dl_changed_color :: proc(i: int) -> canvas.Color {
	return canvas.rgba(
		u8(20 + (i * 7 + 61) % 180),
		u8(40 + (i * 13 + 97) % 200),
		u8(60 + (i * 17 + 53) % 190),
		255,
	)
}

@(require_results)
dl_cell_rect :: proc(i: int) -> canvas.Rect {
	return {
		12 + i32(i % DL_COLS) * DL_CELL_W,
		i32(i / DL_COLS) * DL_CELL_H,
		10,
		12,
	}
}

@(private)
DL_Env :: struct {
	l:            dl.List,
	c:            canvas.Canvas,
	pixels:       []u32,
	damage:       canvas.Damage,
	store:        [256]canvas.Rect,
	count:        int,
	rects:        []canvas.Rect,
	base_colors:  []canvas.Color,
	alt_colors:   []canvas.Color,
	insert_rect:  canvas.Rect,
	insert_color: canvas.Color,
}

@(private)
dl_env_init :: proc(env: ^DL_Env, count: int) -> bool {
	env^ = {}
	env.count = count
	env.pixels = make([]u32, DL_W * DL_H, context.allocator)
	env.rects = make([]canvas.Rect, count, context.allocator)
	env.base_colors = make([]canvas.Color, count, context.allocator)
	env.alt_colors = make([]canvas.Color, count, context.allocator)
	if env.pixels == nil || env.rects == nil || env.base_colors == nil || env.alt_colors == nil {
		dl_env_destroy(env)
		return false
	}
	for i in 0 ..< count {
		env.rects[i] = dl_cell_rect(i)
		env.base_colors[i] = dl_base_color(i)
		env.alt_colors[i] = dl_changed_color(i)
	}
	env.insert_rect = {0, 0, 10, 12}
	env.insert_color = dl_changed_color(count)
	env.c = canvas.canvas_make(env.pixels, DL_W, DL_H, DL_W)
	dl.init(&env.l)
	if err := canvas.damage_init(&env.damage, env.store[:], DL_W, DL_H); err != .None {
		dl_env_destroy(env)
		return false
	}
	return true
}

@(private)
dl_env_destroy :: proc(env: ^DL_Env) {
	dl.destroy(&env.l)
	if env.pixels != nil { delete(env.pixels) }
	if env.rects != nil { delete(env.rects) }
	if env.base_colors != nil { delete(env.base_colors) }
	if env.alt_colors != nil { delete(env.alt_colors) }
	env^ = {}
}

@(private)
dl_record_scene :: proc(
	l: ^dl.List,
	env: ^DL_Env,
	scenario: DL_Scenario,
	current: bool,
) {
	dl.begin(l, DL_W, DL_H)
	if !current || scenario == .Nothing_Changed {
		for i in 0 ..< env.count {
			dl.fill_rect(l, env.rects[i], env.base_colors[i])
		}
		return
	}
	switch scenario {
	case .Nothing_Changed:
	case .One_Changed:
		mid := env.count / 2
		for i in 0 ..< mid {
			dl.fill_rect(l, env.rects[i], env.base_colors[i])
		}
		dl.fill_rect(l, env.rects[mid], env.alt_colors[mid])
		for i in mid + 1 ..< env.count {
			dl.fill_rect(l, env.rects[i], env.base_colors[i])
		}
	case .One_Inserted_Start:
		dl.fill_rect(l, env.insert_rect, env.insert_color)
		for i in 0 ..< env.count {
			dl.fill_rect(l, env.rects[i], env.base_colors[i])
		}
	case .All_Changed:
		for i in 0 ..< env.count {
			dl.fill_rect(l, env.rects[i], env.alt_colors[i])
		}
	}
}

@(private)
dl_prepare_compare_state :: proc(env: ^DL_Env, scenario: DL_Scenario) -> bool {
	dl_record_scene(&env.l, env, .Nothing_Changed, false)
	_ = canvas.damage_reset(&env.damage)
	if err := dl.changed(&env.l, &env.damage); err != .None {
		return false
	}
	full := [1]canvas.Rect{{0, 0, DL_W, DL_H}}
	if err := dl.paint(&env.l, &env.c, full[:]); err != .None {
		return false
	}
	dl.commit(&env.l)
	_ = canvas.damage_reset(&env.damage)
	dl_record_scene(&env.l, env, scenario, true)
	return true
}

@(private)
dl_run_record :: proc(
	env: ^DL_Env,
	scenario: DL_Scenario,
	samples: []f64,
	areas: []i64,
) {
	frames := len(samples)
	total := WARMUP_FRAMES + frames
	dl_record_scene(&env.l, env, scenario, true)
	canvas.fill_rect(&env.c, {0, 0, 8, 8}, canvas.rgba(1, 2, 3, 255))
	for f in 0 ..< total {
		t0 := time.tick_now()
		dl_record_scene(&env.l, env, scenario, true)
		elapsed := time.duration_microseconds(time.tick_since(t0))
		if f >= WARMUP_FRAMES {
			samples[f - WARMUP_FRAMES] = elapsed
			areas[f - WARMUP_FRAMES] = i64(len(env.l.current.offsets))
		}
	}
}

@(private)
dl_run_compare :: proc(
	env: ^DL_Env,
	scenario: DL_Scenario,
	samples: []f64,
	areas: []i64,
) -> bool {
	frames := len(samples)
	total := WARMUP_FRAMES + frames
	if !dl_prepare_compare_state(env, scenario) {
		return false
	}
	for f in 0 ..< total {
		_ = canvas.damage_reset(&env.damage)
		t0 := time.tick_now()
		err := dl.changed(&env.l, &env.damage)
		elapsed := time.duration_microseconds(time.tick_since(t0))
		if err != .None {
			return false
		}
		if f >= WARMUP_FRAMES {
			area: i64
			for r in canvas.damage_rects(&env.damage) {
				area += i64(r.w) * i64(r.h)
			}
			samples[f - WARMUP_FRAMES] = elapsed
			areas[f - WARMUP_FRAMES] = area
		}
	}
	for &p in env.pixels {
		p = 0
	}
	_ = canvas.damage_reset(&env.damage)
	_ = dl.changed(&env.l, &env.damage)
	full := [1]canvas.Rect{{0, 0, DL_W, DL_H}}
	_ = dl.paint(&env.l, &env.c, full[:])
	return true
}

@(private)
dl_run_paint :: proc(
	env: ^DL_Env,
	scenario: DL_Scenario,
	samples: []f64,
	areas: []i64,
) -> bool {
	frames := len(samples)
	total := WARMUP_FRAMES + frames
	if !dl_prepare_compare_state(env, scenario) {
		return false
	}
	if err := dl.changed(&env.l, &env.damage); err != .None {
		return false
	}
	rects := canvas.damage_rects(&env.damage)
	area: i64
	for r in rects {
		area += i64(r.w) * i64(r.h)
	}
	for f in 0 ..< total {
		t0 := time.tick_now()
		err := dl.paint(&env.l, &env.c, rects)
		elapsed := time.duration_microseconds(time.tick_since(t0))
		if err != .None {
			return false
		}
		if f >= WARMUP_FRAMES {
			samples[f - WARMUP_FRAMES] = elapsed
			areas[f - WARMUP_FRAMES] = area
		}
	}
	return true
}

@(require_results)
run_display_list_case :: proc(
	op: DL_Op,
	count: int,
	scenario: DL_Scenario,
	frame_override: int,
) -> (Result, bool) {
	res := result_make("display_list/%s/%d/%s", dl_op_slug(op), count, dl_scenario_slug(scenario))
	name := result_name(&res)
	frames := frames_for_case(name, frame_override)
	env: DL_Env
	if !dl_env_init(&env, count) {
		fail_case(name, "env init failed")
		return res, false
	}
	defer dl_env_destroy(&env)
	samples := make([]f64, frames, context.allocator)
	defer delete(samples)
	areas := make([]i64, frames, context.allocator)
	defer delete(areas)
	ok := true
	switch op {
	case .Record:
		dl_run_record(&env, scenario, samples, areas)
		res.checksum = checksum_pixels(env.pixels)
	case .Compare:
		ok = dl_run_compare(&env, scenario, samples, areas)
		if ok {
			res.checksum = checksum_pixels(env.pixels)
		}
	case .Paint:
		ok = dl_run_paint(&env, scenario, samples, areas)
		if ok {
			res.checksum = checksum_pixels(env.pixels)
		}
	}
	if !ok {
		fail_case(name, "case failed")
		return res, false
	}
	res.median_us, res.min_us, res.p99_us = finalize_timing(samples)
	res.painted_px = median_i64(areas)
	return res, true
}

@(require_results)
run_display_list_cases :: proc(
	frame_override: int,
	filter: string,
	results: ^[dynamic]Result,
) -> bool {
	for c in DL_COUNTS {
		for s in DL_SCENARIOS {
			for o in DL_OPS {
				probe := result_make(
					"display_list/%s/%d/%s", dl_op_slug(o), c.count, dl_scenario_slug(s))
				if !contains_text(result_name(&probe), filter) {
					continue
				}
				res, ok := run_display_list_case(o, c.count, s, frame_override)
				if !ok {
					return false
				}
				append(results, res)
			}
		}
	}
	return true
}
