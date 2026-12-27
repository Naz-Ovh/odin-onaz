// Symbol commands for onaz docs: symbol, symbols and check-symbols.
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import vmem "core:mem/virtual"
import docs_ir "../docs_ir"
import docs_symbols "../docs_symbols"

Symbol_Args :: struct {
	positionals: [dynamic]string,
	lib_root:    string,
	content_dir: string,
	missing:     bool,
}

destroy_symbol_args :: proc(args: ^Symbol_Args) {
	delete(args.positionals)
	args^ = {}
}

// parse_symbol_args parses flags for the symbol commands.
@(require_results)
parse_symbol_args :: proc(args: []string, allow_missing: bool) -> (out: Symbol_Args, ok: bool) {
	out.lib_root = "lib"
	out.content_dir = "docs/content"
	out.positionals.allocator = context.allocator
	i := 0
	for i < len(args) {
		arg := args[i]
		name := arg
		inline := ""
		has_inline := false
		if cut := strings.index_byte(arg, '='); cut >= 0 && strings.has_prefix(arg, "--") {
			name = arg[:cut]
			inline = arg[cut + 1:]
			has_inline = true
		}
		switch name {
		case "--lib", "--content-dir":
			value := inline
			if !has_inline {
				if i + 1 >= len(args) {
					fmt.eprintfln("onaz: %s requires a value", name)
					destroy_symbol_args(&out)
					return {}, false
				}
				value = args[i + 1]
				i += 1
			}
			if name == "--lib" {
				out.lib_root = value
			} else {
				out.content_dir = value
			}
		case "--missing":
			if !allow_missing {
				fmt.eprintln("onaz: --missing is only valid for docs symbols")
				destroy_symbol_args(&out)
				return {}, false
			}
			out.missing = true
		case:
			append(&out.positionals, arg)
		}
		i += 1
	}
	return out, true
}

// open_symbol_library loads lib/ and applies reference.yaml files.
@(require_results)
open_symbol_library :: proc(lib_root, content_dir: string) -> (loaded: docs_symbols.Loaded, ok: bool) {
	loaded_result, load_errs := docs_symbols.load_library(lib_root)
	loaded = loaded_result
	if len(load_errs) > 0 {
		for err in load_errs {
			fmt.eprintfln("onaz: symbols: %s", err)
		}
		docs_symbols.loaded_destroy(&loaded)
		return {}, false
	}
	err_count := 0
	for i in 0 ..< len(loaded.packages) {
		err_count += apply_reference_for_package(&loaded.packages[i], content_dir)
	}
	if err_count > 0 {
		docs_symbols.loaded_destroy(&loaded)
		return {}, false
	}
	return loaded, true
}

@(private)
Reference_Candidate :: struct {
	path:             string,
	in_reference_dir: bool,
}

@(private)
reference_candidates :: proc(pkg: ^docs_symbols.Package_Symbols, content_dir: string, alloc: runtime.Allocator) -> []Reference_Candidate {
	out: [dynamic]Reference_Candidate
	out.allocator = alloc
	add_candidate :: proc(out: ^[dynamic]Reference_Candidate, path: string, in_reference_dir: bool) {
		for existing in out^ {
			if existing.path == path {
				return
			}
		}
		append(out, Reference_Candidate{path = path, in_reference_dir = in_reference_dir})
	}
	add_candidate(&out, fmt.aprintf("%s/%s/reference.yaml", content_dir, pkg.library, allocator = alloc), false)
	add_candidate(&out, fmt.aprintf("%s/%s/reference.yaml", content_dir, pkg.path, allocator = alloc), false)
	dirs := [2]string{
		fmt.aprintf("%s/%s/reference", content_dir, pkg.library, allocator = alloc),
		fmt.aprintf("%s/%s/reference", content_dir, pkg.path, allocator = alloc),
	}
	for dir in dirs {
		if !os.exists(dir) || !os.is_directory(dir) {
			continue
		}
		infos, rerr := os.read_all_directory_by_path(dir, alloc)
		if rerr != nil {
			continue
		}
		slice.sort_by(infos, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
		for info in infos {
			if info.type != .Regular || !strings.has_suffix(info.name, ".yaml") {
				continue
			}
			path, jerr := filepath.join({dir, info.name}, alloc)
			if jerr != nil {
				continue
			}
			add_candidate(&out, path, true)
		}
	}
	return out[:]
}

@(private)
matched_reference :: proc(pkg: ^docs_symbols.Package_Symbols, content_dir: string) -> (ref: docs_symbols.Reference, path: string, err_count: int) {
	alloc := package_allocator_of(pkg)
	matched_paths: [dynamic]string
	matched_paths.allocator = alloc
	for candidate in reference_candidates(pkg, content_dir, alloc) {
		if !os.exists(candidate.path) {
			continue
		}
		cand_ref, cand_errs := docs_symbols.load_reference_file(candidate.path, alloc)
		if len(cand_errs) > 0 {
			for err in cand_errs {
				fmt.eprintfln("onaz: symbols: %s", err)
			}
			err_count += len(cand_errs)
			continue
		}
		if len(cand_ref.package_path) == 0 {
			if candidate.in_reference_dir {
				fmt.eprintfln("onaz: symbols: %s: reference file has no package", candidate.path)
				err_count += 1
				continue
			}
		} else if cand_ref.package_path != pkg.path {
			continue
		}
		append(&matched_paths, candidate.path)
		ref = cand_ref
		path = candidate.path
	}
	if len(matched_paths) > 1 {
		fmt.eprintfln(
			"onaz: symbols: two reference files for package onaz:%s: %s and %s",
			pkg.path,
			matched_paths[0],
			matched_paths[1],
		)
		return {}, "", err_count + 1
	}
	if err_count > 0 {
		return {}, "", err_count
	}
	return ref, path, 0
}

// apply_reference_for_package loads and applies the reference files for one package.
apply_reference_for_package :: proc(pkg: ^docs_symbols.Package_Symbols, content_dir: string) -> int {
	ref, path, err_count := matched_reference(pkg, content_dir)
	if err_count > 0 || len(path) == 0 {
		return err_count
	}
	if apply_errs := docs_symbols.apply_reference(pkg, &ref); len(apply_errs) > 0 {
		for err in apply_errs {
			fmt.eprintfln("onaz: symbols: %s: %s", path, err)
		}
		return len(apply_errs)
	}
	return 0
}

// apply_symbol_extra applies only the use and trap facts for one symbol.
apply_symbol_extra :: proc(
	pkg: ^docs_symbols.Package_Symbols,
	sym: ^docs_symbols.Symbol,
	content_dir: string,
) -> int {
	ref, path, err_count := matched_reference(pkg, content_dir)
	if err_count > 0 || len(path) == 0 {
		return err_count
	}
	for extra in ref.extras {
		if extra.name != sym.name {
			continue
		}
		if len(extra.use_text) > 0 {
			sym.comment.use_text = extra.use_text
		}
		if extra.has_trap {
			sym.has_trap = true
			sym.trap_wrong = extra.trap_wrong
			sym.trap_right = extra.trap_right
			sym.trap_why = extra.trap_why
		}
	}
	return 0
}

package_allocator_of :: proc(pkg: ^docs_symbols.Package_Symbols) -> runtime.Allocator {
	return docs_symbols.package_allocator(pkg)
}

print_symbol_errors :: proc(errs: []string) {
	for err in errs {
		fmt.eprintfln("onaz: symbols: %s", err)
	}
}

// emit_symbol_hits prints found entries, or the not-found line with near names.
emit_symbol_hits :: proc(
	found: []docs_symbols.Found_Symbol,
	near: []string,
	query: string,
	content_dir: string,
	alloc: runtime.Allocator,
) -> int {
	if len(found) == 0 {
		fmt.eprintfln("onaz: symbol not found: %s", query)
		if len(near) > 0 {
			joined, _ := strings.join(near, ", ", alloc)
			fmt.eprintfln("  near: %s", joined)
		}
		return 1
	}
	for hit in found {
		if apply_symbol_extra(hit.pkg, hit.sym, content_dir) > 0 {
			return 1
		}
	}
	for hit in found {
		fmt.print(docs_symbols.render_symbol(hit.pkg, hit.sym, alloc))
	}
	return 0
}

// cmd_symbol prints one symbol entry, or all matches for a bare name.
@(require_results)
cmd_symbol :: proc(args: []string) -> int {
	parsed, ok := parse_symbol_args(args, false)
	if !ok {
		return 2
	}
	defer destroy_symbol_args(&parsed)
	if len(parsed.positionals) != 1 {
		fmt.eprintln("onaz: docs symbol requires one <package>.<name> argument")
		return 2
	}
	query := parsed.positionals[0]
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		fmt.eprintln("onaz: symbols: cannot init arena")
		return 1
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	pkg_query, sym_name, has_pkg := docs_symbols.parse_symbol_query(query)
	if has_pkg {
		loaded, found, near, _, known, load_errs := docs_symbols.load_named_symbol(
			parsed.lib_root,
			pkg_query,
			sym_name,
		)
		if known {
			defer docs_symbols.loaded_destroy(&loaded)
			if len(load_errs) > 0 {
				for err in load_errs {
					fmt.eprintfln("onaz: symbols: %s", err)
				}
				return 1
			}
			return emit_symbol_hits(found, near, query, parsed.content_dir, alloc)
		}
	} else {
		loaded, found, near, load_errs := docs_symbols.load_bare_symbol(parsed.lib_root, sym_name)
		defer docs_symbols.loaded_destroy(&loaded)
		if len(load_errs) > 0 {
			for err in load_errs {
				fmt.eprintfln("onaz: symbols: %s", err)
			}
			return 1
		}
		return emit_symbol_hits(found, near, query, parsed.content_dir, alloc)
	}
	loaded, lok := open_symbol_library(parsed.lib_root, parsed.content_dir)
	if !lok {
		return 1
	}
	defer docs_symbols.loaded_destroy(&loaded)
	found, _, near := docs_symbols.resolve_symbol_query(loaded.packages, query, alloc)
	return emit_symbol_hits(found, near, query, parsed.content_dir, alloc)
}

// cmd_symbols lists the symbols of one package, or only the missing comments.
@(require_results)
cmd_symbols :: proc(args: []string) -> int {
	parsed, ok := parse_symbol_args(args, true)
	if !ok {
		return 2
	}
	defer destroy_symbol_args(&parsed)
	if len(parsed.positionals) != 1 {
		fmt.eprintln("onaz: docs symbols requires one <package> argument")
		return 2
	}
	loaded, lok := open_symbol_library(parsed.lib_root, parsed.content_dir)
	if !lok {
		return 1
	}
	defer docs_symbols.loaded_destroy(&loaded)
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		fmt.eprintln("onaz: symbols: cannot init arena")
		return 1
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	pkgs := docs_symbols.packages_for_query(loaded.packages, parsed.positionals[0], alloc)
	if len(pkgs) == 0 {
		fmt.eprintfln("onaz: package not found: %s", parsed.positionals[0])
		return 1
	}
	if len(pkgs) > 1 {
		fmt.eprintfln("onaz: package query is ambiguous: %s", parsed.positionals[0])
		for pkg in pkgs {
			fmt.eprintfln("  onaz:%s", pkg.path)
		}
		return 1
	}
	text := ""
	if parsed.missing {
		text = docs_symbols.render_missing_list(pkgs[0], alloc)
	} else {
		text = docs_symbols.render_symbols_list(pkgs[0], alloc)
	}
	fmt.print(text)
	return 0
}

// cmd_check_symbols fails when a checked package has symbols without a comment.
@(require_results)
cmd_check_symbols :: proc(args: []string) -> int {
	parsed, ok := parse_symbol_args(args, false)
	if !ok {
		return 2
	}
	defer destroy_symbol_args(&parsed)
	if len(parsed.positionals) > 0 {
		fmt.eprintfln("onaz: docs check-symbols takes no arguments, got %s", parsed.positionals[0])
		return 2
	}
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		fmt.eprintln("onaz: symbols: cannot init arena")
		return 1
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	checked_path, jerr := filepath.join({parsed.content_dir, "symbols-checked.yaml"}, alloc)
	if jerr != nil {
		fmt.eprintln("onaz: symbols: cannot build symbols-checked.yaml path")
		return 1
	}
	checked, list_errs := docs_symbols.load_checked_list(checked_path, alloc)
	if len(list_errs) > 0 {
		print_symbol_errors(list_errs)
		return 1
	}
	loaded, lok := open_symbol_library(parsed.lib_root, parsed.content_dir)
	if !lok {
		return 1
	}
	defer docs_symbols.loaded_destroy(&loaded)
	failed := false
	missing_total := 0
	for rel in checked {
		pkg, found := docs_symbols.find_package_by_path(loaded.packages, rel)
		if !found {
			fmt.eprintfln("onaz: symbols-checked.yaml: unknown package %q", rel)
			failed = true
			continue
		}
		lines := docs_symbols.missing_lines(pkg, alloc)
		missing_total += len(lines)
		for line in lines {
			fmt.println(line)
		}
	}
	if failed || missing_total > 0 {
		if missing_total > 0 {
			fmt.eprintfln("onaz: check-symbols: %d symbol(s) without a comment", missing_total)
		}
		return 1
	}
	fmt.printf("ok: %d package(s) checked\n", len(checked))
	return 0
}

// is_listed_package_for_top reports whether rel_path is a public package of its top folder.
is_listed_package_for_top :: proc(cat: ^docs_ir.Catalog, rel_path: string) -> bool {
	if cat == nil {
		return false
	}
	top := docs_symbols.library_of(rel_path)
	if lib, ok := docs_ir.find_library(cat, top); ok {
		for imported in lib.packages {
			if strings.trim_prefix(imported, "onaz:") == rel_path {
				return true
			}
		}
		return false
	}
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			if docs_ir.package_rel_path(pkg) == rel_path && docs_ir.package_library_id(cat, pkg.import_path) == "docs" {
				return true
			}
		}
	}
	return false
}

// build_symbol_export_options renders symbol refs, search entries and extra files with alloc.
@(require_results)
build_symbol_export_options :: proc(
	cat: ^docs_ir.Catalog,
	content_dir: string,
	alloc: runtime.Allocator,
) -> docs_ir.Export_Options {
	return build_symbol_export_options_in(cat, content_dir, "lib", alloc)
}

// build_symbol_export_options_in renders symbol export data from lib_root.
build_symbol_export_options_in :: proc(
	cat: ^docs_ir.Catalog,
	content_dir: string,
	lib_root: string,
	alloc: runtime.Allocator,
) -> docs_ir.Export_Options {
	loaded, lok := open_symbol_library(lib_root, content_dir)
	if !lok {
		fmt.eprintln("onaz: export: symbol files skipped: lib/ could not be loaded")
		return {}
	}
	defer docs_symbols.loaded_destroy(&loaded)
	refs: [dynamic]docs_ir.Symbol_Ref
	refs.allocator = alloc
	search: [dynamic]docs_ir.Symbol_Search
	search.allocator = alloc
	extras: [dynamic]docs_ir.Export_Extra_File
	extras.allocator = alloc
	if cat != nil {
		for gi in 0 ..< len(cat.package_groups) {
			group := &cat.package_groups[gi]
			for pi in 0 ..< len(group.packages) {
				pkg := &group.packages[pi]
				rel := docs_ir.package_rel_path(pkg)
				sym_pkg, found := docs_symbols.find_package_by_path(loaded.packages, rel)
				if !found {
					continue
				}
				groups_json := strings.trim_space(docs_symbols.render_package_groups_json(sym_pkg, alloc))
				append(&refs, docs_ir.Symbol_Ref{import_path = pkg.import_path, groups_json = groups_json})
				lib_id := docs_ir.package_library_id(cat, pkg.import_path)
				if lib_id == "docs" {
					continue
				}
				ref_path := docs_ir.package_reference_path(cat, pkg, alloc)
				for si in 0 ..< len(sym_pkg.symbols) {
					sym := &sym_pkg.symbols[si]
					if docs_symbols.is_internal_symbol(sym_pkg, sym) {
						continue
					}
					comment := docs_symbols.effective_comment(sym)
					if !comment.has_comment {
						continue
					}
					title := docs_symbols.qualified_name(sym_pkg, sym, alloc)
					brief, _ := strings.clone(comment.does, alloc)
					append(&search, docs_ir.Symbol_Search{library = lib_id, title = title, brief = brief, path = ref_path})
				}
			}
		}
	}
	if cat != nil {
		for li in 0 ..< len(cat.libraries) {
			lib := &cat.libraries[li]
			for pi in 0 ..< len(lib.site_packages) {
				site_pkg := &lib.site_packages[pi]
				already := false
				for ref in refs {
					if ref.import_path == site_pkg.import_path {
						already = true
					}
				}
				if already {
					continue
				}
				rel := docs_ir.package_rel_path(site_pkg)
				sym_pkg, found := docs_symbols.find_package_by_path(loaded.packages, rel)
				if !found {
					continue
				}
				groups_json := strings.trim_space(docs_symbols.render_package_groups_json(sym_pkg, alloc))
				append(&refs, docs_ir.Symbol_Ref{import_path = site_pkg.import_path, groups_json = groups_json})
				ref_path := docs_ir.package_reference_path(cat, site_pkg, alloc)
				for si in 0 ..< len(sym_pkg.symbols) {
					sym := &sym_pkg.symbols[si]
					if docs_symbols.is_internal_symbol(sym_pkg, sym) {
						continue
					}
					comment := docs_symbols.effective_comment(sym)
					if !comment.has_comment {
						continue
					}
					title := docs_symbols.qualified_name(sym_pkg, sym, alloc)
					brief, _ := strings.clone(comment.does, alloc)
					append(&search, docs_ir.Symbol_Search{library = lib.id, title = title, brief = brief, path = ref_path})
				}
			}
		}
	}
	libraries: [dynamic]string
	libraries.allocator = alloc
	for i in 0 ..< len(loaded.packages) {
		if !is_listed_package_for_top(cat, loaded.packages[i].path) {
			continue
		}
		library := loaded.packages[i].library
		seen := false
		for existing in libraries {
			if existing == library {
				seen = true
				break
			}
		}
		if !seen {
			append(&libraries, library)
		}
	}
	slice.sort(libraries[:])
	for library in libraries {
		pkgs: [dynamic]^docs_symbols.Package_Symbols
		pkgs.allocator = alloc
		for i in 0 ..< len(loaded.packages) {
			if loaded.packages[i].library == library && is_listed_package_for_top(cat, loaded.packages[i].path) {
				append(&pkgs, &loaded.packages[i])
			}
		}
		if len(pkgs) == 0 {
			continue
		}
		rel := fmt.aprintf("%s/symbols.txt", library, allocator = alloc)
		content := docs_symbols.render_library_text(library, pkgs[:], alloc)
		append(&extras, docs_ir.Export_Extra_File{rel_path = rel, content = content})
		internal_content := docs_symbols.render_library_internal_text(library, pkgs[:], alloc)
		if len(internal_content) > 0 {
			internal_rel := fmt.aprintf("%s/symbols-internal.txt", library, allocator = alloc)
			append(&extras, docs_ir.Export_Extra_File{rel_path = internal_rel, content = internal_content})
		}
	}
	return docs_ir.Export_Options{refs = refs[:], symbol_search = search[:], extra_files = extras[:]}
}
