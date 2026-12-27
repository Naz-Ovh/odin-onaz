// Load packages from a lib/ tree.
package docs_symbols

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import sync "core:sync"
import "core:thread"
import vmem "core:mem/virtual"

@(private)
excluded_dir_segment :: proc(segment: string) -> bool {
	if segment == "tests" || segment == "testdata" {
		return true
	}
	if strings.has_prefix(segment, "example") {
		return true
	}
	return false
}

@(private)
has_excluded_segment :: proc(rel: string) -> bool {
	start := 0
	for i in 0 ..= len(rel) {
		if i == len(rel) || rel[i] == '/' {
			if excluded_dir_segment(rel[start:i]) {
				return true
			}
			start = i + 1
		}
	}
	return false
}

@(private)
file_name_less :: proc(a, b: os.File_Info) -> bool {
	return a.name < b.name
}

// load_package_dir reads one package directory into its own arena.
load_package_dir :: proc(
	dir: string,
	rel_path: string,
	display_root: string,
) -> (pkg: Package_Symbols, errs: []string) {
	return load_package_dir_filtered(dir, rel_path, display_root, "")
}

// load_package_dir_filtered reads one package, parsing only files that contain needle when set.
load_package_dir_filtered :: proc(
	dir: string,
	rel_path: string,
	display_root: string,
	needle: string,
) -> (pkg: Package_Symbols, errs: []string) {
	if arena_err := vmem.arena_init_growing(&pkg.arena); arena_err != nil {
		return {}, one_error("cannot init symbol arena", context.allocator)
	}
	alloc := vmem.arena_allocator(&pkg.arena)
	pkg.path = clone_text(rel_path, alloc)
	pkg.library = clone_text(library_of(rel_path), alloc)
	err_list: [dynamic]string
	err_list.allocator = alloc
	infos, derr := os.read_all_directory_by_path(dir, alloc)
	if derr != nil {
		append(&err_list, fmt.aprintf("%s: cannot read package directory", dir, allocator = alloc))
		pkg.name = clone_text(base_of(rel_path), alloc)
		pkg.groups = default_groups(alloc)
		return pkg, err_list[:]
	}
	files: [dynamic]os.File_Info
	files.allocator = alloc
	for info in infos {
		if info.type != .Regular {
			continue
		}
		if !strings.has_suffix(info.name, ".odin") || strings.has_suffix(info.name, "_test.odin") {
			continue
		}
		append(&files, info)
	}
	slice.sort_by(files[:], file_name_less)
	symbols: [dynamic]Symbol
	symbols.allocator = alloc
	private_sigs: [dynamic]Symbol
	private_sigs.allocator = alloc
	for info in files {
		path, jerr := filepath.join({dir, info.name}, alloc)
		if jerr != nil {
			continue
		}
		raw, rerr := os.read_entire_file(path, alloc)
		if rerr != nil {
			append(&err_list, fmt.aprintf("%s: cannot read file", path, allocator = alloc))
			continue
		}
		if len(needle) > 0 && !text_defines_name(string(raw), needle) {
			continue
		}
		display, derr2 := filepath.join({display_root, rel_path, info.name}, alloc)
		if derr2 != nil {
			display = path
		}
		display, _ = strings.replace_all(display, "\\", "/", alloc)
		file_symbols, _, pkg_name, skipped := parse_source_symbols(string(raw), display, alloc)
		if len(pkg.name) == 0 && len(pkg_name) > 0 {
			pkg.name = clone_text(pkg_name, alloc)
		}
		if skipped {
			continue
		}
		for sym in file_symbols {
			if sym.is_private {
				append(&private_sigs, sym)
			} else {
				add_symbol(&symbols, sym, alloc)
			}
		}
	}
	fill_member_signatures(&symbols, private_sigs[:], alloc)
	pkg.symbols = symbols[:]
	for i in 0 ..< len(pkg.symbols) {
		pkg.symbols[i].group = "main"
	}
	pkg.groups = default_groups(alloc)
	if len(pkg.name) == 0 {
		pkg.name = clone_text(base_of(rel_path), alloc)
	}
	return pkg, err_list[:]
}

// fill_member_signatures stores one-line member signatures for each procedure group.
fill_member_signatures :: proc(
	symbols: ^[dynamic]Symbol,
	private_sigs: []Symbol,
	alloc: runtime.Allocator,
) {
	for i in 0 ..< len(symbols^) {
		if symbols^[i].kind != .Procedure_Group {
			continue
		}
		sigs: [dynamic]string
		sigs.allocator = alloc
		for member in symbols^[i].members {
			short := member
			if cut := strings.last_index_byte(member, '.'); cut >= 0 {
				short = member[cut + 1:]
			}
			text := member
			found_sig := ""
			for cand in symbols^ {
				if cand.name == short || cand.name == member {
					found_sig = cand.signature
					break
				}
			}
			if len(found_sig) == 0 {
				for cand in private_sigs {
					if cand.name == short || cand.name == member {
						found_sig = cand.signature
						break
					}
				}
			}
			if len(found_sig) > 0 {
				text = one_line_text(found_sig, alloc)
			}
			append(&sigs, clone_text(text, alloc))
		}
		symbols^[i].member_sigs = sigs[:]
	}
}

@(private)
default_groups :: proc(alloc: runtime.Allocator) -> []Symbol_Group {
	groups := make([]Symbol_Group, 1, alloc)
	groups[0] = Symbol_Group{id = clone_text("main", alloc), title = clone_text("Main", alloc)}
	return groups
}

@(private)
discover_package_dirs :: proc(lib_root: string, alloc: runtime.Allocator) -> ([]string, []string) {
	err_list: [dynamic]string
	err_list.allocator = alloc
	absolute, aerr := os.get_absolute_path(lib_root, alloc)
	if aerr != nil {
		append(&err_list, fmt.aprintf("%s: cannot resolve lib directory", lib_root, allocator = alloc))
		return nil, err_list[:]
	}
	dirs: [dynamic]string
	dirs.allocator = alloc
	seen: [dynamic]string
	seen.allocator = alloc
	walker := os.walker_create(absolute)
	defer os.walker_destroy(&walker)
	for info in os.walker_walk(&walker) {
		if _, walk_err := os.walker_error(&walker); walk_err != nil {
			append(&err_list, fmt.aprintf("%s: cannot walk lib directory", lib_root, allocator = alloc))
			break
		}
		rel_raw := strings.trim_left(info.fullpath[len(absolute):], "/\\")
		rel, _ := strings.replace_all(rel_raw, "\\", "/", alloc)
		if info.type == .Directory {
			if len(rel) > 0 && has_excluded_segment(rel) {
				os.walker_skip_dir(&walker)
			}
			continue
		}
		if info.type != .Regular || !strings.has_suffix(info.name, ".odin") || strings.has_suffix(info.name, "_test.odin") {
			continue
		}
		dir_rel := rel
		if cut := strings.last_index_byte(rel, '/'); cut >= 0 {
			dir_rel = rel[:cut]
		} else {
			dir_rel = "."
		}
		if has_excluded_segment(dir_rel) {
			continue
		}
		already := false
		for existing in seen {
			if existing == dir_rel {
				already = true
				break
			}
		}
		if !already {
			append(&seen, clone_text(dir_rel, alloc))
			full_dir := absolute
			if dir_rel != "." {
				joined, jerr := filepath.join({absolute, dir_rel}, alloc)
				if jerr == nil {
					full_dir = joined
				}
			}
			append(&dirs, full_dir)
		}
	}
	if _, walk_err := os.walker_error(&walker); walk_err != nil && len(err_list) == 0 {
		append(&err_list, fmt.aprintf("%s: cannot walk lib directory", lib_root, allocator = alloc))
	}
	slice.sort(dirs[:])
	return dirs[:], err_list[:]
}

// load_library reads every package under lib_root.
load_library :: proc(lib_root: string) -> (loaded: Loaded, errs: []string) {
	if arena_err := vmem.arena_init_growing(&loaded.arena); arena_err != nil {
		return {}, one_error("cannot init symbol arena", context.allocator)
	}
	alloc := vmem.arena_allocator(&loaded.arena)
	if !os.exists(lib_root) {
		err_list: [dynamic]string
		err_list.allocator = alloc
		append(&err_list, fmt.aprintf("%s: lib directory not found", lib_root, allocator = alloc))
		return loaded, err_list[:]
	}
	dirs, derrs := discover_package_dirs(lib_root, alloc)
	err_list: [dynamic]string
	err_list.allocator = alloc
	for err in derrs {
		append(&err_list, err)
	}
	packages := make([]Package_Symbols, len(dirs), alloc)
	rels := make([]string, len(dirs), alloc)
	absolute_root, _ := os.get_absolute_path(lib_root, alloc)
	for dir, idx in dirs {
		rel := dir
		if strings.has_prefix(dir, absolute_root) {
			rel = strings.trim_left(dir[len(absolute_root):], "/\\")
			rel, _ = strings.replace_all(rel, "\\", "/", alloc)
		}
		if len(rel) == 0 {
			rel = "."
		}
		rels[idx] = rel
	}
	per_package_errs := make([][]string, len(dirs), alloc)
	job := Load_Job{
		dirs         = dirs,
		rels         = rels,
		display_root = lib_root,
		packages     = packages,
		errs         = per_package_errs,
	}
	run_load_job(&job)
	for pkg_errs in per_package_errs {
		for err in pkg_errs {
			append(&err_list, err)
		}
	}
	slice.sort_by(packages, pkg_path_less)
	resolve_aliases(packages)
	loaded.packages = packages
	return loaded, err_list[:]
}

@(private)
Load_Job :: struct {
	dirs:         []string,
	rels:         []string,
	display_root: string,
	packages:     []Package_Symbols,
	errs:         [][]string,
	next:         u32,
}

@(private)
load_worker :: proc(data: rawptr) {
	job := cast(^Load_Job)data
	for {
		// Relaxed fetch-add claims the next package index; each slot is
		// written by exactly one worker, so no other sync is needed.
		idx := sync.atomic_add_explicit(&job.next, 1, .Relaxed)
		if int(idx) >= len(job.dirs) {
			return
		}
		pkg, pkg_errs := load_package_dir(job.dirs[idx], job.rels[idx], job.display_root)
		job.packages[idx] = pkg
		job.errs[idx] = pkg_errs
	}
}

@(private)
run_load_job :: proc(job: ^Load_Job) {
	if len(job.dirs) <= 1 {
		load_worker(rawptr(job))
		return
	}
	worker_count := min(8, len(job.dirs))
	threads := make([]^thread.Thread, worker_count, context.allocator)
	defer delete(threads, context.allocator)
	for i in 0 ..< worker_count {
		threads[i] = thread.create_and_start_with_data(rawptr(job), load_worker)
	}
	for t in threads {
		if t != nil {
			thread.join(t)
			thread.destroy(t)
		}
	}
}

@(private)
pkg_path_less :: proc(a, b: Package_Symbols) -> bool {
	return a.path < b.path
}

// find_package_by_path returns the package with the exact relative path.
find_package_by_path :: proc(packages: []Package_Symbols, rel_path: string) -> (^Package_Symbols, bool) {
	for i in 0 ..< len(packages) {
		if packages[i].path == rel_path {
			return &packages[i], true
		}
	}
	return nil, false
}

// find_symbol_in_package returns the symbol with an exact name.
find_symbol_in_package :: proc(pkg: ^Package_Symbols, name: string) -> (^Symbol, bool) {
	if pkg == nil {
		return nil, false
	}
	for i in 0 ..< len(pkg.symbols) {
		if pkg.symbols[i].name == name {
			return &pkg.symbols[i], true
		}
	}
	return nil, false
}
