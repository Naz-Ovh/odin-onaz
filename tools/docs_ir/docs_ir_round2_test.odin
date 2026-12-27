// Tests for public packages only, llms Packages section and reference folders.
package docs_ir

import "core:strings"
import "core:testing"

@(test)
test_round2_public_packages_in_menu_parts :: proc(t: ^testing.T) {
	root, ok := make_library_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog
	ono_pkgs := packages_of_part(cat, "ono", context.allocator)
	testing.expect_value(t, len(ono_pkgs), 1)
	if len(ono_pkgs) == 1 {
		testing.expect_value(t, ono_pkgs[0].import_path, "onaz:ono")
	}
	delete(ono_pkgs, context.allocator)
	docs_pkgs := packages_of_part(cat, "docs", context.allocator)
	testing.expect_value(t, len(docs_pkgs), 1)
	if len(docs_pkgs) == 1 {
		testing.expect_value(t, docs_pkgs[0].import_path, "onaz:net/http")
	}
	delete(docs_pkgs, context.allocator)
	ono_menu := render_menu_json(cat, "ono", context.allocator)
	defer delete(ono_menu, context.allocator)
	testing.expect(t, strings.contains(ono_menu, "\"import\":\"onaz:ono\""))
	testing.expect(t, !strings.contains(ono_menu, "net/http"))
	docs_menu := render_menu_json(cat, "docs", context.allocator)
	defer delete(docs_menu, context.allocator)
	testing.expect(t, strings.contains(docs_menu, "\"import\":\"onaz:net/http\""))
	testing.expect(t, !strings.contains(docs_menu, "\"import\":\"onaz:ono\""))
}

@(test)
test_round2_top_llms_packages_section :: proc(t: ^testing.T) {
	root, ok := make_library_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	text := render_top_llms_txt(&lc.catalog, context.allocator)
	defer delete(text, context.allocator)
	libraries_at := strings.index(text, "## Libraries")
	packages_at := strings.index(text, "## Packages")
	general_at := strings.index(text, "## General docs")
	testing.expect(t, libraries_at >= 0 && packages_at > libraries_at && general_at > packages_at)
	testing.expect(t, strings.contains(text, "- net: /net/symbols.txt\n"))
	testing.expect(t, strings.contains(text, "- ono: /ono/symbols.txt\n"))
}

@(test)
test_round2_llms_txt_lists_top_symbol_files :: proc(t: ^testing.T) {
	packages := [2]Package_Spec{
		{import_path = "onaz:ono", name = "ono", path = "lib/ono", brief = "Web."},
		{import_path = "onaz:net/http", name = "http", path = "lib/net/http", brief = "HTTP."},
	}
	groups := [1]Package_Group{{id = "web", title = "Web", packages = packages[:]}}
	libraries := [1]Library{{id = "ono", name = "ono", tagline = "Web framework."}}
	cat := Catalog{site = valid_test_site(), libraries = libraries[:], package_groups = groups[:]}
	text := render_llms_txt(&cat, context.allocator)
	defer delete(text, context.allocator)
	testing.expect(t, strings.contains(text, "- net: /net/symbols.txt\n"))
	testing.expect(t, strings.contains(text, "- ono: /ono/symbols.txt\n"))
}

@(test)
test_round2_site_only_package_is_listed :: proc(t: ^testing.T) {
	root, ok := make_library_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	site_yaml := `
id: ono
name: ono
tagline: "Web framework for Odin."
accent: orange
packages: [onaz:ono, onaz:ono/extra]
landing:
  headline: "HTTP apps."
  text: "Register routes on an app."
  code: "package main"
menu:
  - title: Start
    pages: [start]
  - title: Guides
    pages: [guides/routing]
`
	testing.expect(t, write_file_under(root, "ono/site.yaml", site_yaml))
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	expect_valid_catalog(t, &lc.catalog)
	ono_pkgs := packages_of_part(&lc.catalog, "ono", context.allocator)
	testing.expect_value(t, len(ono_pkgs), 2)
	if len(ono_pkgs) == 2 {
		testing.expect_value(t, ono_pkgs[1].import_path, "onaz:ono/extra")
		testing.expect_value(t, ono_pkgs[1].path, "lib/ono/extra")
		testing.expect_value(t, ono_pkgs[1].name, "extra")
	}
	delete(ono_pkgs, context.allocator)
	menu := render_menu_json(&lc.catalog, "ono", context.allocator)
	defer delete(menu, context.allocator)
	testing.expect(t, strings.contains(menu, "\"import\":\"onaz:ono/extra\""))
	testing.expect(t, strings.contains(menu, "\"path\":\"lib/ono/extra\""))
}

@(test)
test_round2_reference_folder_files_are_not_pages :: proc(t: ^testing.T) {
	root, ok := make_library_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	ref_yaml := "package: onaz:ono\ninternal: [helper]\n"
	testing.expect(t, write_file_under(root, "ono/reference.yaml", ref_yaml))
	testing.expect(t, write_file_under(root, "ono/reference/ono.yaml", ref_yaml))
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	testing.expect_value(t, len(lc.catalog.unlisted_library_files), 0)
	expect_valid_catalog(t, &lc.catalog)
}
