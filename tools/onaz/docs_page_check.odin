// Collects every odin page block into check jobs and runs them in batched compiler calls.
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import docs_ir "../docs_ir"

// Check_Job is one source to compile, with the label used in failure reports.
@(private)
Check_Job :: struct {
	label:  string,
	source: string,
}

// Batch_Failure is one failed job with its compiler output.
@(private)
Batch_Failure :: struct {
	label:   string,
	message: string,
}

// Page_Check_Counts breaks page jobs down by kind for the summary line.
@(private)
Page_Check_Counts :: struct {
	complete:  int,
	fragments: int,
	statements: int,
	do_right:  int,
	skipped:   int,
}

@(private)
check_is_false :: proc(check: Maybe(bool)) -> bool {
	if value, has := check.?; has && !value {
		return true
	}
	return false
}

// parse_setup parses setup text and splits off a trailing open proc header.
@(private)
parse_setup :: proc(setup: string, allocator: runtime.Allocator) -> Parsed_Block {
	parsed := parse_block_source(setup, allocator)
	split_setup_header(&parsed, allocator)
	return parsed
}

// append_fragment_job adds one fragment block to the job list.
@(private)
append_fragment_job :: proc(
	jobs: ^[dynamic]Check_Job,
	counts: ^Page_Check_Counts,
	label: string,
	code: string,
	page_setup: Parsed_Block,
	block_setup: Parsed_Block,
	ctx: ^Page_Context,
	is_do: bool,
	allocator: runtime.Allocator,
) {
	parsed := parse_block_source(code, allocator)
	source, has_stmts := build_fragment_source(parsed, page_setup, block_setup, ctx, allocator)
	append(jobs, Check_Job{label = label, source = source})
	if is_do {
		counts.do_right += 1
	} else if has_stmts {
		counts.statements += 1
	} else {
		counts.fragments += 1
	}
}

// append_complete_or_fragment adds one code or do block, complete programs as they are.
@(private)
append_page_item :: proc(
	jobs: ^[dynamic]Check_Job,
	counts: ^Page_Check_Counts,
	label: string,
	code: string,
	page_setup: Parsed_Block,
	block_setup_text: string,
	ctx: ^Page_Context,
	ctx_set: ^bool,
	is_do: bool,
	allocator: runtime.Allocator,
) {
	if is_complete_program(code) {
		append(jobs, Check_Job{label = label, source = code})
		if is_do {
			counts.do_right += 1
		} else {
			counts.complete += 1
		}
		if !ctx_set^ {
			ctx^ = context_of_program(code, allocator)
			ctx_set^ = true
		}
		return
	}
	block_setup := parse_setup(block_setup_text, allocator)
	append_fragment_job(jobs, counts, label, code, page_setup, block_setup, ctx, is_do, allocator)
}

@(private)
collect_blocks :: proc(
	jobs: ^[dynamic]Check_Job,
	counts: ^Page_Check_Counts,
	page: ^docs_ir.Page,
	page_setup: Parsed_Block,
	ctx: ^Page_Context,
	ctx_set: ^bool,
	blocks: []docs_ir.Block,
	allocator: runtime.Allocator,
	depth: int,
) {
	if depth > 64 {
		return
	}
	for block in blocks {
		switch value in block {
		case docs_ir.Code_Block:
			if value.lang != "odin" {
				continue
			}
			if check_is_false(value.check) {
				counts.skipped += 1
				continue
			}
			title := value.title
			if len(title) == 0 {
				title = "(untitled)"
			}
			label := fmt.aprintf("%s [%s]", page.key, title, allocator = allocator)
			append_page_item(jobs, counts, label, value.code, page_setup, value.setup, ctx, ctx_set, false, allocator)
		case docs_ir.Do_Dont_Block:
			for item in value.items {
				if item.lang != "odin" {
					continue
				}
				if check_is_false(item.check) {
					counts.skipped += 1
					continue
				}
				title := item.title
				if len(title) == 0 {
					title = "(untitled)"
				}
				label := fmt.aprintf("%s [%s]", page.key, title, allocator = allocator)
				append_page_item(jobs, counts, label, item.do_code, page_setup, item.setup, ctx, ctx_set, true, allocator)
			}
		case docs_ir.Tabs_Block:
			for item in value.items {
				collect_blocks(jobs, counts, page, page_setup, ctx, ctx_set, item.blocks, allocator, depth + 1)
			}
		case docs_ir.Steps_Block:
			for item in value.items {
				collect_blocks(jobs, counts, page, page_setup, ctx, ctx_set, item.blocks, allocator, depth + 1)
			}
		case docs_ir.Accordions_Block:
			for item in value.items {
				collect_blocks(jobs, counts, page, page_setup, ctx, ctx_set, item.blocks, allocator, depth + 1)
			}
		case docs_ir.Heading_Block, docs_ir.Paragraph_Block, docs_ir.Bullets_Block, docs_ir.Callout_Block,
		     docs_ir.Table_Block, docs_ir.File_Tree_Block, docs_ir.Cards_Block, docs_ir.Package_Group_Block:
		}
	}
}

@(private)
collect_one_page :: proc(
	jobs: ^[dynamic]Check_Job,
	counts: ^Page_Check_Counts,
	page: ^docs_ir.Page,
	allocator: runtime.Allocator,
	depth := 0,
) {
	if depth > 64 {
		return
	}
	page_setup := parse_setup(page.setup, allocator)
	ctx: Page_Context
	ctx_set := false
	collect_blocks(jobs, counts, page, page_setup, &ctx, &ctx_set, page.blocks, allocator, 0)
	for ci in 0 ..< len(page.children) {
		collect_one_page(jobs, counts, &page.children[ci], allocator, depth + 1)
	}
}

// collect_page_jobs gathers landing programs and every odin page block as compile jobs.
@(private)
collect_page_jobs :: proc(cat: ^docs_ir.Catalog, allocator: runtime.Allocator) -> (jobs: []Check_Job, counts: Page_Check_Counts) {
	out: [dynamic]Check_Job
	out.allocator = allocator
	if cat == nil {
		return out[:], counts
	}
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		if len(strings.trim_space(lib.landing.code)) > 0 {
			label := fmt.aprintf("%s [landing]", lib.id, allocator = allocator)
			append(&out, Check_Job{label = label, source = lib.landing.code})
			counts.complete += 1
		}
		for si in 0 ..< len(lib.sections) {
			for pi in 0 ..< len(lib.sections[si].pages) {
				collect_one_page(&out, &counts, &lib.sections[si].pages[pi], allocator)
			}
		}
	}
	for si in 0 ..< len(cat.sections) {
		for pi in 0 ..< len(cat.sections[si].pages) {
			collect_one_page(&out, &counts, &cat.sections[si].pages[pi], allocator)
		}
	}
	return out[:], counts
}

// run_one_check runs odin check on one package directory.
@(private)
run_one_package_check :: proc(dir: string, flags: []string, allocator: runtime.Allocator) -> (message: string, ok: bool) {
	cmd: [dynamic]string
	cmd.allocator = allocator
	defer delete(cmd)
	append(&cmd, "odin", "check", dir, "-collection:onaz=lib", "-error-pos-style:unix", "-max-error-count:100000")
	append(&cmd, ..flags)
	return run_example_process(cmd[:], allocator)
}

// group_workspace_output splits one workspace run's output into one message per directory.
@(private)
group_workspace_output :: proc(message: string, dirs: []string, allocator: runtime.Allocator) -> (msgs: []string, any: bool) {
	builders := make([]strings.Builder, len(dirs), allocator)
	for i in 0 ..< len(builders) {
		strings.builder_init(&builders[i], allocator)
	}
	current := -1
	rest := message
	for len(rest) > 0 {
		line := rest
		if cut := strings.index_byte(rest, '\n'); cut >= 0 {
			line = rest[:cut]
			rest = rest[cut + 1:]
		} else {
			rest = ""
		}
		header := -1
		header_at := -1
		if strings.contains(line, ": Error:") || strings.contains(line, ": Syntax Error:") {
			for dir, dir_idx in dirs {
				if len(dir) == 0 {
					continue
				}
				if at := strings.index(line, dir); at >= 0 {
					header = dir_idx
					header_at = at
					break
				}
			}
		}
		if header >= 0 {
			current = header
			tail := line[header_at + len(dirs[header]):]
			tail = strings.trim_prefix(tail, "/")
			strings.write_string(&builders[current], tail)
			strings.write_byte(&builders[current], '\n')
			any = true
		} else if current >= 0 {
			strings.write_string(&builders[current], line)
			strings.write_byte(&builders[current], '\n')
		}
	}
	msgs = make([]string, len(dirs), allocator)
	for i in 0 ..< len(builders) {
		msgs[i] = strings.to_string(builders[i])
	}
	return msgs, any
}

// run_workspace_dirs runs one workspace check over dirs and returns grouped failures by dir index.
@(private)
run_workspace_dirs :: proc(
	jobs: []Check_Job,
	dirs: []string,
	flags: []string,
	allocator: runtime.Allocator,
) -> (msgs: []string, passed: bool, any: bool) {
	cmd: [dynamic]string
	cmd.allocator = allocator
	defer delete(cmd)
	append(&cmd, "odin", "check")
	for dir in dirs {
		append(&cmd, dir)
	}
	append(&cmd, "-workspace", "-collection:onaz=lib", "-error-pos-style:unix", "-max-error-count:100000")
	append(&cmd, ..flags)
	message, ok := run_example_process(cmd[:], allocator)
	if ok {
		if len(message) > 0 {
			delete(message, allocator)
		}
		return nil, true, false
	}
	grouped, grouped_any := group_workspace_output(message, dirs, allocator)
	delete(message, allocator)
	return grouped, false, grouped_any
}

// check_chunk_dirs checks one chunk, rechecking dirs a syntax error kept the compiler from reaching.
@(private)
check_chunk_dirs :: proc(
	failures: ^[dynamic]Batch_Failure,
	jobs: []Check_Job,
	dirs: []string,
	flags: []string,
	allocator: runtime.Allocator,
) {
	pending: [dynamic]int
	pending.allocator = allocator
	defer delete(pending)
	for i in 0 ..< len(dirs) {
		append(&pending, i)
	}
	for len(pending) > 0 {
		active_jobs: [dynamic]Check_Job
		active_jobs.allocator = allocator
		active_dirs: [dynamic]string
		active_dirs.allocator = allocator
		for idx in pending {
			append(&active_jobs, jobs[idx])
			append(&active_dirs, dirs[idx])
		}
		msgs, passed, any := run_workspace_dirs(active_jobs[:], active_dirs[:], flags, allocator)
		delete(active_jobs)
		delete(active_dirs)
		if passed {
			return
		}
		if !any {
			for idx in pending {
				message, item_passed := run_one_package_check(dirs[idx], flags, allocator)
				if !item_passed {
					append(failures, Batch_Failure{label = jobs[idx].label, message = message})
				} else if len(message) > 0 {
					delete(message, allocator)
				}
			}
			return
		}
		remaining: [dynamic]int
		remaining.allocator = allocator
		for idx, pos in pending {
			if len(msgs[pos]) > 0 {
				append(failures, Batch_Failure{label = jobs[idx].label, message = msgs[pos]})
			} else {
				append(&remaining, idx)
			}
		}
		delete(pending)
		pending = remaining
	}
}

// run_batch_checks compiles jobs in workspace chunks of 32 packages.
@(private)
run_batch_checks :: proc(jobs: []Check_Job, flags: []string, allocator: runtime.Allocator) -> []Batch_Failure {
	failures: [dynamic]Batch_Failure
	failures.allocator = allocator
	if len(jobs) == 0 {
		return failures[:]
	}
	if os.make_directory_all("build/.tmp") != nil && !os.exists("build/.tmp") {
		for job in jobs {
			append(&failures, Batch_Failure{label = job.label, message = "cannot create check directory"})
		}
		return failures[:]
	}
	root, rerr := os.make_directory_temp("build/.tmp", "docs_check-*", allocator)
	if rerr != nil {
		for job in jobs {
			append(&failures, Batch_Failure{label = job.label, message = "cannot create check directory"})
		}
		return failures[:]
	}
	defer {
		_ = os.remove_all(root)
		delete(root, allocator)
	}
	chunk_size :: 32
	for start := 0; start < len(jobs); start += chunk_size {
		end := min(start + chunk_size, len(jobs))
		chunk_name := fmt.aprintf("c%d", start, allocator = allocator)
		chunk_root, jerr := filepath.join({root, chunk_name}, allocator)
		delete(chunk_name, allocator)
		if jerr != nil {
			for job in jobs[start:end] {
				append(&failures, Batch_Failure{label = job.label, message = "cannot create check directory"})
			}
			continue
		}
		dirs: [dynamic]string
		dirs.allocator = allocator
		for idx in start ..< end {
			name := fmt.aprintf("p%05d", idx, allocator = allocator)
			dir, derr := filepath.join({chunk_root, name}, allocator)
			delete(name, allocator)
			if derr != nil {
				append(&dirs, "")
				continue
			}
			append(&dirs, dir)
			if os.make_directory_all(dir) != nil && !os.exists(dir) {
				continue
			}
			write_example_file(dir, "main.odin", jobs[idx].source, allocator)
		}
		check_chunk_dirs(&failures, jobs[start:end], dirs[:], flags, allocator)
		for dir in dirs {
			if len(dir) > 0 {
				delete(dir, allocator)
			}
		}
		delete(dirs)
		delete(chunk_root, allocator)
	}
	return failures[:]
}
