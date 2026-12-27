// Compiles and optionally runs the AI guide examples with the project vet flags.
package main

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import tool_format "core:odin/tool-format"
import "core:path/filepath"
import "core:strings"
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

@(private)
Extra_Example :: struct {
	label:  string,
	source: string,
}

@(private)
add_extra_example :: proc(out: ^[dynamic]Extra_Example, label, source: string) {
	if len(strings.trim_space(source)) == 0 {
		return
	}
	append(out, Extra_Example{label = label, source = source})
}

@(private)
collect_block_extras :: proc(
	out: ^[dynamic]Extra_Example,
	blocks: []docs_ir.Block,
	is_recipe: bool,
	page_key: string,
	allocator: runtime.Allocator,
	depth: int,
) {
	if depth > 64 {
		return
	}
	for block in blocks {
		switch value in block {
		case docs_ir.Code_Block:
			if is_recipe && (len(value.lang) == 0 || value.lang == "odin") {
				label := fmt.aprintf("recipe:%s", page_key, allocator = allocator)
				add_extra_example(out, label, value.code)
			}
		case docs_ir.Tabs_Block:
			for item in value.items {
				collect_block_extras(out, item.blocks, is_recipe, page_key, allocator, depth + 1)
			}
		case docs_ir.Steps_Block:
			for item in value.items {
				collect_block_extras(out, item.blocks, is_recipe, page_key, allocator, depth + 1)
			}
		case docs_ir.Accordions_Block:
			for item in value.items {
				collect_block_extras(out, item.blocks, is_recipe, page_key, allocator, depth + 1)
			}
		case docs_ir.Do_Dont_Block:
			for item in value.items {
				if len(item.lang) > 0 && item.lang != "odin" {
					continue
				}
				if !strings.has_prefix(strings.trim_left_space(item.do_code), "package ") {
					continue
				}
				label := fmt.aprintf("do_dont:%s:%s", page_key, item.title, allocator = allocator)
				add_extra_example(out, label, item.do_code)
			}
		case docs_ir.Heading_Block, docs_ir.Paragraph_Block, docs_ir.Bullets_Block, docs_ir.Callout_Block,
		     docs_ir.Table_Block, docs_ir.File_Tree_Block, docs_ir.Cards_Block, docs_ir.Package_Group_Block:
		}
	}
}

@(private)
collect_page_extras :: proc(out: ^[dynamic]Extra_Example, page: ^docs_ir.Page, allocator: runtime.Allocator, depth: int) {
	if depth > 64 {
		return
	}
	is_recipe := len(page.library) > 0 && page.library != "docs" &&
		(strings.has_prefix(page.file_path, "recipes/") || page.folder == "recipes")
	collect_block_extras(out, page.blocks, is_recipe, page.key, allocator, 0)
	for ci in 0 ..< len(page.children) {
		collect_page_extras(out, &page.children[ci], allocator, depth + 1)
	}
}

@(private)
collect_extra_examples :: proc(cat: ^docs_ir.Catalog, allocator: runtime.Allocator) -> []Extra_Example {
	out: [dynamic]Extra_Example
	out.allocator = allocator
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		if len(strings.trim_space(lib.landing.code)) > 0 {
			label := fmt.aprintf("landing:%s", lib.id, allocator = allocator)
			add_extra_example(&out, label, lib.landing.code)
		}
		for si in 0 ..< len(lib.sections) {
			for pi in 0 ..< len(lib.sections[si].pages) {
				collect_page_extras(&out, &lib.sections[si].pages[pi], allocator, 0)
			}
		}
	}
	for si in 0 ..< len(cat.sections) {
		for pi in 0 ..< len(cat.sections[si].pages) {
			collect_page_extras(&out, &cat.sections[si].pages[pi], allocator, 0)
		}
	}
	return out[:]
}

// check_ai_examples compiles each package's ai.example and runs the ones marked example_runs.
@(require_results)
check_ai_examples :: proc(cat: ^docs_ir.Catalog, allocator := context.allocator) -> (report: string, ok: bool) {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		return strings.to_string(b), true
	}
	checked := 0
	ran := 0
	compile_only := 0
	failed := 0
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
			target := ""
			if len(pkg.platforms) == 1 && pkg.platforms[0] == "js_wasm32" {
				target = "js_wasm32"
			}
			message: string
			passed: bool
			if runs {
				ran += 1
				message, passed = run_ai_example(ai.example, allocator)
			} else {
				compile_only += 1
				message, passed = check_ai_example_compile(ai.example, target, allocator)
			}
			if !passed {
				failed += 1
				fmt.sbprintf(&b, "%s: %s\n", pkg.import_path, message)
			}
			if len(message) > 0 {
				delete(message, allocator)
			}
		}
	}
	extras := collect_extra_examples(cat, allocator)
	for extra in extras {
		checked += 1
		compile_only += 1
		message, passed := check_ai_example_compile(extra.source, "", allocator)
		if !passed {
			failed += 1
			fmt.sbprintf(&b, "%s: %s\n", extra.label, message)
		}
		if len(message) > 0 {
			delete(message, allocator)
		}
	}
	for extra in extras {
		delete(extra.label, allocator)
	}
	delete(extras, allocator)
	if failed > 0 {
		fmt.sbprintf(&b, "%d of %d examples failed (%d run, %d compile-only)\n", failed, checked, ran, compile_only)
		return strings.to_string(b), false
	}
	fmt.sbprintf(&b, "ok: %d examples checked (%d run, %d compile-only)\n", checked, ran, compile_only)
	return strings.to_string(b), true
}
