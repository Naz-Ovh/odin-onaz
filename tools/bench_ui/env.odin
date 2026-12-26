// Benchmark environment setup and case-group execution helpers.
package main

import "core:fmt"
import text_bridge "onaz:ui/text_bridge"

Bench_Env :: struct {
	fx:            Fixtures,
	scene_runs:    []Scene_Run,
	bridge:        text_bridge.Bridge,
	bridge_loaded: bool,
}

free_scene_allocs :: proc(allocs: []Scene_Alloc) {
	if allocs != nil {
		delete(allocs)
	}
}

@(require_results)
needs_main_bridge :: proc(scene_runs: []Scene_Run, filter: string) -> bool {
	if text_filter_matches(filter) {
		return true
	}
	for i in 0 ..< len(scene_runs) {
		if contains_text(scene_run_name(&scene_runs[i]), filter) {
			return true
		}
	}
	for def in FILL_DEFS {
		if def.kind != .Text_Lines {
			continue
		}
		for sz in SCREEN_SIZES {
			probe := result_make("fill/%s/%s", def.slug, sz.tag)
			if contains_text(result_name(&probe), filter) {
				return true
			}
		}
	}
	return false
}

@(require_results)
needs_alloc_pass :: proc(scene_runs: []Scene_Run, filter: string) -> bool {
	if filter == "" {
		return true
	}
	for i in 0 ..< len(scene_runs) {
		if contains_text(scene_run_name(&scene_runs[i]), filter) {
			return true
		}
	}
	return false
}

@(require_results)
bench_env_init :: proc(env: ^Bench_Env, filter: string) -> bool {
	env^ = {}
	if !fixtures_init(&env.fx, context.allocator) {
		fmt.eprintln("bench_ui: fixture allocation failed")
		return false
	}
	env.scene_runs = scene_make_runs(context.allocator)
	if needs_main_bridge(env.scene_runs, filter) {
		if err := text_bridge.load(&env.bridge); err != nil {
			fmt.eprintfln("bench_ui: font load failed: %v", err)
			bench_env_destroy(env)
			return false
		}
		env.bridge_loaded = true
	}
	return true
}

bench_env_destroy :: proc(env: ^Bench_Env) {
	if env.bridge_loaded {
		text_bridge.unload(&env.bridge)
		env.bridge_loaded = false
	}
	if env.scene_runs != nil {
		delete(env.scene_runs)
	}
	fixtures_destroy(&env.fx, context.allocator)
	env^ = {}
}

@(require_results)
run_scene_group :: proc(env: ^Bench_Env, opts: Options, results: ^[dynamic]Result) -> bool {
	scene_results, ok := run_scene_timing_pass(env.scene_runs, &env.fx, &env.bridge, opts.frames, opts.filter)
	if !ok {
		return false
	}
	allocs: []Scene_Alloc
	if needs_alloc_pass(env.scene_runs, opts.filter) {
		allocs, ok = scene_alloc_pass(env.scene_runs, &env.fx, opts.filter)
		if !ok {
			delete(scene_results)
			return false
		}
	}
	for i in 0 ..< len(scene_results) {
		name := result_name(&scene_results[i])
		for j in 0 ..< len(env.scene_runs) {
			if scene_run_name(&env.scene_runs[j]) == name {
				if allocs != nil {
					scene_results[i].allocs = allocs[j].allocs
					scene_results[i].bytes = allocs[j].bytes
				}
				break
			}
		}
		append(results, scene_results[i])
	}
	free_scene_allocs(allocs)
	delete(scene_results)
	return true
}

@(require_results)
execute_cases :: proc(env: ^Bench_Env, opts: Options, results: ^[dynamic]Result) -> bool {
	if !run_scene_group(env, opts, results) {
		return false
	}
	if !run_build_cases(&env.fx, opts.frames, opts.filter, results) {
		return false
	}
	if !run_fill_cases(&env.fx, &env.bridge, opts.frames, opts.filter, results) {
		return false
	}
	if !run_text_cases(text_bridge.iface(&env.bridge), opts.frames, opts.filter, results) {
		return false
	}
	if !run_input_cases(&env.fx, opts.frames, opts.filter, results) {
		return false
	}
	if !run_display_list_cases(opts.frames, opts.filter, results) {
		return false
	}
	run_memory_cases(opts.filter, results)
	return true
}

@(require_results)
reorder_results :: proc(results: []Result) -> [dynamic]Result {
	ordered: [dynamic]Result
	prefixes := [8]string{"build/", "build_at/", "scene/", "fill/", "text/", "input/", "display_list/", "memory/"}
	for prefix in prefixes {
		for i in 0 ..< len(results) {
			r := &results[i]
			if contains_text(result_name(r), prefix) {
				append(&ordered, r^)
			}
		}
	}
	return ordered
}
