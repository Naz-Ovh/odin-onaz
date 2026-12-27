// Library folder loading, validation, address and export tests.
package docs_ir

import json "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

TEST_LIB_INDEX_YAML :: `
site:
  name: "Onaz Docs"
  tagline: "Pure Odin manuals"
  base_url: "https://example.test"
  docs_base_path: "/docs"
  repo_url: "https://example.test/repo"
  license: "MIT"
libraries: [ono]
sections:
  - id: guide
    folder: guide
    title: "Guide"
    pages: [general1]
package_groups: [web]
`

TEST_LIB_GENERAL_YAML :: `
key: general1
title: "General Page"
brief: "A general page."
blocks:
  - p: "General body."
`

TEST_LIB_SITE_YAML :: `
id: ono
name: ono
tagline: "Web framework for Odin."
accent: orange
packages: [onaz:ono]
landing:
  headline: "HTTP apps."
  text: "Register routes on an app."
  code: |
    package main
    import "core:fmt"
    main :: proc() {
    	fmt.println(1)
    }
  does: ["Routes requests."]
  does_not: ["It does not render a UI."]
menu:
  - title: Start
    pages: [start]
  - title: Guides
    pages: [guides/routing]
`

TEST_LIB_SITE_MISSING_YAML :: `
id: ono
name: ono
tagline: "Web framework for Odin."
accent: orange
packages: [onaz:ono]
landing:
  headline: "HTTP apps."
  text: "Register routes on an app."
  code: "package main"
menu:
  - title: Guides
    pages: [guides/routing, guides/missing]
`

TEST_LIB_START_YAML :: `
key: ono-start
title: "Start"
brief: "Start here."
blocks:
  - p: "Start body."
`

TEST_LIB_ROUTING_YAML :: `
key: web-ono
slug: web/ono
title: "Routing"
brief: "Route requests."
legacy_path: /docs/guides/web/ono
see: [ono-start]
blocks:
  - h2: "Routing"
  - p: "Routing body."
`

TEST_LIB_EXTRA_YAML :: `
key: extra-page
title: "Extra"
brief: "Not in the menu."
blocks:
  - p: "Extra body."
`

TEST_LIB_GROUP_YAML :: `
id: web
title: "Web"
description: "Web packages."
packages:
  - "onaz:ono"
  - "onaz:net/http"
`

TEST_LIB_ONO_PACKAGE_YAML :: `
import: "onaz:ono"
name: "ono"
path: "lib/ono"
brief: "Web framework."
platforms: [linux]
ai:
  purpose: "Example ono package."
  use_when: "When testing documentation fixtures."
  not_when: "Never for production code."
  memory: "Caller owns the app."
  errors: "Errors are returned by value."
  example_runs: false
  example: |
    package main

    main :: proc() {}
  mistakes:
    - "Wrong habit -> right way."
    - "Other wrong habit -> other right way."
`

TEST_LIB_HTTP_PACKAGE_YAML :: `
import: "onaz:net/http"
name: "http"
path: "lib/net/http"
brief: "HTTP packages."
platforms: [linux]
ai:
  purpose: "Example http package."
  use_when: "When testing documentation fixtures."
  not_when: "Never for production code."
  memory: "Caller owns the buffers."
  errors: "Errors are returned by value."
  example_runs: false
  example: |
    package main

    main :: proc() {}
  mistakes:
    - "Wrong habit -> right way."
    - "Other wrong habit -> other right way."
`

@(private)
make_library_fixture :: proc(t: ^testing.T) -> (string, bool) {
	root, ok := new_temp_root(t, "library fixture")
	if !ok {
		return "", false
	}
	files_ok := write_file_under(root, "index.yaml", TEST_LIB_INDEX_YAML)
	files_ok = files_ok && write_file_under(root, "pages/general1.yaml", TEST_LIB_GENERAL_YAML)
	files_ok = files_ok && write_file_under(root, "ono/site.yaml", TEST_LIB_SITE_YAML)
	files_ok = files_ok && write_file_under(root, "ono/start.yaml", TEST_LIB_START_YAML)
	files_ok = files_ok && write_file_under(root, "ono/guides/routing.yaml", TEST_LIB_ROUTING_YAML)
	files_ok = files_ok && write_file_under(root, "packages/groups/web.yaml", TEST_LIB_GROUP_YAML)
	files_ok = files_ok && write_file_under(root, "packages/ono.yaml", TEST_LIB_ONO_PACKAGE_YAML)
	files_ok = files_ok && write_file_under(root, "packages/net/http.yaml", TEST_LIB_HTTP_PACKAGE_YAML)
	if !files_ok {
		testing.expect(t, false, "library fixture files could not be written")
		cleanup_temp_root(root)
		return "", false
	}
	return root, true
}

@(test)
test_library_load_and_paths :: proc(t: ^testing.T) {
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
	testing.expect_value(t, len(cat.libraries), 1)
	lib := &cat.libraries[0]
	testing.expect_value(t, lib.id, "ono")
	testing.expect_value(t, lib.accent, "orange")
	testing.expect_value(t, lib.tagline, "Web framework for Odin.")
	testing.expect(t, strings.contains(lib.landing.code, "package main"))
	testing.expect(t, strings.contains(lib.landing.code, "\t"))
	testing.expect_value(t, len(lib.sections), 2)
	routing, routing_ok := find_page(cat, "web-ono")
	testing.expect(t, routing_ok)
	if routing != nil {
		path := page_doc_path(&cat.site, routing, context.allocator)
		testing.expect_value(t, path, "/ono/docs/guides/routing")
		delete(path, context.allocator)
		testing.expect(t, strings.has_suffix(routing.source, "ono/guides/routing.yaml"))
		testing.expect_value(t, routing.library, "ono")
		testing.expect_value(t, routing.section, "Guides")
		testing.expect_value(t, routing.file_path, "guides/routing")
	}
	general, general_ok := find_page(cat, "general1")
	testing.expect(t, general_ok)
	if general != nil {
		path := page_doc_path(&cat.site, general, context.allocator)
		testing.expect_value(t, path, "/docs/guide/general1")
		delete(path, context.allocator)
	}
	ono_pkg, _, pkg_found := find_package(cat, "onaz:ono")
	testing.expect(t, pkg_found)
	if ono_pkg != nil {
		ref := package_reference_path(cat, ono_pkg, context.allocator)
		testing.expect_value(t, ref, "/ono/docs/reference/ono")
		delete(ref, context.allocator)
		testing.expect_value(t, package_library_id(cat, "onaz:ono"), "ono")
	}
	http_pkg, _, http_found := find_package(cat, "onaz:net/http")
	testing.expect(t, http_found)
	if http_pkg != nil {
		ref := package_reference_path(cat, http_pkg, context.allocator)
		testing.expect_value(t, ref, "/docs/reference/net/http")
		delete(ref, context.allocator)
		testing.expect_value(t, package_library_id(cat, "onaz:net/http"), "docs")
	}
	expect_valid_catalog(t, cat)
}

@(test)
test_library_index_shows_libraries :: proc(t: ^testing.T) {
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
	text := render_index(&lc.catalog, context.allocator)
	defer delete(text, context.allocator)
	testing.expect(t, strings.contains(text, "## Libraries"))
	testing.expect(t, strings.contains(text, "Web framework for Odin."))
	testing.expect(t, strings.contains(text, "- Routing [web-ono]: Route requests."))
}

@(test)
test_library_menu_missing_file_is_error :: proc(t: ^testing.T) {
	root, ok := make_library_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	testing.expect(t, write_file_under(root, "ono/site.yaml", TEST_LIB_SITE_MISSING_YAML))
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	testing.expect_value(t, len(lc.catalog.missing_menu_files), 1)
	expect_invalid_catalog(t, &lc.catalog, "has no file")
}

@(test)
test_library_unlisted_file_is_error :: proc(t: ^testing.T) {
	root, ok := make_library_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	testing.expect(t, write_file_under(root, "ono/guides/extra.yaml", TEST_LIB_EXTRA_YAML))
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	testing.expect_value(t, len(lc.catalog.unlisted_library_files), 1)
	expect_invalid_catalog(t, &lc.catalog, "is not in any menu")
}

@(test)
test_library_unknown_accent_is_error :: proc(t: ^testing.T) {
	blocks := [1]Block{Paragraph_Block{text = "Body."}}
	pages := [1]Page{{key = "p1", slug = "p1", title = "Page", brief = "Brief.", library = "ono", file_path = "guides/p1", blocks = blocks[:] }}
	sections := [1]Section{{id = "ono-guides", title = "Guides", pages = pages[:]}}
	libraries := [1]Library{
		{
			id = "ono",
			name = "ono",
			tagline = "Web framework for Odin.",
			accent = "pink",
			landing = Library_Landing{headline = "HTTP apps.", code = "package main"},
			sections = sections[:],
		},
	}
	cat := Catalog{site = valid_test_site(), libraries = libraries[:]}
	expect_invalid_catalog(t, &cat, "unknown accent")
}

@(test)
test_library_unknown_package_is_error :: proc(t: ^testing.T) {
	blocks := [1]Block{Paragraph_Block{text = "Body."}}
	pages := [1]Page{{key = "p1", slug = "p1", title = "Page", brief = "Brief.", library = "ono", file_path = "guides/p1", blocks = blocks[:] }}
	pkgs := [1]string{"onaz:ghost/pkg"}
	sections := [1]Section{{id = "ono-guides", title = "Guides", pages = pages[:]}}
	libraries := [1]Library{
		{
			id = "ono",
			name = "ono",
			tagline = "Web framework for Odin.",
			accent = "orange",
			packages = pkgs[:],
			landing = Library_Landing{headline = "HTTP apps.", code = "package main"},
			sections = sections[:],
		},
	}
	cat := Catalog{site = valid_test_site(), libraries = libraries[:]}
	expect_invalid_catalog(t, &cat, "unknown package")
}

@(test)
test_library_duplicate_path_is_error :: proc(t: ^testing.T) {
	blocks := [1]Block{Paragraph_Block{text = "Body."}}
	pages := [2]Page{
		{key = "p1", slug = "p1", title = "Page", brief = "Brief.", library = "ono", file_path = "guides/x", blocks = blocks[:] },
		{key = "p2", slug = "p2", title = "Page 2", brief = "Brief 2.", library = "ono", file_path = "guides/x", blocks = blocks[:] },
	}
	sections := [1]Section{{id = "ono-guides", title = "Guides", pages = pages[:]}}
	libraries := [1]Library{
		{
			id = "ono",
			name = "ono",
			tagline = "Web framework for Odin.",
			accent = "orange",
			landing = Library_Landing{headline = "HTTP apps.", code = "package main"},
			sections = sections[:],
		},
	}
	cat := Catalog{site = valid_test_site(), libraries = libraries[:]}
	expect_invalid_catalog(t, &cat, "duplicate page path")
}

@(private)
path_exists_in_exports :: proc(cat: ^Catalog, target: string, allocator := context.allocator) -> bool {
	parts := [2]string{"ono", "docs"}
	for part_id in parts {
		pages := flat_pages_of_part(cat, part_id, allocator)
		for page in pages {
			path := page_doc_path(&cat.site, page, allocator)
			found := path == target
			delete(path, allocator)
			if found {
				delete(pages, allocator)
				return true
			}
		}
		delete(pages, allocator)
		pkgs := packages_of_part(cat, part_id, allocator)
		for pkg in pkgs {
			path := package_reference_path(cat, pkg, allocator)
			found := path == target
			delete(path, allocator)
			if found {
				delete(pkgs, allocator)
				return true
			}
		}
		delete(pkgs, allocator)
	}
	return false
}

@(test)
test_library_redirects_targets_exist :: proc(t: ^testing.T) {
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
	redirects := collect_redirects(cat, context.allocator)
	defer free_redirects(redirects, context.allocator)
	testing.expect_value(t, len(redirects), 3)
	for redirect in redirects {
		testing.expect(t, path_exists_in_exports(cat, redirect.to), "redirect target must exist")
	}
	for i in 0 ..< len(redirects) {
		for j in i + 1 ..< len(redirects) {
			testing.expect(t, redirects[i].from != redirects[j].from, "redirect source must be unique")
		}
	}
	found_page := false
	found_pkg := false
	for redirect in redirects {
		if redirect.from == "/docs/guides/web/ono" && redirect.to == "/ono/docs/guides/routing" {
			found_page = true
		}
		if redirect.from == "/packages/ono" && redirect.to == "/ono/docs/reference/ono" {
			found_pkg = true
		}
		if redirect.from == "/packages/net/http" && redirect.to == "/docs/reference/net/http" {
			found_pkg = true
		}
	}
	testing.expect(t, found_page)
	testing.expect(t, found_pkg)
}

@(private)
parse_exported_json :: proc(t: ^testing.T, path: string) -> json.Value {
	data, rerr := os.read_entire_file_from_path(path, context.allocator)
	testing.expect(t, rerr == nil)
	if rerr != nil {
		return nil
	}
	defer delete(data, context.allocator)
	value, perr := json.parse_string(string(data), .JSON, true, context.allocator)
	testing.expectf(t, perr == nil, "exported JSON did not parse: %s", path)
	return value
}

@(private)
exported_path :: proc(t: ^testing.T, root: string, rel: string) -> string {
	path, jerr := filepath.join({root, rel}, context.allocator)
	testing.expect(t, jerr == nil)
	return path
}

@(test)
test_library_export_small_files :: proc(t: ^testing.T) {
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
	dist, dok := new_temp_root(t, "library export")
	if !dok {
		return
	}
	defer cleanup_temp_root(dist)
	refs := [1]Symbol_Ref{
		{
			import_path = "onaz:ono",
			groups_json = `[{"id":"main","title":"Main","symbols":[{"name":"get"}]}]`,
		},
	}
	symbols := [1]Symbol_Search{
		{library = "ono", title = "ono.get", brief = "Registers a GET route.", path = "/ono/docs/reference/ono"},
	}
	extras := [1]Export_Extra_File{
		{rel_path = "ono/symbols.txt", content = "# ono symbols\n"},
	}
	opts := Export_Options{refs = refs[:], symbol_search = symbols[:], extra_files = extras[:]}
	export_err, sizes := export_site_dir(cat, dist, opts, context.allocator)
	if len(export_err.message) > 0 {
		testing.expectf(t, false, "export_site_dir failed: %s", export_err.message)
		load_error_destroy(&export_err, context.allocator)
		return
	}
	defer {
		for size in sizes {
			delete(size.rel_path, context.allocator)
		}
		delete(sizes, context.allocator)
	}
	export_rels := [16]string{
		"data/site.json",
		"data/redirects.json",
		"data/search.json",
		"data/ono/menu.json",
		"data/docs/menu.json",
		"data/ono/pages/start.json",
		"data/ono/pages/guides/routing.json",
		"data/docs/pages/general1.json",
		"data/ono/reference/ono.json",
		"data/docs/reference/net-http.json",
		"data/ono/search.json",
		"data/docs/search.json",
		"llms.txt",
		"ono/llms.txt",
		"ono/symbols.txt",
		"data/files.json",
	}
	for rel in export_rels {
		path := exported_path(t, dist, rel)
		testing.expectf(t, os.exists(path), "export file missing: %s", rel)
		delete(path, context.allocator)
	}
	site_path := exported_path(t, dist, "data/site.json")
	site_value := parse_exported_json(t, site_path)
	delete(site_path, context.allocator)
	if site_value != nil {
		defer json.destroy_value(site_value, context.allocator)
		libraries := jarr(jobj(site_value)["libraries"])
		testing.expect_value(t, len(libraries), 1)
		lib_obj := jobj(libraries[0])
		testing.expect_value(t, jstr(lib_obj["home"]), "/ono")
		testing.expect_value(t, jstr(lib_obj["docs"]), "/ono/docs")
		testing.expect_value(t, jstr(lib_obj["accent"]), "orange")
	}
	routing_path := exported_path(t, dist, "data/ono/pages/guides/routing.json")
	routing_value := parse_exported_json(t, routing_path)
	delete(routing_path, context.allocator)
	if routing_value != nil {
		defer json.destroy_value(routing_value, context.allocator)
		routing_obj := jobj(routing_value)
		testing.expect_value(t, jstr(routing_obj["path"]), "/ono/docs/guides/routing")
		testing.expect(t, strings.has_suffix(jstr(routing_obj["source"]), "ono/guides/routing.yaml"))
		testing.expect_value(t, jstr(routing_obj["section"]), "Guides")
		prev_obj := jobj(routing_obj["prev"])
		testing.expect_value(t, jstr(prev_obj["title"]), "Start")
		testing.expect_value(t, jstr(prev_obj["path"]), "/ono/docs/start")
		_, next_is_null := routing_obj["next"].(json.Null)
		testing.expect(t, next_is_null)
		see_arr := jarr(routing_obj["see"])
		testing.expect_value(t, len(see_arr), 1)
		testing.expect_value(t, jstr(jobj(see_arr[0])["path"]), "/ono/docs/start")
		testing.expect_value(t, len(jarr(routing_obj["blocks"])), 2)
	}
	start_path := exported_path(t, dist, "data/ono/pages/start.json")
	start_value := parse_exported_json(t, start_path)
	delete(start_path, context.allocator)
	if start_value != nil {
		defer json.destroy_value(start_value, context.allocator)
		start_obj := jobj(start_value)
		_, prev_is_null := start_obj["prev"].(json.Null)
		testing.expect(t, prev_is_null)
		next_obj := jobj(start_obj["next"])
		testing.expect_value(t, jstr(next_obj["path"]), "/ono/docs/guides/routing")
	}
	ref_path := exported_path(t, dist, "data/ono/reference/ono.json")
	ref_value := parse_exported_json(t, ref_path)
	delete(ref_path, context.allocator)
	if ref_value != nil {
		defer json.destroy_value(ref_value, context.allocator)
		ref_obj := jobj(ref_value)
		testing.expect_value(t, jstr(ref_obj["title"]), "ono")
		testing.expect_value(t, jstr(ref_obj["import"]), "onaz:ono")
		groups := jarr(ref_obj["groups"])
		testing.expect_value(t, len(groups), 1)
		group_symbols := jarr(jobj(groups[0])["symbols"])
		testing.expect_value(t, jstr(jobj(group_symbols[0])["name"]), "get")
		testing.expect_value(t, len(jarr(ref_obj["platforms"])), 1)
		testing.expect(t, jobj(ref_obj["ai"]) != nil)
	}
	lib_search_path := exported_path(t, dist, "data/ono/search.json")
	lib_search_value := parse_exported_json(t, lib_search_path)
	delete(lib_search_path, context.allocator)
	if lib_search_value != nil {
		defer json.destroy_value(lib_search_value, context.allocator)
		entries := jarr(lib_search_value)
		found_symbol := false
		for entry_value in entries {
			entry := jobj(entry_value)
			if jstr(entry["k"]) == "symbol" && jstr(entry["t"]) == "ono.get" {
				found_symbol = true
			}
		}
		testing.expect(t, found_symbol)
	}
	global_search_path := exported_path(t, dist, "data/search.json")
	global_value := parse_exported_json(t, global_search_path)
	delete(global_search_path, context.allocator)
	if global_value != nil {
		defer json.destroy_value(global_value, context.allocator)
		for entry_value in jarr(global_value) {
			entry := jobj(entry_value)
			testing.expect(t, jstr(entry["k"]) != "symbol")
			testing.expect(t, len(jstr(entry["l"])) > 0)
		}
	}
	absolute, aerr := os.get_absolute_path(dist, context.allocator)
	testing.expect(t, aerr == nil)
	if aerr == nil {
		defer delete(absolute, context.allocator)
		json_count := 0
		walker := os.walker_create(absolute)
		defer os.walker_destroy(&walker)
		for info in os.walker_walk(&walker) {
			if info.type != .Regular || !strings.has_suffix(info.name, ".json") {
				continue
			}
			json_count += 1
			value := parse_exported_json(t, info.fullpath)
			if value != nil {
				json.destroy_value(value, context.allocator)
			}
		}
		testing.expect(t, json_count >= 10)
	}
}

@(test)
test_export_removes_stale_but_keeps_foreign :: proc(t: ^testing.T) {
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
	dist, dok := new_temp_root(t, "stale export")
	if !dok {
		return
	}
	defer cleanup_temp_root(dist)
	first_err, first_sizes := export_site_dir(cat, dist, {}, context.allocator)
	if len(first_err.message) > 0 {
		testing.expectf(t, false, "first export failed: %s", first_err.message)
		load_error_destroy(&first_err, context.allocator)
		return
	}
	for size in first_sizes {
		delete(size.rel_path, context.allocator)
	}
	delete(first_sizes, context.allocator)
	ghost_rel := "data/ono/pages/ghost.json"
	ghost_path := exported_path(t, dist, ghost_rel)
	testing.expect(t, write_file_under(dist, ghost_rel, "{}\n"))
	delete(ghost_path, context.allocator)
	foreign_path := exported_path(t, dist, "foreign.txt")
	testing.expect(t, write_file_under(dist, "foreign.txt", "keep\n"))
	delete(foreign_path, context.allocator)
	evil_path := exported_path(t, root, "evil.txt")
	testing.expect(t, write_file_under(root, "evil.txt", "keep\n"))
	delete(evil_path, context.allocator)
	files_path := exported_path(t, dist, "data/files.json")
	testing.expect(t, write_file_under(dist, "data/files.json", "[\"data/ono/pages/ghost.json\",\"../evil.txt\"]\n"))
	delete(files_path, context.allocator)
	second_err, second_sizes := export_site_dir(cat, dist, {}, context.allocator)
	if len(second_err.message) > 0 {
		testing.expectf(t, false, "second export failed: %s", second_err.message)
		load_error_destroy(&second_err, context.allocator)
		return
	}
	for size in second_sizes {
		delete(size.rel_path, context.allocator)
	}
	delete(second_sizes, context.allocator)
	ghost_after := exported_path(t, dist, "data/ono/pages/ghost.json")
	testing.expect(t, !os.exists(ghost_after))
	delete(ghost_after, context.allocator)
	foreign_after := exported_path(t, dist, "foreign.txt")
	testing.expect(t, os.exists(foreign_after))
	delete(foreign_after, context.allocator)
	evil_after := exported_path(t, root, "evil.txt")
	testing.expect(t, os.exists(evil_after))
	delete(evil_after, context.allocator)
}

@(test)
test_write_if_changed_skips_same_content :: proc(t: ^testing.T) {
	root, ok := new_temp_root(t, "write if changed")
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	path := exported_path(t, root, "out.txt")
	defer delete(path, context.allocator)
	wrote_first, err_first := write_text_if_changed(path, "one\n", context.allocator)
	testing.expect(t, wrote_first && len(err_first.message) == 0)
	load_error_destroy(&err_first, context.allocator)
	wrote_second, err_second := write_text_if_changed(path, "one\n", context.allocator)
	testing.expect(t, !wrote_second && len(err_second.message) == 0)
	load_error_destroy(&err_second, context.allocator)
	wrote_third, err_third := write_text_if_changed(path, "two\n", context.allocator)
	testing.expect(t, wrote_third && len(err_third.message) == 0)
	load_error_destroy(&err_third, context.allocator)
	data, rerr := os.read_entire_file_from_path(path, context.allocator)
	testing.expect(t, rerr == nil && string(data) == "two\n")
	if rerr == nil {
		delete(data, context.allocator)
	}
}
