// Load only the packages one symbol query needs.
package docs_symbols

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import vmem "core:mem/virtual"

@(private)
Fast_Load :: struct {
	loaded: Loaded,
	pkgs:   [dynamic]Package_Symbols,
}

@(private)
fast_load_init :: proc(acc: ^Fast_Load) -> bool {
	if err := vmem.arena_init_growing(&acc.loaded.arena); err != nil {
		return false
	}
	acc.pkgs.allocator = vmem.arena_allocator(&acc.loaded.arena)
	return true
}

@(private)
fast_load_finish :: proc(acc: ^Fast_Load) -> Loaded {
	acc.loaded.packages = acc.pkgs[:]
	out := acc.loaded
	acc^ = {}
	return out
}

@(private)
fast_load_destroy :: proc(acc: ^Fast_Load) {
	loaded_destroy(&acc.loaded)
	acc^ = {}
}

@(private)
fast_pkg_index :: proc(acc: ^Fast_Load, rel: string) -> (int, bool) {
	for i in 0 ..< len(acc.pkgs) {
		if acc.pkgs[i].path == rel {
			return i, true
		}
	}
	return 0, false
}

@(private)
fast_append_pkg :: proc(acc: ^Fast_Load, pkg: Package_Symbols) -> int {
	append(&acc.pkgs, pkg)
	return len(acc.pkgs) - 1
}

@(private)
fast_load_one :: proc(
	acc: ^Fast_Load,
	lib_root: string,
	rel: string,
	needle: string,
	errs: ^[dynamic]string,
) -> int {
	dir := lib_root
	if len(rel) > 0 && rel != "." {
		joined, jerr := filepath.join({lib_root, rel}, vmem.arena_allocator(&acc.loaded.arena))
		if jerr == nil {
			dir = joined
		}
	}
	pkg, pkg_errs := load_package_dir_filtered(dir, rel, lib_root, needle)
	for err in pkg_errs {
		append(errs, clone_text(err, vmem.arena_allocator(&acc.loaded.arena)))
	}
	return fast_append_pkg(acc, pkg)
}

// rel_of_absolute_dir returns dir relative to absolute_root with slashes.
rel_of_absolute_dir :: proc(absolute_root: string, dir: string, alloc: runtime.Allocator) -> string {
	rel := dir
	if strings.has_prefix(dir, absolute_root) {
		rel = strings.trim_left(dir[len(absolute_root):], "/\\")
		rel, _ = strings.replace_all(rel, "\\", "/", alloc)
	}
	if len(rel) == 0 {
		rel = "."
	}
	return rel
}

// package_dirs_for_query finds package paths for a query without parsing files.
package_dirs_for_query :: proc(
	lib_root: string,
	query: string,
	alloc: runtime.Allocator,
) -> (rels: []string, known: bool) {
	normalized := normalize_package_ref(query)
	if len(normalized) == 0 {
		return nil, false
	}
	direct, jerr := filepath.join({lib_root, normalized}, alloc)
	if jerr == nil && os.exists(direct) && os.is_directory(direct) {
		out := make([]string, 1, alloc)
		out[0] = clone_text(normalized, alloc)
		return out, true
	}
	dirs, _ := discover_package_dirs(lib_root, alloc)
	absolute_root, _ := os.get_absolute_path(lib_root, alloc)
	exact: [dynamic]string
	exact.allocator = alloc
	by_base: [dynamic]string
	by_base.allocator = alloc
	for dir in dirs {
		rel := rel_of_absolute_dir(absolute_root, dir, alloc)
		if rel == normalized {
			append(&exact, clone_text(rel, alloc))
		} else if base_of(rel) == normalized {
			append(&by_base, clone_text(rel, alloc))
		}
	}
	if len(exact) > 0 {
		return exact[:], true
	}
	if len(by_base) > 0 {
		return by_base[:], true
	}
	return nil, false
}

@(private)
collect_found_paths :: proc(
	packages: []Package_Symbols,
	name: string,
	paths: []string,
	alloc: runtime.Allocator,
) -> []Found_Symbol {
	out: [dynamic]Found_Symbol
	out.allocator = alloc
	for i in 0 ..< len(packages) {
		allowed := false
		for path in paths {
			if packages[i].path == path {
				allowed = true
				break
			}
		}
		if !allowed {
			continue
		}
		if sym, ok := find_symbol_in_package(&packages[i], name); ok {
			append(&out, Found_Symbol{pkg = &packages[i], sym = sym})
		}
	}
	return out[:]
}

@(private)
hit_paths_of :: proc(
	packages: []Package_Symbols,
	name: string,
	alloc: runtime.Allocator,
) -> []string {
	out: [dynamic]string
	out.allocator = alloc
	for i in 0 ..< len(packages) {
		if _, ok := find_symbol_in_package(&packages[i], name); ok {
			append(&out, clone_text(packages[i].path, alloc))
		}
	}
	return out[:]
}

@(private)
collect_found :: proc(packages: []Package_Symbols, name: string, alloc: runtime.Allocator) -> []Found_Symbol {
	out: [dynamic]Found_Symbol
	out.allocator = alloc
	for i in 0 ..< len(packages) {
		if sym, ok := find_symbol_in_package(&packages[i], name); ok {
			append(&out, Found_Symbol{pkg = &packages[i], sym = sym})
		}
	}
	return out[:]
}

@(private)
ensure_named_symbol :: proc(
	acc: ^Fast_Load,
	lib_root: string,
	rel: string,
	name: string,
	errs: ^[dynamic]string,
) -> (pkg_idx: int, sym_idx: int, ok: bool) {
	safe_alloc := vmem.arena_allocator(&acc.loaded.arena)
	safe_rel := clone_text(rel, safe_alloc)
	safe_name := clone_text(name, safe_alloc)
	idx, present := fast_pkg_index(acc, safe_rel)
	if !present {
		idx = fast_load_one(acc, lib_root, safe_rel, safe_name, errs)
	}
	for j in 0 ..< len(acc.pkgs[idx].symbols) {
		if acc.pkgs[idx].symbols[j].name == safe_name {
			return idx, j, true
		}
	}
	package_symbols_destroy(&acc.pkgs[idx])
	acc.pkgs[idx] = fast_load_one_full(lib_root, safe_rel, errs, acc)
	for j in 0 ..< len(acc.pkgs[idx].symbols) {
		if acc.pkgs[idx].symbols[j].name == safe_name {
			return idx, j, true
		}
	}
	return idx, 0, false
}

@(private)
fast_load_one_full :: proc(
	lib_root: string,
	rel: string,
	errs: ^[dynamic]string,
	acc: ^Fast_Load,
) -> Package_Symbols {
	dir := lib_root
	if len(rel) > 0 && rel != "." {
		joined, jerr := filepath.join({lib_root, rel}, context.allocator)
		if jerr == nil {
			defer delete(joined, context.allocator)
			dir = joined
			pkg, pkg_errs := load_package_dir_filtered(dir, rel, lib_root, "")
			for err in pkg_errs {
				append(errs, clone_text(err, vmem.arena_allocator(&acc.loaded.arena)))
			}
			return pkg
		}
	}
	pkg, pkg_errs := load_package_dir_filtered(dir, rel, lib_root, "")
	for err in pkg_errs {
		append(errs, clone_text(err, vmem.arena_allocator(&acc.loaded.arena)))
	}
	return pkg
}

@(private)
load_alias_chain_fast :: proc(
	acc: ^Fast_Load,
	lib_root: string,
	start_pkg: int,
	start_sym: int,
	errs: ^[dynamic]string,
) {
	alloc := vmem.arena_allocator(&acc.loaded.arena)
	visited: [dynamic]string
	visited.allocator = alloc
	cur_pkg := start_pkg
	cur_sym := start_sym
	start := &acc.pkgs[cur_pkg]
	append(&visited, fmt.aprintf("%s.%s", start.path, start.symbols[cur_sym].name, allocator = alloc))
	for _ in 0 ..< 16 {
		pkg := &acc.pkgs[cur_pkg]
		sym := &pkg.symbols[cur_sym]
		if sym.kind != .Alias {
			break
		}
		rel, name, ok := alias_target_ref(acc.pkgs[:], pkg, sym)
		if !ok {
			break
		}
		key := fmt.aprintf("%s.%s", rel, name, allocator = alloc)
		if seen_key(visited[:], key) {
			break
		}
		append(&visited, key)
		next_pkg, next_sym, found := ensure_named_symbol(acc, lib_root, rel, name, errs)
		if !found {
			break
		}
		cur_pkg = next_pkg
		cur_sym = next_sym
	}
}

// load_named_symbol loads one named package and its alias targets for one name.
load_named_symbol :: proc(
	lib_root: string,
	pkg_query: string,
	name: string,
) -> (loaded: Loaded, found: []Found_Symbol, near: []string, pkg_found: bool, known: bool, errs: []string) {
	acc: Fast_Load
	if !fast_load_init(&acc) {
		return {}, nil, nil, false, false, one_error("cannot init symbol arena", context.allocator)
	}
	alloc := vmem.arena_allocator(&acc.loaded.arena)
	rels, found_rels := package_dirs_for_query(lib_root, pkg_query, alloc)
	if !found_rels {
		fast_load_destroy(&acc)
		return {}, nil, nil, false, false, nil
	}
	err_list: [dynamic]string
	err_list.allocator = alloc
	for rel in rels {
		_ = fast_load_one(&acc, lib_root, rel, name, &err_list)
	}
	hits := collect_found(acc.pkgs[:], name, alloc)
	if len(hits) == 0 {
		for i in 0 ..< len(acc.pkgs) {
			rel := clone_text(acc.pkgs[i].path, alloc)
			package_symbols_destroy(&acc.pkgs[i])
			acc.pkgs[i] = fast_load_one_full(lib_root, rel, &err_list, &acc)
		}
		names: [dynamic]string
		names.allocator = alloc
		for i in 0 ..< len(acc.pkgs) {
			for sym in acc.pkgs[i].symbols {
				append(&names, sym.name)
			}
		}
		near_out := near_names_from(names[:], name, alloc)
		out := fast_load_finish(&acc)
		return out, nil, near_out, true, true, err_list[:]
	}
	hit_indexes: [dynamic][2]int
	hit_indexes.allocator = alloc
	for i in 0 ..< len(acc.pkgs) {
		for j in 0 ..< len(acc.pkgs[i].symbols) {
			if acc.pkgs[i].symbols[j].name == name {
				append(&hit_indexes, [2]int{i, j})
			}
		}
	}
	paths := hit_paths_of(acc.pkgs[:], name, alloc)
	for pair in hit_indexes {
		load_alias_chain_fast(&acc, lib_root, pair[0], pair[1], &err_list)
	}
	out := fast_load_finish(&acc)
	resolve_aliases(out.packages)
	final_found := collect_found_paths(out.packages, name, paths, vmem.arena_allocator(&out.arena))
	return out, final_found, nil, true, true, err_list[:]
}

// load_bare_symbol loads only files that contain name, across all packages.
load_bare_symbol :: proc(
	lib_root: string,
	name: string,
) -> (loaded: Loaded, found: []Found_Symbol, near: []string, errs: []string) {
	acc: Fast_Load
	if !fast_load_init(&acc) {
		return {}, nil, nil, one_error("cannot init symbol arena", context.allocator)
	}
	alloc := vmem.arena_allocator(&acc.loaded.arena)
	err_list: [dynamic]string
	err_list.allocator = alloc
	dirs, _ := discover_package_dirs(lib_root, alloc)
	absolute_root, _ := os.get_absolute_path(lib_root, alloc)
	rels: [dynamic]string
	rels.allocator = alloc
	for dir in dirs {
		append(&rels, clone_text(rel_of_absolute_dir(absolute_root, dir, alloc), alloc))
	}
	sorted_rels := rels[:]
	slice.sort(sorted_rels)
	for rel in sorted_rels {
		idx := fast_load_one(&acc, lib_root, rel, name, &err_list)
		if len(acc.pkgs[idx].symbols) == 0 {
			package_symbols_destroy(&acc.pkgs[idx])
			for k := idx; k + 1 < len(acc.pkgs); k += 1 {
				acc.pkgs[k] = acc.pkgs[k + 1]
			}
			pop(&acc.pkgs)
		}
	}
	hits := collect_found(acc.pkgs[:], name, alloc)
	if len(hits) == 0 {
		fast_load_destroy(&acc)
		full, full_errs := load_library(lib_root)
		full_alloc := vmem.arena_allocator(&full.arena)
		fresh_errs: [dynamic]string
		fresh_errs.allocator = full_alloc
		for err in full_errs {
			append(&fresh_errs, clone_text(err, full_alloc))
		}
		near_out := near_names_global(full.packages, name, full_alloc)
		return full, nil, near_out, fresh_errs[:]
	}
	hit_indexes: [dynamic][2]int
	hit_indexes.allocator = alloc
	for i in 0 ..< len(acc.pkgs) {
		for j in 0 ..< len(acc.pkgs[i].symbols) {
			if acc.pkgs[i].symbols[j].name == name {
				append(&hit_indexes, [2]int{i, j})
			}
		}
	}
	paths := hit_paths_of(acc.pkgs[:], name, alloc)
	for pair in hit_indexes {
		load_alias_chain_fast(&acc, lib_root, pair[0], pair[1], &err_list)
	}
	out := fast_load_finish(&acc)
	resolve_aliases(out.packages)
	final_found := collect_found_paths(out.packages, name, paths, vmem.arena_allocator(&out.arena))
	return out, final_found, nil, err_list[:]
}
