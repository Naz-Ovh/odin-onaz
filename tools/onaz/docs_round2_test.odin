// Tests for listed packages only, reference folders and extra example checks.
package main

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import vmem "core:mem/virtual"
import docs_ir "../docs_ir"

@(private)
write_onaz_fixture_file :: proc(t: ^testing.T, root, rel, content: string) -> bool {
	path, jerr := filepath.join({root, rel}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build fixture path")
		return false
	}
	defer delete(path, context.allocator)
	parent := os.dir(path)
	if len(parent) > 0 && parent != "." && !os.exists(parent) {
		if os.make_directory_all(parent) != nil {
			testing.expect(t, false, "cannot create fixture parent")
			return false
		}
	}
	if os.write_entire_file(path, content) != nil {
		testing.expect(t, false, "cannot write fixture file")
		return false
	}
	return true
}

@(private)
make_onaz_export_fixture :: proc(t: ^testing.T) -> (root: string, lib_root: string, content_dir: string, ok: bool) {
	if !os.exists("build/.tmp") {
		_ = os.make_directory_all("build/.tmp")
	}
	fixture_root, derr := os.make_directory_temp("build/.tmp", "onaz-round2-*", context.allocator)
	if derr != nil {
		testing.expect(t, false, "cannot create fixture dir")
		return "", "", "", false
	}
	root = fixture_root
	ono_src := "package ono\n\n// public_proc does public work.\npublic_proc :: proc() {}\n\n// helper does helper work.\nhelper :: proc() {}\n\n_hidden :: proc() {}\n"
	net_src := "package http\n\n// serve_proc serves requests.\nserve_proc :: proc() {}\n"
	sub_src := "package sub\n\n// deep_proc does deep work.\ndeep_proc :: proc() {}\n"
	nested_src := "package nested\n\n// nested_proc does nested work.\nnested_proc :: proc() {}\n"
	files_ok := write_onaz_fixture_file(t, root, "lib/ono/main.odin", ono_src)
	files_ok = files_ok && write_onaz_fixture_file(t, root, "lib/ono/sub/deep.odin", sub_src)
	files_ok = files_ok && write_onaz_fixture_file(t, root, "lib/net/http/main.odin", net_src)
	files_ok = files_ok && write_onaz_fixture_file(t, root, "lib/net/http/deep/nested.odin", nested_src)
	if !files_ok {
		return root, "", "", false
	}
	lib_path, jerr := filepath.join({root, "lib"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build lib path")
		return root, "", "", false
	}
	content_path, cerr := filepath.join({root, "content"}, context.allocator)
	if cerr != nil {
		testing.expect(t, false, "cannot build content path")
		delete(lib_path, context.allocator)
		return root, "", "", false
	}
	if os.make_directory_all(content_path) != nil {
		testing.expect(t, false, "cannot create content dir")
	}
	return root, lib_path, content_path, true
}

@(private)
cleanup_onaz_fixture :: proc(root, lib_root, content_dir: string) {
	if len(root) > 0 {
		_ = os.remove_all(root)
		delete(root, context.allocator)
	}
	if len(lib_root) > 0 {
		delete(lib_root, context.allocator)
	}
	if len(content_dir) > 0 {
		delete(content_dir, context.allocator)
	}
}

@(private)
extra_content_of :: proc(opts: docs_ir.Export_Options, rel: string) -> (string, bool) {
	for extra in opts.extra_files {
		if extra.rel_path == rel {
			return extra.content, true
		}
	}
	return "", false
}

@(test)
test_export_options_listed_packages_only :: proc(t: ^testing.T) {
	root, lib_root, content_dir, ok := make_onaz_export_fixture(t)
	if !ok {
		cleanup_onaz_fixture(root, lib_root, content_dir)
		return
	}
	defer cleanup_onaz_fixture(root, lib_root, content_dir)
	ono_packages := [1]string{"onaz:ono"}
	libraries := [1]docs_ir.Library{{id = "ono", name = "ono", packages = ono_packages[:]}}
	specs := [2]docs_ir.Package_Spec{
		{import_path = "onaz:ono", name = "ono", path = "lib/ono", brief = "Web."},
		{import_path = "onaz:net/http", name = "http", path = "lib/net/http", brief = "HTTP."},
	}
	groups := [1]docs_ir.Package_Group{{id = "web", title = "Web", packages = specs[:]}}
	cat := docs_ir.Catalog{libraries = libraries[:], package_groups = groups[:]}
	testing.expect(t, is_listed_package_for_top(&cat, "ono"))
	testing.expect(t, !is_listed_package_for_top(&cat, "ono/sub"))
	testing.expect(t, is_listed_package_for_top(&cat, "net/http"))
	testing.expect(t, !is_listed_package_for_top(&cat, "net/http/deep"))
	arena: vmem.Arena
	testing.expect(t, vmem.arena_init_growing(&arena) == nil)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	opts := build_symbol_export_options_in(&cat, content_dir, lib_root, alloc)
	testing.expect_value(t, len(opts.refs), 2)
	testing.expect_value(t, len(opts.symbol_search), 2)
	for entry in opts.symbol_search {
		testing.expect(t, !strings.contains(entry.title, "_hidden"))
		testing.expect(t, !strings.contains(entry.title, "deep"))
	}
	for extra in opts.extra_files {
		testing.expect(t, !strings.has_prefix(extra.rel_path, "data/symbols/"))
	}
	ono_text, ono_found := extra_content_of(opts, "ono/symbols.txt")
	testing.expect(t, ono_found)
	testing.expect(t, strings.contains(ono_text, "## onaz:ono"))
	testing.expect(t, strings.contains(ono_text, "public_proc"))
	testing.expect(t, !strings.contains(ono_text, "ono/sub"))
	testing.expect(t, !strings.contains(ono_text, "deep_proc"))
	testing.expect(t, !strings.contains(ono_text, "_hidden"))
	testing.expect(t, strings.contains(ono_text, "symbols-internal.txt"))
	internal_text, internal_found := extra_content_of(opts, "ono/symbols-internal.txt")
	testing.expect(t, internal_found)
	testing.expect(t, strings.contains(internal_text, "_hidden"))
	net_text, net_found := extra_content_of(opts, "net/symbols.txt")
	testing.expect(t, net_found)
	testing.expect(t, strings.contains(net_text, "## onaz:net/http"))
	testing.expect(t, !strings.contains(net_text, "nested_proc"))
}

@(private)
expect_helper_internal_in_opts :: proc(t: ^testing.T, opts: docs_ir.Export_Options) {
	ono_text, ono_found := extra_content_of(opts, "ono/symbols.txt")
	testing.expect(t, ono_found)
	testing.expect(t, !strings.contains(ono_text, "### ono.helper"))
	internal_text, internal_found := extra_content_of(opts, "ono/symbols-internal.txt")
	testing.expect(t, internal_found)
	testing.expect(t, strings.contains(internal_text, "### ono.helper"))
	for ref in opts.refs {
		if ref.import_path == "onaz:ono" {
			testing.expect(t, !strings.contains(ref.groups_json, "\"name\":\"helper\""))
		}
	}
}

@(private)
fill_export_test_catalog :: proc(
	cat: ^docs_ir.Catalog,
	specs: ^[2]docs_ir.Package_Spec,
	groups: ^[1]docs_ir.Package_Group,
	libraries: ^[1]docs_ir.Library,
	ono_packages: ^[1]string,
) {
	ono_packages^ = [1]string{"onaz:ono"}
	libraries^ = [1]docs_ir.Library{{id = "ono", name = "ono", packages = ono_packages[:]}}
	specs^ = [2]docs_ir.Package_Spec{
		{import_path = "onaz:ono", name = "ono", path = "lib/ono", brief = "Web."},
		{import_path = "onaz:net/http", name = "http", path = "lib/net/http", brief = "HTTP."},
	}
	groups^ = [1]docs_ir.Package_Group{{id = "web", title = "Web", packages = specs[:]}}
	cat^ = docs_ir.Catalog{libraries = libraries[:], package_groups = groups[:]}
}

@(test)
test_reference_dir_file_applies :: proc(t: ^testing.T) {
	root, lib_root, content_dir, ok := make_onaz_export_fixture(t)
	if !ok {
		cleanup_onaz_fixture(root, lib_root, content_dir)
		return
	}
	defer cleanup_onaz_fixture(root, lib_root, content_dir)
	ref_yaml := "package: onaz:ono\ninternal: [helper]\n"
	testing.expect(t, write_onaz_fixture_file(t, root, "content/ono/reference/ono.yaml", ref_yaml))
	specs: [2]docs_ir.Package_Spec
	groups: [1]docs_ir.Package_Group
	libraries: [1]docs_ir.Library
	ono_packages: [1]string
	cat: docs_ir.Catalog
	fill_export_test_catalog(&cat, &specs, &groups, &libraries, &ono_packages)
	arena: vmem.Arena
	testing.expect(t, vmem.arena_init_growing(&arena) == nil)
	defer vmem.arena_destroy(&arena)
	opts := build_symbol_export_options_in(&cat, content_dir, lib_root, vmem.arena_allocator(&arena))
	expect_helper_internal_in_opts(t, opts)
}

@(test)
test_reference_single_file_still_applies :: proc(t: ^testing.T) {
	root, lib_root, content_dir, ok := make_onaz_export_fixture(t)
	if !ok {
		cleanup_onaz_fixture(root, lib_root, content_dir)
		return
	}
	defer cleanup_onaz_fixture(root, lib_root, content_dir)
	ref_yaml := "package: onaz:ono\ninternal: [helper]\n"
	testing.expect(t, write_onaz_fixture_file(t, root, "content/ono/reference.yaml", ref_yaml))
	specs: [2]docs_ir.Package_Spec
	groups: [1]docs_ir.Package_Group
	libraries: [1]docs_ir.Library
	ono_packages: [1]string
	cat: docs_ir.Catalog
	fill_export_test_catalog(&cat, &specs, &groups, &libraries, &ono_packages)
	arena: vmem.Arena
	testing.expect(t, vmem.arena_init_growing(&arena) == nil)
	defer vmem.arena_destroy(&arena)
	opts := build_symbol_export_options_in(&cat, content_dir, lib_root, vmem.arena_allocator(&arena))
	expect_helper_internal_in_opts(t, opts)
}

@(test)
test_reference_dir_duplicate_is_error :: proc(t: ^testing.T) {
	root, lib_root, content_dir, ok := make_onaz_export_fixture(t)
	if !ok {
		cleanup_onaz_fixture(root, lib_root, content_dir)
		return
	}
	defer cleanup_onaz_fixture(root, lib_root, content_dir)
	ref_yaml := "package: onaz:ono\ninternal: [helper]\n"
	testing.expect(t, write_onaz_fixture_file(t, root, "content/ono/reference/a.yaml", ref_yaml))
	testing.expect(t, write_onaz_fixture_file(t, root, "content/ono/reference/b.yaml", ref_yaml))
	specs: [2]docs_ir.Package_Spec
	groups: [1]docs_ir.Package_Group
	libraries: [1]docs_ir.Library
	ono_packages: [1]string
	cat: docs_ir.Catalog
	fill_export_test_catalog(&cat, &specs, &groups, &libraries, &ono_packages)
	arena: vmem.Arena
	testing.expect(t, vmem.arena_init_growing(&arena) == nil)
	defer vmem.arena_destroy(&arena)
	opts := build_symbol_export_options_in(&cat, content_dir, lib_root, vmem.arena_allocator(&arena))
	testing.expect_value(t, len(opts.refs), 0)
	testing.expect_value(t, len(opts.extra_files), 0)
	testing.expect_value(t, len(opts.symbol_search), 0)
}

@(private)
valid_program_text :: proc() -> string {
	return "package main\n\nimport \"core:fmt\"\n\nmain :: proc() {\n\tfmt.println(1)\n}\n"
}

@(test)
test_check_examples_counts_landing_recipe_and_do_right :: proc(t: ^testing.T) {
	valid := valid_program_text()
	ai := docs_ir.Ai_Guide{example = valid, example_runs = false}
	packages := [1]docs_ir.Package_Spec{{import_path = "onaz:ui", name = "ui", ai = ai}}
	groups := [1]docs_ir.Package_Group{{id = "ui", title = "UI", packages = packages[:]}}
	recipe_blocks := [1]docs_ir.Block{docs_ir.Code_Block{lang = "odin", code = valid}}
	guide_blocks := [1]docs_ir.Block{
		docs_ir.Code_Block{
			lang = "odin",
			code = "package main\n\nmain :: proc() {\n\tundefined_guide_symbol()\n}\n",
		},
	}
	pages := [2]docs_ir.Page{
		{key = "recipe1", library = "ono", folder = "recipes", file_path = "recipes/recipe1", blocks = recipe_blocks[:]},
		{key = "guide1", library = "ono", folder = "guides", file_path = "guides/guide1", blocks = guide_blocks[:]},
	}
	sections := [1]docs_ir.Section{{id = "ono-guides", title = "Guides", pages = pages[:]}}
	items := [2]docs_ir.Do_Dont_Item{
		{
			title = "Right way",
			lang = "odin",
			do_code = valid,
			dont_code = "package main\n\nmain :: proc() {\n\tundefined_dont_symbol()\n}\n",
		},
		{title = "Snippet", lang = "odin", do_code = "x := 1\n", dont_code = valid},
	}
	do_block := [1]docs_ir.Block{docs_ir.Do_Dont_Block{items = items[:]}}
	do_pages := [1]docs_ir.Page{{key = "dopage", library = "docs", file_path = "dopage", blocks = do_block[:]}}
	do_sections := [1]docs_ir.Section{{id = "guide", title = "Guide", pages = do_pages[:]}}
	libraries := [1]docs_ir.Library{
		{id = "ono", name = "ono", landing = docs_ir.Library_Landing{code = valid}, sections = sections[:]},
	}
	cat := docs_ir.Catalog{sections = do_sections[:], libraries = libraries[:], package_groups = groups[:]}
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expect(t, !passed)
	testing.expect(t, strings.contains(report, "guide1"))
	testing.expect(t, strings.contains(report, "undefined_guide_symbol"))
	testing.expect(t, strings.contains(report, "1 of 6 examples failed"))
}

@(test)
test_check_examples_reports_broken_landing_and_do_right :: proc(t: ^testing.T) {
	libraries := [1]docs_ir.Library{
		{
			id = "ono",
			name = "ono",
			landing = docs_ir.Library_Landing{
				code = "package main\n\nmain :: proc() {\n\tundefined_landing_symbol()\n}\n",
			},
		},
	}
	items := [1]docs_ir.Do_Dont_Item{
		{
			title = "Right way",
			lang = "odin",
			do_code = "package main\n\nmain :: proc() {\n\tundefined_do_symbol()\n}\n",
		},
	}
	do_block := [1]docs_ir.Block{docs_ir.Do_Dont_Block{items = items[:]}}
	do_pages := [1]docs_ir.Page{{key = "dopage", library = "docs", file_path = "dopage", blocks = do_block[:]}}
	do_sections := [1]docs_ir.Section{{id = "guide", title = "Guide", pages = do_pages[:]}}
	cat := docs_ir.Catalog{sections = do_sections[:], libraries = libraries[:]}
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expect(t, !passed)
	testing.expect(t, strings.contains(report, "ono [landing]"))
	testing.expect(t, strings.contains(report, "undefined_landing_symbol"))
	testing.expect(t, strings.contains(report, "dopage [Right way]"))
	testing.expect(t, strings.contains(report, "undefined_do_symbol"))
	testing.expect(t, strings.contains(report, "2 of 2 examples failed"))
}
