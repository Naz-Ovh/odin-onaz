// Library, menu file, and page path validation for the catalog.
package docs_ir

import "base:runtime"
import "core:strings"

@(private)
accent_is_known :: proc(accent: string) -> bool {
	switch accent {
	case "orange", "blue", "violet", "green", "teal", "amber":
		return true
	}
	return false
}

@(private)
validate_libraries :: proc(cat: ^Catalog, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	seen_ids: [dynamic]string
	seen_ids.allocator = allocator
	defer delete(seen_ids)
	seen_packages: [dynamic]string
	seen_packages.allocator = allocator
	defer delete(seen_packages)
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		if len(lib.id) == 0 {
			add_issuef(issues, allocator, "library %d is missing id", li)
		} else if list_contains_string(seen_ids[:], lib.id) {
			add_issuef(issues, allocator, "duplicate library id %q", lib.id)
		} else {
			append(&seen_ids, lib.id)
		}
		if len(lib.name) == 0 {
			add_issuef(issues, allocator, "library %q is missing name", lib.id)
		}
		if len(lib.tagline) == 0 {
			add_issuef(issues, allocator, "library %q is missing tagline", lib.id)
		}
		if len(lib.accent) == 0 {
			add_issuef(issues, allocator, "library %q is missing accent", lib.id)
		} else if !accent_is_known(lib.accent) {
			add_issuef(issues, allocator, "library %q has unknown accent %q", lib.id, lib.accent)
		}
		if len(lib.landing.headline) == 0 {
			add_issuef(issues, allocator, "library %q landing is missing headline", lib.id)
		}
		if len(lib.landing.code) == 0 {
			add_issuef(issues, allocator, "library %q landing is missing code", lib.id)
		}
		for owned in lib.packages {
			if _, _, found := find_package(cat, owned); !found {
				rel := strings.trim_prefix(owned, "onaz:")
				top := rel
				if cut := strings.index_byte(rel, '/'); cut >= 0 {
					top = rel[:cut]
				}
				in_site := false
				for site_pkg in lib.site_packages {
					if site_pkg.import_path == owned {
						in_site = true
					}
				}
				if !in_site && top != lib.id {
					add_issuef(issues, allocator, "library %q lists unknown package %q", lib.id, owned)
				}
			}
			if list_contains_string(seen_packages[:], owned) {
				add_issuef(issues, allocator, "duplicate library package %q", owned)
			} else {
				append(&seen_packages, owned)
			}
		}
	}
	for file in cat.missing_menu_files {
		add_issuef(issues, allocator, "menu entry %q has no file", file)
	}
	for file in cat.unlisted_library_files {
		add_issuef(issues, allocator, "page file %q is not in any menu", file)
	}
}

@(private)
validate_duplicate_paths :: proc(cat: ^Catalog, pages: []^Page, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	for i in 0 ..< len(pages) {
		path_i := page_doc_path(&cat.site, pages[i], allocator)
		for j in i + 1 ..< len(pages) {
			path_j := page_doc_path(&cat.site, pages[j], allocator)
			if path_i == path_j && len(path_i) > 0 {
				add_issuef(issues, allocator, "duplicate page path %q", path_i)
			}
			delete(path_j, allocator)
		}
		delete(path_i, allocator)
	}
}
