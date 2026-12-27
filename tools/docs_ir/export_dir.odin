// Many-small-files site export with stale removal and unchanged skipping.
package docs_ir

import "base:runtime"
import json "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Redirect maps one old address to its new address.
Redirect :: struct {
	from: string,
	to:   string,
}

// Symbol_Ref carries pre-rendered symbol groups JSON for one package.
Symbol_Ref :: struct {
	import_path: string,
	groups_json: string,
}

// Symbol_Search is one symbol search entry for a library search file.
Symbol_Search :: struct {
	library: string,
	title:   string,
	brief:   string,
	path:    string,
}

// Export_Extra_File is one caller-rendered file for the site directory.
Export_Extra_File :: struct {
	rel_path: string,
	content:  string,
}

// Export_Options carries symbol data from the symbol tool into the export.
Export_Options :: struct {
	refs:          []Symbol_Ref,
	symbol_search: []Symbol_Search,
	extra_files:   []Export_Extra_File,
}

// Export_File_Size reports the size of one written file.
Export_File_Size :: struct {
	rel_path: string,
	size:     int,
}

Planned_File :: struct {
	rel_path: string,
	content:  string,
}

MENU_FILE_LIMIT :: 40 * 1024
PAGE_FILE_LIMIT :: 60 * 1024
FILES_LIST_PATH :: "data/files.json"

// collect_redirects returns owned old-to-new pairs sorted by old address.
collect_redirects :: proc(cat: ^Catalog, allocator := context.allocator) -> []Redirect {
	out: [dynamic]Redirect
	out.allocator = allocator
	if cat == nil {
		return out[:]
	}
	clone_pair :: proc(out: ^[dynamic]Redirect, from_text: string, to_text: string, allocator: runtime.Allocator) {
		for existing in out^ {
			if existing.from == from_text && existing.to == to_text {
				return
			}
		}
		from_clone, _ := strings.clone(from_text, allocator)
		to_clone, _ := strings.clone(to_text, allocator)
		append(out, Redirect{from = from_clone, to = to_clone})
	}
	parts: [dynamic]string
	parts.allocator = allocator
	defer delete(parts)
	for lib in cat.libraries {
		append(&parts, lib.id)
	}
	append(&parts, "docs")
	for part_id in parts {
		pages := flat_pages_of_part(cat, part_id, allocator)
		for page in pages {
			if len(page.legacy_path) > 0 {
				to := page_doc_path(&cat.site, page, allocator)
				clone_pair(&out, page.legacy_path, to, allocator)
				delete(to, allocator)
			}
		}
		delete(pages, allocator)
	}
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			from_text := fmt.aprintf("/packages/%s", package_rel_path(pkg), allocator = allocator)
			to_text := package_reference_path(cat, pkg, allocator)
			clone_pair(&out, from_text, to_text, allocator)
			delete(from_text, allocator)
			delete(to_text, allocator)
		}
	}
	slice.sort_by(out[:], proc(a, b: Redirect) -> bool {
		if a.from != b.from {
			return a.from < b.from
		}
		return a.to < b.to
	})
	return out[:]
}

// render_redirects_json renders collect_redirects output as a JSON object.
render_redirects_json :: proc(redirects: []Redirect, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	strings.write_byte(&b, '{')
	for redirect, idx in redirects {
		if idx > 0 {
			strings.write_byte(&b, ',')
		}
		json_write_string(&b, redirect.from)
		strings.write_byte(&b, ':')
		json_write_string(&b, redirect.to)
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

@(private)
free_redirects :: proc(redirects: []Redirect, allocator: runtime.Allocator) {
	for redirect in redirects {
		delete(redirect.from, allocator)
		delete(redirect.to, allocator)
	}
	delete(redirects, allocator)
}

@(private)
rel_is_safe :: proc(rel_path: string) -> bool {
	if len(rel_path) == 0 {
		return false
	}
	if rel_path[0] == '/' || rel_path[0] == '\\' {
		return false
	}
	segment_start := 0
	for i in 0 ..= len(rel_path) {
		if i == len(rel_path) || rel_path[i] == '/' || rel_path[i] == '\\' {
			segment := rel_path[segment_start:i]
			if segment == ".." {
				return false
			}
			segment_start = i + 1
		}
	}
	return true
}

@(private)
free_planned :: proc(planned: ^[dynamic]Planned_File, allocator: runtime.Allocator) {
	for file in planned^ {
		delete(file.rel_path, allocator)
		delete(file.content, allocator)
	}
	delete(planned^)
}

@(private)
add_planned :: proc(planned: ^[dynamic]Planned_File, rel_path: string, content: string) {
	append(planned, Planned_File{rel_path = rel_path, content = content})
}

@(private)
planned_contains :: proc(planned: []Planned_File, rel_path: string) -> bool {
	for file in planned {
		if file.rel_path == rel_path {
			return true
		}
	}
	return false
}

@(private)
read_old_file_list :: proc(site_dir: string, allocator: runtime.Allocator) -> []string {
	out: [dynamic]string
	out.allocator = allocator
	path, jerr := filepath.join({site_dir, "data", "files.json"}, allocator)
	if jerr != nil {
		return out[:]
	}
	defer delete(path, allocator)
	data, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return out[:]
	}
	defer delete(data, allocator)
	value, perr := json.parse_string(string(data), .JSON, true, allocator)
	if perr != nil {
		return out[:]
	}
	defer json.destroy_value(value, allocator)
	if arr, is_arr := value.(json.Array); is_arr {
		for item in arr {
			if text, is_text := item.(json.String); is_text {
				cloned, _ := strings.clone(string(text), allocator)
				append(&out, cloned)
			}
		}
	}
	return out[:]
}

@(private)
free_string_list :: proc(items: []string, allocator: runtime.Allocator) {
	for item in items {
		delete(item, allocator)
	}
	delete(items, allocator)
}

@(private)
render_files_list_json :: proc(planned: []Planned_File, allocator: runtime.Allocator) -> string {
	rels: [dynamic]string
	rels.allocator = allocator
	defer delete(rels)
	for file in planned {
		append(&rels, file.rel_path)
	}
	slice.sort(rels[:])
	b: strings.Builder
	strings.builder_init(&b, allocator)
	strings.write_byte(&b, '[')
	for rel, idx in rels {
		if idx > 0 {
			strings.write_byte(&b, ',')
		}
		json_write_string(&b, rel)
	}
	strings.write_string(&b, "]\n")
	return strings.to_string(b)
}

// top_folders_of_catalog returns sorted unique top folders of libraries and packages.
top_folders_of_catalog :: proc(cat: ^Catalog, allocator: runtime.Allocator) -> []string {
	out: [dynamic]string
	out.allocator = allocator
	if cat == nil {
		return out[:]
	}
	add_top :: proc(out: ^[dynamic]string, top: string, allocator: runtime.Allocator) {
		for existing in out^ {
			if existing == top {
				return
			}
		}
		cloned, _ := strings.clone(top, allocator)
		append(out, cloned)
	}
	for lib in cat.libraries {
		add_top(&out, lib.id, allocator)
	}
	for group in cat.package_groups {
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			rel := package_rel_path(pkg)
			top := rel
			if cut := strings.index_byte(rel, '/'); cut >= 0 {
				top = rel[:cut]
			}
			if len(top) > 0 {
				add_top(&out, top, allocator)
			}
		}
	}
	slice.sort(out[:])
	return out[:]
}

// render_top_llms_txt renders the root llms.txt index of libraries and general pages.
@(private)
render_top_llms_txt :: proc(cat: ^Catalog, allocator: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	fmt.sbprintf(&b, "# %s Docs\n\n", cat.site.name)
	if len(cat.site.tagline) > 0 {
		fmt.sbprintf(&b, "%s\n\n", cat.site.tagline)
	}
	strings.write_string(&b, "## Libraries\n\n")
	for lib in cat.libraries {
		fmt.sbprintf(&b, "- %s (/%s): %s Docs: /%s/docs Symbols: /%s/symbols.txt\n", lib.id, lib.id, lib.tagline, lib.id, lib.id)
	}
	strings.write_string(&b, "\n## Packages\n\n")
	tops := top_folders_of_catalog(cat, allocator)
	for top in tops {
		fmt.sbprintf(&b, "- %s: /%s/symbols.txt\n", top, top)
	}
	free_string_list(tops, allocator)
	strings.write_string(&b, "\n## General docs\n\n")
	pages := flat_pages_of_part(cat, "docs", allocator)
	defer delete(pages, allocator)
	for page in pages {
		path := page_doc_path(&cat.site, page, allocator)
		fmt.sbprintf(&b, "- [%s](%s): %s\n", page.title, path, page.brief)
		delete(path, allocator)
	}
	return strings.to_string(b)
}

// render_library_llms_txt renders one library llms.txt with rules, mistakes and guides.
@(private)
render_library_llms_txt :: proc(cat: ^Catalog, lib: ^Library, allocator: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	fmt.sbprintf(&b, "# %s\n\n", lib.name)
	if len(lib.tagline) > 0 {
		fmt.sbprintf(&b, "%s\n\n", lib.tagline)
	}
	fmt.sbprintf(&b, "Docs: /%s/docs\n", lib.id)
	fmt.sbprintf(&b, "Symbols: /%s/symbols.txt\n", lib.id)
	fmt.sbprintf(&b, "Reference: /%s/docs/reference\n", lib.id)
	strings.write_string(&b, "\n## Rules\n\n")
	pkgs := packages_of_part(cat, lib.id, allocator)
	defer delete(pkgs, allocator)
	for pkg in pkgs {
		if ai, has_ai := pkg.ai.?; has_ai {
			if len(ai.memory) > 0 {
				fmt.sbprintf(&b, "- %s memory: %s\n", pkg.name, ai.memory)
			}
			if len(ai.errors) > 0 {
				fmt.sbprintf(&b, "- %s errors: %s\n", pkg.name, ai.errors)
			}
		}
	}
	strings.write_string(&b, "\n## Common mistakes\n\n")
	for pkg in pkgs {
		if ai, has_ai := pkg.ai.?; has_ai {
			for mistake in ai.mistakes {
				fmt.sbprintf(&b, "- %s: %s\n", pkg.name, mistake)
			}
		}
	}
	strings.write_string(&b, "\n## Guides\n\n")
	pages := flat_pages_of_part(cat, lib.id, allocator)
	defer delete(pages, allocator)
	for page in pages {
		path := page_doc_path(&cat.site, page, allocator)
		fmt.sbprintf(&b, "- [%s](%s): %s\n", page.title, path, page.brief)
		delete(path, allocator)
	}
	return strings.to_string(b)
}

@(private)
size_limit_error :: proc(rel_path: string, limit: int, allocator: runtime.Allocator) -> Load_Error {
	message := fmt.aprintf("export file %s exceeds %d bytes", rel_path, limit, allocator = allocator)
	err := make_load_error(rel_path, 0, 0, message, allocator)
	delete(message, allocator)
	return err
}

@(private)
free_export_sizes_list :: proc(sizes: []Export_File_Size, allocator: runtime.Allocator) {
	for size in sizes {
		delete(size.rel_path, allocator)
	}
	delete(sizes, allocator)
}

@(private)
add_global_files :: proc(cat: ^Catalog, planned: ^[dynamic]Planned_File, parts: []string, allocator: runtime.Allocator) {
	add_planned(planned, clone_arena_string("data/site.json", allocator), render_site_data_json(cat, allocator))
	redirects := collect_redirects(cat, allocator)
	add_planned(planned, clone_arena_string("data/redirects.json", allocator), render_redirects_json(redirects, allocator))
	free_redirects(redirects, allocator)
	{
		b: strings.Builder
		strings.builder_init(&b, allocator)
		strings.write_byte(&b, '[')
		first := true
		for part_id in parts {
			json_write_part_search(&b, cat, part_id, nil, true, &first, allocator)
		}
		strings.write_string(&b, "]\n")
		add_planned(planned, clone_arena_string("data/search.json", allocator), strings.to_string(b))
	}
	add_planned(planned, clone_arena_string("llms.txt", allocator), render_top_llms_txt(cat, allocator))
	add_planned(planned, clone_arena_string("llms-full.txt", allocator), render_llms_full_txt(cat, allocator))
}

@(private)
add_part_files :: proc(
	cat: ^Catalog,
	planned: ^[dynamic]Planned_File,
	part_id: string,
	opts: Export_Options,
	allocator: runtime.Allocator,
) -> Load_Error {
	menu_text := render_menu_json(cat, part_id, allocator)
	menu_rel := fmt.aprintf("data/%s/menu.json", part_id, allocator = allocator)
	if len(menu_text) > MENU_FILE_LIMIT {
		err := size_limit_error(menu_rel, MENU_FILE_LIMIT, allocator)
		delete(menu_text, allocator)
		delete(menu_rel, allocator)
		return err
	}
	add_planned(planned, menu_rel, menu_text)
	pages := flat_pages_of_part(cat, part_id, allocator)
	defer delete(pages, allocator)
	for page, pidx in pages {
		page_text := render_page_json(cat, page, pages, pidx, allocator)
		file_rel := strings.trim_suffix(strings.trim_space(page.file_path), ".yaml")
		if len(file_rel) == 0 {
			file_rel = trim_route_part(page.slug)
		}
		if len(file_rel) == 0 {
			file_rel = trim_route_part(page.key)
		}
		page_rel := fmt.aprintf("data/%s/pages/%s.json", part_id, file_rel, allocator = allocator)
		if len(page_text) > PAGE_FILE_LIMIT {
			err := size_limit_error(page_rel, PAGE_FILE_LIMIT, allocator)
			delete(page_text, allocator)
			delete(page_rel, allocator)
			return err
		}
		add_planned(planned, page_rel, page_text)
	}
	pkgs := packages_of_part(cat, part_id, allocator)
	defer delete(pkgs, allocator)
	for pkg in pkgs {
		dashed_b: strings.Builder
		strings.builder_init(&dashed_b, allocator)
		for ch in package_rel_path(pkg) {
			strings.write_rune(&dashed_b, '-' if ch == '/' else ch)
		}
		dashed := strings.to_string(dashed_b)
		ref_rel := fmt.aprintf("data/%s/reference/%s.json", part_id, dashed, allocator = allocator)
		delete(dashed, allocator)
		add_planned(planned, ref_rel, render_reference_json(cat, pkg, opts.refs, allocator))
	}
	{
		b: strings.Builder
		strings.builder_init(&b, allocator)
		strings.write_byte(&b, '[')
		first := true
		symbols: []Symbol_Search = nil
		if part_id != "docs" {
			symbols = opts.symbol_search
		}
		json_write_part_search(&b, cat, part_id, symbols, false, &first, allocator)
		strings.write_string(&b, "]\n")
		search_rel := fmt.aprintf("data/%s/search.json", part_id, allocator = allocator)
		add_planned(planned, search_rel, strings.to_string(b))
	}
	if part_id != "docs" {
		if lib, ok := find_library(cat, part_id); ok {
			llms_rel := fmt.aprintf("%s/llms.txt", part_id, allocator = allocator)
			add_planned(planned, llms_rel, render_library_llms_txt(cat, lib, allocator))
		}
	}
	return {}
}

@(private)
write_one_planned :: proc(site_dir: string, file: Planned_File, allocator: runtime.Allocator) -> Load_Error {
	full_path, jerr := filepath.join({site_dir, file.rel_path}, allocator)
	if jerr != nil {
		return make_load_error(file.rel_path, 0, 0, "cannot build output file path", allocator)
	}
	defer delete(full_path, allocator)
	_, werr := write_text_if_changed(full_path, file.content, allocator)
	return werr
}

@(private)
write_planned_files :: proc(site_dir: string, planned: []Planned_File, allocator: runtime.Allocator) -> Load_Error {
	old_files := read_old_file_list(site_dir, allocator)
	defer free_string_list(old_files, allocator)
	for file in planned {
		if file.rel_path == FILES_LIST_PATH {
			continue
		}
		if werr := write_one_planned(site_dir, file, allocator); len(werr.message) > 0 {
			return werr
		}
	}
	for old_rel in old_files {
		if planned_contains(planned, old_rel) || !rel_is_safe(old_rel) {
			continue
		}
		full_path, jerr := filepath.join({site_dir, old_rel}, allocator)
		if jerr != nil {
			continue
		}
		if os.exists(full_path) {
			_ = os.remove(full_path)
		}
		delete(full_path, allocator)
	}
	for file in planned {
		if file.rel_path != FILES_LIST_PATH {
			continue
		}
		if werr := write_one_planned(site_dir, file, allocator); len(werr.message) > 0 {
			return werr
		}
	}
	return {}
}

// export_site_dir writes all small site files into site_dir and returns file sizes sorted by size.
export_site_dir :: proc(
	cat: ^Catalog,
	site_dir: string,
	opts: Export_Options,
	allocator := context.allocator,
) -> (Load_Error, []Export_File_Size) {
	if cat == nil {
		return make_load_error(site_dir, 0, 0, "catalog is nil", allocator), nil
	}
	if len(site_dir) == 0 {
		return make_load_error(site_dir, 0, 0, "site directory is empty", allocator), nil
	}
	planned: [dynamic]Planned_File
	planned.allocator = allocator
	parts: [dynamic]string
	parts.allocator = allocator
	defer delete(parts)
	for lib in cat.libraries {
		append(&parts, lib.id)
	}
	append(&parts, "docs")
	add_global_files(cat, &planned, parts[:], allocator)
	for part_id in parts {
		if err := add_part_files(cat, &planned, part_id, opts, allocator); len(err.message) > 0 {
			free_planned(&planned, allocator)
			return err, nil
		}
	}
	for extra in opts.extra_files {
		if !rel_is_safe(extra.rel_path) {
			err := make_load_error(extra.rel_path, 0, 0, "extra export file path is unsafe", allocator)
			free_planned(&planned, allocator)
			return err, nil
		}
		rel_clone, _ := strings.clone(extra.rel_path, allocator)
		content_clone, _ := strings.clone(extra.content, allocator)
		add_planned(&planned, rel_clone, content_clone)
	}
	files_rel := clone_arena_string(FILES_LIST_PATH, allocator)
	files_index := len(planned)
	add_planned(&planned, files_rel, "")
	planned[files_index].content = render_files_list_json(planned[:], allocator)
	sizes: [dynamic]Export_File_Size
	sizes.allocator = allocator
	for file in planned {
		rel_clone, _ := strings.clone(file.rel_path, allocator)
		append(&sizes, Export_File_Size{rel_path = rel_clone, size = len(file.content)})
	}
	slice.sort_by(sizes[:], proc(a, b: Export_File_Size) -> bool {
		if a.size != b.size {
			return a.size > b.size
		}
		return a.rel_path < b.rel_path
	})
	if werr := write_planned_files(site_dir, planned[:], allocator); len(werr.message) > 0 {
		free_export_sizes_list(sizes[:], allocator)
		free_planned(&planned, allocator)
		return werr, nil
	}
	free_planned(&planned, allocator)
	return {}, sizes[:]
}
