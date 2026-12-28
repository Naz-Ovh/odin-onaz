// Compiles and optionally runs the AI guide examples with the project vet flags.
package main

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import tool_format "core:odin/tool-format"
import "core:path/filepath"
import "core:strings"
import vmem "core:mem/virtual"
import docs_ir "../docs_ir"

@(private)
DOC_EXAMPLE_WRAPPER :: `package main

import "core:fmt"
import "core:mem"
import "core:os"

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	example_main()
	if len(track.allocation_map) > 0 {
		fmt.eprintfln("leaked %d allocations", len(track.allocation_map))
		for _, entry in track.allocation_map {
			fmt.eprintfln("  %v bytes at %v", entry.size, entry.location)
		}
		os.exit(1)
	}
}
`

@(private)
append_example_flags :: proc(cmd: ^[dynamic]string) {
	append(cmd, "-vet", "-vet-style", "-vet-semicolon", "-vet-tabs", "-vet-using-param")
	append(cmd, "-vet-nil-deref", "-vet-uninitialized", "-vet-atomic-access", "-disallow-do", "-warnings-as-errors")
}

@(private)
run_example_process :: proc(cmd: []string, allocator: runtime.Allocator) -> (message: string, ok: bool) {
	state, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = cmd}, allocator)
	defer {
		delete(stdout, allocator)
		delete(stderr, allocator)
	}
	if perr != nil {
		return fmt.aprintf("cannot run %s: %v", cmd[0], perr, allocator = allocator), false
	}
	if !state.exited || !state.success || state.exit_code != 0 {
		return fmt.aprintf("%s exited %d\n%s%s", cmd[0], state.exit_code, string(stdout), string(stderr), allocator = allocator), false
	}
	return "", true
}

@(private)
rename_example_main :: proc(source: string, allocator: runtime.Allocator) -> (string, bool) {
	marker := "main :: proc"
	index := strings.index(source, marker)
	if index < 0 {
		return "", false
	}
	b: strings.Builder
	strings.builder_init(&b, allocator)
	strings.write_string(&b, source[:index])
	strings.write_string(&b, "example_main :: proc")
	strings.write_string(&b, source[index + len(marker):])
	return strings.to_string(b), true
}

@(private)
write_example_file :: proc(dir, name, content: string, allocator: runtime.Allocator) -> bool {
	path, jerr := filepath.join({dir, name}, allocator)
	if jerr != nil {
		return false
	}
	defer delete(path, allocator)
	return os.write_entire_file(path, content) == nil
}

@(private)
write_wasm_test_overlay :: proc(dir: string, allocator: runtime.Allocator) -> (path: string, ok: bool) {
	lib_path, aerr := os.get_absolute_path("lib", allocator)
	if aerr != nil {
		return "", false
	}
	defer delete(lib_path, allocator)
	replace := make(map[string]string, allocator)
	defer {
		for key in replace {
			delete(key, allocator)
		}
		delete(replace)
	}
	walker := os.walker_create(lib_path)
	defer os.walker_destroy(&walker)
	for info in os.walker_walk(&walker) {
		if _, walk_err := os.walker_error(&walker); walk_err != nil {
			return "", false
		}
		if info.type != .Regular || !strings.has_suffix(info.name, "_test.odin") {
			continue
		}
		key, kerr := strings.clone(info.fullpath, allocator)
		if kerr != nil {
			return "", false
		}
		replace[key] = ""
	}
	overlay := tool_format.Overlay{replace = replace}
	data, merr := tool_format.marshal_overlay(overlay, allocator)
	if merr != nil {
		return "", false
	}
	defer delete(data, allocator)
	overlay_path, jerr := filepath.join({dir, "overlay.json"}, allocator)
	if jerr != nil {
		return "", false
	}
	if werr := os.write_entire_file(overlay_path, data); werr != nil {
		delete(overlay_path, allocator)
		return "", false
	}
	return overlay_path, true
}

@(private)
check_ai_example_compile :: proc(source, target: string, allocator: runtime.Allocator) -> (message: string, ok: bool) {
	temp_dir, derr := os.make_directory_temp("", "onaz-ai-example-*", allocator)
	if derr != nil {
		return fmt.aprintf("cannot create temp directory: %v", derr, allocator = allocator), false
	}
	defer {
		_ = os.remove_all(temp_dir)
		delete(temp_dir, allocator)
	}
	if !write_example_file(temp_dir, "main.odin", source, allocator) {
		return fmt.aprintf("cannot write example", allocator = allocator), false
	}
	cmd: [dynamic]string
	cmd.allocator = allocator
	defer delete(cmd)
	target_flag, overlay_path, overlay_flag: string
	defer {
		if len(target_flag) > 0 {
			delete(target_flag, allocator)
		}
		if len(overlay_path) > 0 {
			delete(overlay_path, allocator)
		}
		if len(overlay_flag) > 0 {
			delete(overlay_flag, allocator)
		}
	}
	append(&cmd, "odin", "check", temp_dir, "-collection:onaz=lib")
	if len(target) > 0 {
		target_flag = fmt.aprintf("-target:%s", target, allocator = allocator)
		append(&cmd, target_flag)
		if target == "js_wasm32" {
			overlay_ok: bool
			overlay_path, overlay_ok = write_wasm_test_overlay(temp_dir, allocator)
			if !overlay_ok {
				return fmt.aprintf("cannot write test overlay", allocator = allocator), false
			}
			overlay_flag = fmt.aprintf("-overlay:%s", overlay_path, allocator = allocator)
			append(&cmd, overlay_flag)
		}
	}
	append_example_flags(&cmd)
	return run_example_process(cmd[:], allocator)
}

@(private)
example_work_dir :: proc(source: string, allocator: runtime.Allocator) -> string {
	return fmt.aprintf("build/.tmp/docs_examples/%x", hash.fnv64a(transmute([]u8)source), allocator = allocator)
}

@(private)
run_ai_example :: proc(source: string, allocator: runtime.Allocator) -> (message: string, ok: bool) {
	transformed, transformed_ok := rename_example_main(source, allocator)
	if !transformed_ok {
		return fmt.aprintf("example has no main proc to run", allocator = allocator), false
	}
	defer delete(transformed, allocator)
	// A stable folder keeps the Odin build cache hitting across runs.
	work_dir := example_work_dir(transformed, allocator)
	defer delete(work_dir, allocator)
	if err := os.make_directory_all(work_dir); err != nil && err != .Exist {
		return fmt.aprintf("cannot create example directory: %v", err, allocator = allocator), false
	}
	if !write_example_file(work_dir, "example.odin", transformed, allocator) {
		return fmt.aprintf("cannot write example", allocator = allocator), false
	}
	if !write_example_file(work_dir, "wrapper.odin", DOC_EXAMPLE_WRAPPER, allocator) {
		return fmt.aprintf("cannot write wrapper", allocator = allocator), false
	}
	// -out must stay in the repository root so .odin-cache lands there.
	temp_suffix := ".exe" when ODIN_OS == .Windows else ".bin"
	prefix := "" when ODIN_OS == .Windows else "./"
	temp_out := fmt.aprintf("%s.onaz-docs-example-%d%s", prefix, os.get_pid(), temp_suffix, allocator = allocator)
	defer {
		_ = os.remove(temp_out)
		delete(temp_out, allocator)
	}
	build_cmd: [dynamic]string
	build_cmd.allocator = allocator
	defer delete(build_cmd)
	append(&build_cmd, "odin", "build", work_dir, "-collection:onaz=lib", "-internal-cached")
	append_example_flags(&build_cmd)
	out_flag := fmt.aprintf("-out:%s", temp_out, allocator = allocator)
	defer delete(out_flag, allocator)
	append(&build_cmd, out_flag)
	build_message, built := run_example_process(build_cmd[:], allocator)
	if !built {
		return build_message, false
	}
	if len(build_message) > 0 {
		delete(build_message, allocator)
	}
	run_cmd := []string{temp_out}
	return run_example_process(run_cmd, allocator)
}

// write_failure writes one failure label and message to the report.
@(private)
write_failure :: proc(b: ^strings.Builder, label: string, message: string) {
	fmt.sbprintf(b, "%s: %s", label, message)
	if len(message) == 0 || message[len(message) - 1] != '\n' {
		strings.write_byte(b, '\n')
	}
}

// check_ai_examples checks ai.example programs and every odin block of every page.
@(require_results)
check_ai_examples :: proc(cat: ^docs_ir.Catalog, allocator := context.allocator) -> (report: string, ok: bool) {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		return strings.to_string(b), true
	}
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		fmt.sbprintf(&b, "cannot init arena\n")
		return strings.to_string(b), false
	}
	defer vmem.arena_destroy(&arena)
	work := vmem.arena_allocator(&arena)
	checked := 0
	ran := 0
	compile_only := 0
	failed := 0
	ai_jobs: [dynamic]Check_Job
	ai_jobs.allocator = work
	for group in cat.package_groups {
		for pkg in group.packages {
			ai, has_ai := pkg.ai.?
			if !has_ai {
				continue
			}
			checked += 1
			runs := false
			if value, has_runs := ai.example_runs.?; has_runs {
				runs = value
			}
			if runs {
				ran += 1
				message, passed := run_ai_example(ai.example, allocator)
				if !passed {
					failed += 1
					write_failure(&b, pkg.import_path, message)
				}
				if len(message) > 0 {
					delete(message, allocator)
				}
				continue
			}
			compile_only += 1
			if len(pkg.platforms) == 1 && pkg.platforms[0] == "js_wasm32" {
				message, passed := check_ai_example_compile(ai.example, "js_wasm32", allocator)
				if !passed {
					failed += 1
					write_failure(&b, pkg.import_path, message)
				}
				if len(message) > 0 {
					delete(message, allocator)
				}
				continue
			}
			label := strings.clone(pkg.import_path, work)
			append(&ai_jobs, Check_Job{label = label, source = ai.example})
		}
	}
	ai_flags: [dynamic]string
	ai_flags.allocator = work
	append_example_flags(&ai_flags)
	for failure in run_batch_checks(ai_jobs[:], ai_flags[:], work) {
		failed += 1
		write_failure(&b, failure.label, failure.message)
	}
	page_jobs, counts := collect_page_jobs(cat, work)
	checked += len(page_jobs)
	compile_only += len(page_jobs)
	page_flags := [2]string{"-disallow-do", "-warnings-as-errors"}
	for failure in run_batch_checks(page_jobs, page_flags[:], work) {
		failed += 1
		write_failure(&b, failure.label, failure.message)
	}
	if failed > 0 {
		fmt.sbprintf(
			&b,
			"%d of %d examples failed (%d run, %d compile-only; pages: %d complete, %d fragments, %d statements, %d do-right, %d skipped)\n",
			failed, checked, ran, compile_only, counts.complete, counts.fragments, counts.statements, counts.do_right, counts.skipped,
		)
		return strings.to_string(b), false
	}
	fmt.sbprintf(
		&b,
		"ok: %d examples checked (%d run, %d compile-only; pages: %d complete, %d fragments, %d statements, %d do-right, %d skipped)\n",
		checked, ran, compile_only, counts.complete, counts.fragments, counts.statements, counts.do_right, counts.skipped,
	)
	return strings.to_string(b), true
}
