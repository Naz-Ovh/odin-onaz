// Per-page and per-package JSON renderers for the small site files.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
collect_flat_into :: proc(pages: []Page, out: ^[dynamic]^Page, depth: int) {
	if depth > 64 {
		return
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		append(out, page)
		if len(page.children) > 0 {
			collect_flat_into(page.children, out, depth + 1)
		}
	}
}

// flat_pages_of_part returns the pages of one part in menu order.
@(private)
flat_pages_of_part :: proc(cat: ^Catalog, part_id: string, allocator: runtime.Allocator) -> []^Page {
	out: [dynamic]^Page
	out.allocator = allocator
	if cat == nil {
		return out[:]
	}
	if part_id == "docs" {
		for si in 0 ..< len(cat.sections) {
			collect_flat_into(cat.sections[si].pages, &out, 0)
		}
		return out[:]
	}
	if lib, ok := find_library(cat, part_id); ok {
		for si in 0 ..< len(lib.sections) {
			collect_flat_into(lib.sections[si].pages, &out, 0)
		}
	}
	return out[:]
}

// packages_of_part returns the catalog packages of one part in display order.
@(private)
packages_of_part :: proc(cat: ^Catalog, part_id: string, allocator: runtime.Allocator) -> []^Package_Spec {
	out: [dynamic]^Package_Spec
	out.allocator = allocator
	if cat == nil {
		return out[:]
	}
	if part_id == "docs" {
		for gi in 0 ..< len(cat.package_groups) {
			group := &cat.package_groups[gi]
			for pi in 0 ..< len(group.packages) {
				pkg := &group.packages[pi]
				if package_library_id(cat, pkg.import_path) == "docs" {
					append(&out, pkg)
				}
			}
		}
		return out[:]
	}
	if lib, ok := find_library(cat, part_id); ok {
		if len(lib.site_packages) > 0 {
			for pi in 0 ..< len(lib.site_packages) {
				append(&out, &lib.site_packages[pi])
			}
			return out[:]
		}
		for imported in lib.packages {
			if pkg, _, found := find_package(cat, imported); found {
				append(&out, pkg)
			}
		}
	}
	return out[:]
}

@(private)
json_write_page_ref :: proc(b: ^strings.Builder, cat: ^Catalog, page: ^Page, allocator: runtime.Allocator) {
	path := page_doc_path(&cat.site, page, allocator)
	strings.write_string(b, "{\"title\":")
	json_write_string(b, page.title)
	strings.write_string(b, ",\"path\":")
	json_write_string(b, path)
	strings.write_byte(b, '}')
	delete(path, allocator)
}

// render_page_json renders one page file with prev, next and resolved see links.
@(private)
render_page_json :: proc(cat: ^Catalog, page: ^Page, flat: []^Page, index: int, allocator: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	path := page_doc_path(&cat.site, page, allocator)
	strings.write_string(&b, "{\"title\":")
	json_write_string(&b, page.title)
	strings.write_string(&b, ",\"brief\":")
	json_write_string(&b, page.brief)
	strings.write_string(&b, ",\"path\":")
	json_write_string(&b, path)
	strings.write_string(&b, ",\"source\":")
	json_write_string(&b, page.source)
	strings.write_string(&b, ",\"section\":")
	json_write_string(&b, page.section)
	strings.write_string(&b, ",\"blocks\":[")
	json_write_blocks(&b, cat, page.blocks, allocator, 0)
	strings.write_string(&b, "],\"toc\":[")
	first_toc := true
	json_write_toc_blocks(&b, page.blocks, allocator, &first_toc, 0)
	strings.write_string(&b, "],\"prev\":")
	if index > 0 && index <= len(flat) {
		json_write_page_ref(&b, cat, flat[index - 1], allocator)
	} else {
		strings.write_string(&b, "null")
	}
	strings.write_string(&b, ",\"next\":")
	if index >= 0 && index + 1 < len(flat) {
		json_write_page_ref(&b, cat, flat[index + 1], allocator)
	} else {
		strings.write_string(&b, "null")
	}
	strings.write_string(&b, ",\"see\":[")
	see_first := true
	for target in page.see {
		if linked, ok := find_page(cat, target); ok {
			if !see_first {
				strings.write_byte(&b, ',')
			}
			see_first = false
			json_write_page_ref(&b, cat, linked, allocator)
		}
	}
	strings.write_string(&b, "]}\n")
	delete(path, allocator)
	return strings.to_string(b)
}

// render_reference_json renders one package reference file.
@(private)
render_reference_json :: proc(cat: ^Catalog, pkg: ^Package_Spec, refs: []Symbol_Ref, allocator: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	strings.write_string(&b, "{\"title\":")
	json_write_string(&b, pkg.name)
	strings.write_string(&b, ",\"brief\":")
	json_write_string(&b, pkg.brief)
	strings.write_string(&b, ",\"import\":")
	json_write_string(&b, pkg.import_path)
	strings.write_string(&b, ",\"path\":")
	json_write_string(&b, pkg.path)
	strings.write_string(&b, ",\"highlights\":")
	json_write_string_array(&b, pkg.highlights)
	strings.write_string(&b, ",\"platforms\":")
	json_write_string_array(&b, pkg.platforms)
	strings.write_string(&b, ",\"groups\":")
	groups_json := ""
	for ref in refs {
		if ref.import_path == pkg.import_path {
			groups_json = ref.groups_json
			break
		}
	}
	if len(groups_json) > 0 {
		strings.write_string(&b, groups_json)
	} else {
		strings.write_string(&b, "[]")
	}
	strings.write_string(&b, ",\"ai\":")
	if ai, has_ai := pkg.ai.?; has_ai {
		json_write_ai_guide(&b, ai)
	} else {
		strings.write_string(&b, "null")
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

@(private)
json_write_menu_items :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	pages: []Page,
	allocator: runtime.Allocator,
	depth: int,
) {
	if depth > 64 {
		return
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		if pi > 0 {
			strings.write_byte(b, ',')
		}
		path := page_doc_path(&cat.site, page, allocator)
		strings.write_string(b, "{\"title\":")
		json_write_string(b, page.title)
		strings.write_string(b, ",\"path\":")
		json_write_string(b, path)
		strings.write_string(b, ",\"items\":[")
		json_write_menu_items(b, cat, page.children, allocator, depth + 1)
		strings.write_string(b, "]}")
		delete(path, allocator)
	}
}

@(private)
json_write_landing :: proc(b: ^strings.Builder, landing: ^Library_Landing) {
	strings.write_string(b, "{\"headline\":")
	json_write_string(b, landing.headline)
	strings.write_string(b, ",\"text\":")
	json_write_string(b, landing.text)
	strings.write_string(b, ",\"code\":")
	json_write_string(b, landing.code)
	strings.write_string(b, ",\"numbers\":[")
	for number, idx in landing.numbers {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"label\":")
		json_write_string(b, number.label)
		strings.write_string(b, ",\"value\":")
		json_write_string(b, number.value)
		strings.write_string(b, ",\"note\":")
		json_write_string(b, number.note)
		strings.write_byte(b, '}')
	}
	strings.write_string(b, "],\"drawing\":")
	json_write_string(b, landing.drawing)
	strings.write_string(b, ",\"does\":")
	json_write_string_array(b, landing.does)
	strings.write_string(b, ",\"does_not\":")
	json_write_string_array(b, landing.does_not)
	strings.write_byte(b, '}')
}

// render_menu_json renders the menu file of one part.
@(private)
render_menu_json :: proc(cat: ^Catalog, part_id: string, allocator: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	lib: ^Library
	if part_id != "docs" {
		if found, ok := find_library(cat, part_id); ok {
			lib = found
		}
	}
	strings.write_string(&b, "{\"id\":")
	json_write_string(&b, part_id)
	strings.write_string(&b, ",\"name\":")
	if lib != nil {
		json_write_string(&b, lib.name)
	} else {
		json_write_string(&b, cat.site.name)
	}
	strings.write_string(&b, ",\"tagline\":")
	if lib != nil {
		json_write_string(&b, lib.tagline)
	} else {
		json_write_string(&b, cat.site.tagline)
	}
	strings.write_string(&b, ",\"accent\":")
	if lib != nil {
		json_write_string(&b, lib.accent)
	} else {
		json_write_string(&b, "")
	}
	strings.write_string(&b, ",\"landing\":")
	if lib != nil {
		json_write_landing(&b, &lib.landing)
	} else {
		strings.write_string(&b, "null")
	}
	strings.write_string(&b, ",\"menu\":[")
	sections: []Section
	if lib != nil {
		sections = lib.sections
	} else {
		sections = cat.sections
	}
	for section, sidx in sections {
		if sidx > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, "{\"title\":")
		json_write_string(&b, section.title)
		strings.write_string(&b, ",\"items\":[")
		json_write_menu_items(&b, cat, section.pages, allocator, 0)
		strings.write_string(&b, "]}")
	}
	strings.write_string(&b, "],\"packages\":[")
	pkgs := packages_of_part(cat, part_id, allocator)
	defer delete(pkgs, allocator)
	for pkg, pidx in pkgs {
		if pidx > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, "{\"import\":")
		json_write_string(&b, pkg.import_path)
		strings.write_string(&b, ",\"path\":")
		json_write_string(&b, pkg.path)
		strings.write_string(&b, ",\"title\":")
		json_write_string(&b, pkg.name)
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, "]}\n")
	return strings.to_string(b)
}

@(private)
json_write_search_short :: proc(
	b: ^strings.Builder,
	title: string,
	brief: string,
	path: string,
	kind: string,
	library_id: string,
	first: ^bool,
) {
	if !first^ {
		strings.write_byte(b, ',')
	}
	first^ = false
	strings.write_string(b, "{\"t\":")
	json_write_string(b, title)
	strings.write_string(b, ",\"b\":")
	json_write_string(b, brief)
	strings.write_string(b, ",\"p\":")
	json_write_string(b, path)
	strings.write_string(b, ",\"k\":")
	json_write_string(b, kind)
	if len(library_id) > 0 {
		strings.write_string(b, ",\"l\":")
		json_write_string(b, library_id)
	}
	strings.write_byte(b, '}')
}

@(private)
json_write_part_search :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	part_id: string,
	with_symbols: []Symbol_Search,
	include_library: bool,
	first: ^bool,
	allocator: runtime.Allocator,
) {
	pages := flat_pages_of_part(cat, part_id, allocator)
	defer delete(pages, allocator)
	for page in pages {
		path := page_doc_path(&cat.site, page, allocator)
		lib_field := part_id if include_library else ""
		json_write_search_short(b, page.title, page.brief, path, "page", lib_field, first)
		delete(path, allocator)
	}
	pkgs := packages_of_part(cat, part_id, allocator)
	defer delete(pkgs, allocator)
	for pkg in pkgs {
		path := package_reference_path(cat, pkg, allocator)
		lib_field := part_id if include_library else ""
		json_write_search_short(b, pkg.name, pkg.brief, path, "package", lib_field, first)
		delete(path, allocator)
	}
	if len(with_symbols) > 0 {
		for entry in with_symbols {
			if entry.library != part_id {
				continue
			}
			lib_field := part_id if include_library else ""
			json_write_search_short(b, entry.title, entry.brief, entry.path, "symbol", lib_field, first)
		}
	}
}

// render_site_data_json renders data/site.json with the library list.
@(private)
render_site_data_json :: proc(cat: ^Catalog, allocator: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	strings.write_string(&b, "{\"site\":")
	json_write_site(&b, &cat.site)
	strings.write_string(&b, ",\"libraries\":[")
	for lib, idx in cat.libraries {
		if idx > 0 {
			strings.write_byte(&b, ',')
		}
		home := fmt.aprintf("/%s", lib.id, allocator = allocator)
		docs := fmt.aprintf("/%s/docs", lib.id, allocator = allocator)
		strings.write_string(&b, "{\"id\":")
		json_write_string(&b, lib.id)
		strings.write_string(&b, ",\"name\":")
		json_write_string(&b, lib.name)
		strings.write_string(&b, ",\"tagline\":")
		json_write_string(&b, lib.tagline)
		strings.write_string(&b, ",\"accent\":")
		json_write_string(&b, lib.accent)
		strings.write_string(&b, ",\"home\":")
		json_write_string(&b, home)
		strings.write_string(&b, ",\"docs\":")
		json_write_string(&b, docs)
		strings.write_byte(&b, '}')
		delete(home, allocator)
		delete(docs, allocator)
	}
	strings.write_string(&b, "]}\n")
	return strings.to_string(b)
}
