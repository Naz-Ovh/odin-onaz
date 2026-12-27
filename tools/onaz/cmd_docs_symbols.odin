// Symbol commands for onaz docs: symbol, symbols and check-symbols.
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import vmem "core:mem/virtual"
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

// apply_reference_for_package loads and applies reference.yaml for one package.
apply_reference_for_package :: proc(pkg: ^docs_symbols.Package_Symbols, content_dir: string) -> int {
	err_count := 0
	candidates := [2]string{}
	candidates[0] = fmt.aprintf("%s/%s/reference.yaml", content_dir, pkg.library, allocator = package_allocator_of(pkg))
	candidates[1] = fmt.aprintf("%s/%s/reference.yaml", content_dir, pkg.path, allocator = package_allocator_of(pkg))
	for candidate in candidates {
		if len(candidate) == 0 || !os.exists(candidate) {
			continue
		}
		ref, ref_errs := docs_symbols.load_reference_file(candidate, package_allocator_of(pkg))
		if len(ref_errs) > 0 {
			for err in ref_errs {
				fmt.eprintfln("onaz: symbols: %s", err)
				err_count += 1
			}
			continue
		}
		if len(ref.package_path) > 0 && ref.package_path != pkg.path {
			continue
		}
		if apply_errs := docs_symbols.apply_reference(pkg, &ref); len(apply_errs) > 0 {
			for err in apply_errs {
				fmt.eprintfln("onaz: symbols: %s: %s", candidate, err)
				err_count += 1
			}
		}
		break
	}
	return err_count
}

// apply_symbol_extra applies only the use and trap facts for one symbol.
apply_symbol_extra :: proc(
	pkg: ^docs_symbols.Package_Symbols,
	sym: ^docs_symbols.Symbol,
	content_dir: string,
) -> int {
	err_count := 0
	candidates := [2]string{}
	candidates[0] = fmt.aprintf("%s/%s/reference.yaml", content_dir, pkg.library, allocator = package_allocator_of(pkg))
	candidates[1] = fmt.aprintf("%s/%s/reference.yaml", content_dir, pkg.path, allocator = package_allocator_of(pkg))
	for candidate in candidates {
		if len(candidate) == 0 || !os.exists(candidate) {
			continue
		}
		ref, ref_errs := docs_symbols.load_reference_file(candidate, package_allocator_of(pkg))
		if len(ref_errs) > 0 {
			for err in ref_errs {
				fmt.eprintfln("onaz: symbols: %s", err)
				err_count += 1
			}
			continue
		}
		if len(ref.package_path) > 0 && ref.package_path != pkg.path {
			continue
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
		break
	}
	return err_count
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

// export_generated_symbols writes symbol JSON and text files for the website.
@(require_results)
export_generated_symbols :: proc(content_dir, static_dir: string) -> int {
	if skip_output(static_dir) {
		fmt.eprintln("onaz: export: symbol files skipped: no static directory")
		return 0
	}
	loaded, lok := open_symbol_library("lib", content_dir)
	if !lok {
		fmt.eprintln("onaz: export: symbol files skipped: lib/ could not be loaded")
		return 0
	}
	defer docs_symbols.loaded_destroy(&loaded)
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		fmt.eprintln("onaz: symbols: cannot init arena")
		return 1
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	errs := docs_symbols.export_symbols(loaded.packages, static_dir, alloc)
	if len(errs) > 0 {
		print_symbol_errors(errs)
		return 1
	}
	return 0
}
