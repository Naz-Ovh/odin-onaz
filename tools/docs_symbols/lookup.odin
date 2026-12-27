// Resolve symbol and package queries.
package docs_symbols

import "base:runtime"
import "core:slice"
import "core:strings"

// Found_Symbol pairs one package with one symbol.
Found_Symbol :: struct {
	pkg: ^Package_Symbols,
	sym: ^Symbol,
}

// parse_symbol_query splits a query into an optional package and a symbol name.
parse_symbol_query :: proc(query: string) -> (pkg_query: string, name: string, has_pkg: bool) {
	trimmed := strings.trim_space(query)
	trimmed = strings.trim_prefix(trimmed, "onaz:")
	trimmed = strings.trim_space(trimmed)
	if cut := strings.last_index_byte(trimmed, '.'); cut > 0 && cut < len(trimmed) - 1 {
		return trimmed[:cut], trimmed[cut + 1:], true
	}
	return "", trimmed, false
}

// packages_for_query returns packages matching a package query, best tier first.
packages_for_query :: proc(packages: []Package_Symbols, query: string, alloc: runtime.Allocator) -> []^Package_Symbols {
	trimmed := normalize_package_ref(query)
	if len(trimmed) == 0 {
		return nil
	}
	exact: [dynamic]^Package_Symbols
	exact.allocator = alloc
	for i in 0 ..< len(packages) {
		if packages[i].path == trimmed {
			append(&exact, &packages[i])
		}
	}
	if len(exact) > 0 {
		return exact[:]
	}
	by_base: [dynamic]^Package_Symbols
	by_base.allocator = alloc
	for i in 0 ..< len(packages) {
		if base_of(packages[i].path) == trimmed || packages[i].name == trimmed {
			append(&by_base, &packages[i])
		}
	}
	return by_base[:]
}

@(private)
levenshtein :: proc(a, b: string, alloc: runtime.Allocator) -> int {
	la := len(a)
	lb := len(b)
	if la == 0 {
		return lb
	}
	if lb == 0 {
		return la
	}
	prev := make([]int, lb + 1, alloc)
	curr := make([]int, lb + 1, alloc)
	defer delete(prev, alloc)
	defer delete(curr, alloc)
	for j in 0 ..= lb {
		prev[j] = j
	}
	for i in 1 ..= la {
		curr[0] = i
		for j in 1 ..= lb {
			cost := 0 if a[i - 1] == b[j - 1] else 1
			curr[j] = min3(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
		}
		copy(prev, curr)
	}
	return prev[lb]
}

@(private)
min3 :: proc(a, b, c: int) -> int {
	m := a
	if b < m {
		m = b
	}
	if c < m {
		m = c
	}
	return m
}

@(private)
Near_Candidate :: struct {
	name:      string,
	dist:      int,
	case_same: bool,
	len_diff:  int,
}

@(private)
letter_case_kind :: proc(name: string) -> int {
	if len(name) == 0 {
		return 0
	}
	c := name[0]
	if c >= 'a' && c <= 'z' {
		return 1
	}
	if c >= 'A' && c <= 'Z' {
		return 2
	}
	return 0
}

// near_names_from returns up to five names nearest to query.
near_names_from :: proc(names: []string, query: string, alloc: runtime.Allocator) -> []string {
	candidates: [dynamic]Near_Candidate
	candidates.allocator = alloc
	seen: [dynamic]string
	seen.allocator = alloc
	lower_query, _ := strings.to_lower(query, alloc)
	for name in names {
		if len(name) == 0 {
			continue
		}
		dup := false
		for existing in seen {
			if existing == name {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		append(&seen, name)
		lower_name, _ := strings.to_lower(name, alloc)
		dist := levenshtein(lower_name, lower_query, alloc)
		if dist <= 3 {
			len_diff := len(name) - len(query)
			if len_diff < 0 {
				len_diff = -len_diff
			}
			same_case := letter_case_kind(name) == letter_case_kind(query)
			append(&candidates, Near_Candidate{name = name, dist = dist, case_same = same_case, len_diff = len_diff})
		}
	}
	slice.sort_by(candidates[:], proc(a, b: Near_Candidate) -> bool {
		if a.dist != b.dist {
			return a.dist < b.dist
		}
		if a.case_same != b.case_same {
			return a.case_same
		}
		if a.len_diff != b.len_diff {
			return a.len_diff < b.len_diff
		}
		if len(a.name) != len(b.name) {
			return len(a.name) < len(b.name)
		}
		return a.name < b.name
	})
	count := min(len(candidates), 5)
	out := make([]string, count, alloc)
	for i in 0 ..< count {
		out[i] = candidates[i].name
	}
	return out
}

// near_names_for_package returns near symbol names inside one package.
near_names_for_package :: proc(pkg: ^Package_Symbols, query: string, alloc: runtime.Allocator) -> []string {
	names := make([dynamic]string, alloc)
	names.allocator = alloc
	for sym in pkg.symbols {
		append(&names, sym.name)
	}
	return near_names_from(names[:], query, alloc)
}

// near_names_global returns near symbol names across all packages.
near_names_global :: proc(packages: []Package_Symbols, query: string, alloc: runtime.Allocator) -> []string {
	names: [dynamic]string
	names.allocator = alloc
	for pkg in packages {
		for sym in pkg.symbols {
			append(&names, sym.name)
		}
	}
	return near_names_from(names[:], query, alloc)
}

// resolve_symbol_query finds symbols for a package.name or bare name query.
resolve_symbol_query :: proc(
	packages: []Package_Symbols,
	query: string,
	alloc: runtime.Allocator,
) -> (found: []Found_Symbol, pkg_found: bool, near: []string) {
	pkg_query, name, has_pkg := parse_symbol_query(query)
	if has_pkg {
		pkgs := packages_for_query(packages, pkg_query, alloc)
		if len(pkgs) == 0 {
			return nil, false, nil
		}
		out: [dynamic]Found_Symbol
		out.allocator = alloc
		for pkg in pkgs {
			if sym, ok := find_symbol_in_package(pkg, name); ok {
				append(&out, Found_Symbol{pkg = pkg, sym = sym})
			}
		}
		if len(out) > 0 {
			return out[:], true, nil
		}
		names: [dynamic]string
		names.allocator = alloc
		for pkg in pkgs {
			for sym in pkg.symbols {
				append(&names, sym.name)
			}
		}
		return nil, true, near_names_from(names[:], name, alloc)
	}
	out: [dynamic]Found_Symbol
	out.allocator = alloc
	for i in 0 ..< len(packages) {
		if sym, ok := find_symbol_in_package(&packages[i], name); ok {
			append(&out, Found_Symbol{pkg = &packages[i], sym = sym})
		}
	}
	if len(out) > 0 {
		return out[:], true, nil
	}
	return nil, false, near_names_global(packages, name, alloc)
}

// qualified_name returns package.name for display.
qualified_name :: proc(pkg: ^Package_Symbols, sym: ^Symbol, alloc: runtime.Allocator) -> string {
	prefix := pkg.name
	if len(prefix) == 0 {
		prefix = base_of(pkg.path)
	}
	b: strings.Builder
	strings.builder_init(&b, alloc)
	strings.write_string(&b, prefix)
	strings.write_byte(&b, '.')
	strings.write_string(&b, sym.name)
	return strings.to_string(b)
}
