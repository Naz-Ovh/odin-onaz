// Follow symbol aliases into the packages that hold the real symbol.
package docs_symbols

import "base:runtime"
import "core:fmt"
import "core:strings"
import vmem "core:mem/virtual"

// effective_comment returns the alias comment, or the target comment when the alias has none.
effective_comment :: proc(sym: ^Symbol) -> Comment_Info {
	if sym == nil {
		return {}
	}
	if sym.comment.has_comment {
		return sym.comment
	}
	if sym.has_alias {
		return sym.alias_note
	}
	return sym.comment
}

// effective_symbol returns the real symbol behind an alias, or sym itself.
effective_symbol :: proc(sym: ^Symbol) -> ^Symbol {
	if sym != nil && sym.has_alias && sym.alias_sym != nil {
		return sym.alias_sym
	}
	return sym
}

// effective_pkg returns the package of the real symbol behind an alias.
effective_pkg :: proc(pkg: ^Package_Symbols, sym: ^Symbol) -> ^Package_Symbols {
	if sym != nil && sym.has_alias && sym.alias_pkg != nil {
		return sym.alias_pkg
	}
	return pkg
}

@(private)
alias_target_ref :: proc(
	packages: []Package_Symbols,
	pkg: ^Package_Symbols,
	sym: ^Symbol,
) -> (rel: string, name: string, ok: bool) {
	if pkg == nil || sym == nil || len(sym.target) == 0 {
		return "", "", false
	}
	prefix, plain, dotted, valid := alias_ref_parts(sym.target)
	if !valid {
		return "", "", false
	}
	if !dotted {
		return pkg.path, plain, true
	}
	for imp in sym.imports {
		matched := imp.alias == prefix
		if !matched && len(imp.alias) == 0 && base_of(imp.path) == prefix {
			matched = true
		}
		if matched {
			if strings.has_prefix(imp.path, "core:") || strings.has_prefix(imp.path, "vendor:") {
				return "", "", false
			}
			return imp.path, plain, true
		}
	}
	for i in 0 ..< len(packages) {
		if packages[i].name == prefix {
			return packages[i].path, plain, true
		}
	}
	return "", "", false
}

@(private)
seen_key :: proc(keys: []string, key: string) -> bool {
	for existing in keys {
		if existing == key {
			return true
		}
	}
	return false
}

// resolve_one_alias follows one alias to its final non-alias symbol.
resolve_one_alias :: proc(packages: []Package_Symbols, pkg: ^Package_Symbols, sym: ^Symbol) {
	if pkg == nil || sym == nil || sym.kind != .Alias {
		return
	}
	alloc := package_allocator(pkg)
	visited: [dynamic]string
	visited.allocator = alloc
	append(&visited, fmt.aprintf("%s.%s", pkg.path, sym.name, allocator = alloc))
	cur_pkg := pkg
	cur_sym := sym
	fallback := Comment_Info{}
	found_final := false
	for _ in 0 ..< 16 {
		rel, name, ok := alias_target_ref(packages, cur_pkg, cur_sym)
		if !ok {
			break
		}
		key := fmt.aprintf("%s.%s", rel, name, allocator = alloc)
		if seen_key(visited[:], key) {
			break
		}
		append(&visited, key)
		next_pkg, pkg_ok := find_package_by_path(packages, rel)
		if !pkg_ok {
			break
		}
		next_sym, sym_ok := find_symbol_in_package(next_pkg, name)
		if !sym_ok {
			break
		}
		if !fallback.has_comment && next_sym.comment.has_comment {
			fallback = next_sym.comment
		}
		cur_pkg = next_pkg
		cur_sym = next_sym
		if next_sym.kind != .Alias {
			found_final = true
			break
		}
	}
	if found_final {
		sym.alias_pkg = cur_pkg
		sym.alias_sym = cur_sym
		sym.alias_note = fallback
		sym.has_alias = true
	}
}

// resolve_aliases follows every alias in the given packages.
resolve_aliases :: proc(packages: []Package_Symbols) {
	for i in 0 ..< len(packages) {
		pkg := &packages[i]
		for j in 0 ..< len(pkg.symbols) {
			resolve_one_alias(packages, pkg, &pkg.symbols[j])
		}
	}
}

// loaded_allocator returns the allocator of the package list in loaded.
loaded_allocator :: proc(loaded: ^Loaded) -> runtime.Allocator {
	return vmem.arena_allocator(&loaded.arena)
}
