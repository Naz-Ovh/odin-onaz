// Comprehensive tests for the documentation IR package.
package docs_ir

import json "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

TEST_INDEX_YAML :: `
site:
  name: "Onaz Docs"
  tagline: "Pure Odin manuals"
  base_url: "https://example.test"
  docs_base_path: "/docs"
  repo_url: "https://example.test/repo"
  license: "MIT"
sections:
  - id: guide
    folder: guide
    title: "Guide"
    pages: [all_blocks, nested]
  - id: reference
    title: "Reference"
    pages: [api_overview]
package_groups: [ui]
`

TEST_ALL_BLOCKS_YAML :: `
key: all_blocks
slug: all-blocks
title: "All Blocks"
brief: "Exercises every block type."
aliases: [blocks, all]
see: [nested]
blocks:
  - h2: "Getting Started"
  - h3: "Deeper"
  - h4: "Deepest"
  - p: 'A paragraph with "quotes" and a backslash \ for JSON.'
  - bullets:
      - "First bullet"
      - "Second bullet"
  - code:
      lang: odin
      title: "hello.odin"
      code: |
        package main
        main :: proc() {
        	fmt.println("hi")
        }
  - callout:
      kind: warn
      title: "Careful"
      body: "Watch out."
  - tabs:
      - label: "Odin"
        blocks:
          - p: "Tab paragraph"
          - code:
              lang: odin
              code: "fmt.println(1)"
      - label: "Shell"
        blocks:
          - bullets: ["one", "two"]
  - steps:
      - title: "Step one"
        blocks:
          - p: "Do the thing."
      - title: "Step two"
        blocks:
          - callout:
              kind: tip
              body: "Nice work."
  - table:
      headers: ["Name", "Value"]
      rows:
        - ["alpha", "1"]
        - ["beta", "2"]
  - file_tree:
      - name: src
        children:
          - name: main.odin
          - name: nested
            children:
              - name: leaf.txt
      - name: README.md
  - cards:
      - key: nested
        title: "Nested Page"
        description: "Go to nested."
      - key: blocks
        title: "Alias Target"
        description: "Go via alias."
  - accordions:
      - title: "FAQ"
        blocks:
          - p: "Answer here."
  - do_dont:
      - title: "Prefer tabs"
        do: "use_tabs()"
        dont: "use_spaces()"
        note: "Always tabs."
      - title: "Explicit"
        lang: odin
        do: "ok()"
        dont: "bad()"
  - package_group: ui
  - h2: "Closing"
`

TEST_NESTED_YAML :: `
key: nested
slug: nested
title: "Nested Page"
brief: "Nested target page."
aliases: [nested-alias]
blocks:
  - p: "Nested body."
`

TEST_API_OVERVIEW_YAML :: `
key: api_overview
title: "API Overview"
brief: "Overview page."
blocks:
  - h2: "Reference"
  - p: "API details."
`

TEST_UI_PACKAGES_YAML :: `
id: ui
title: "UI"
description: "Desktop widgets."
packages:
  - import: "onaz:ui"
    name: "ui"
    path: "lib/ui"
    brief: "Core UI widgets."
    status: "stable"
    platforms: [linux, windows, darwin]
    wasm_safe: false
    depends: ["onaz:gfx/canvas"]
    guide: nested
    highlights:
      - "Low memory"
      - "Fast"
    api:
      - name: "init"
        sig: ":: proc()"
        brief: "Initializes UI."
    example: "ui.init()"
  - import: "onaz:gfx/canvas"
    name: "canvas"
    path: "lib/gfx/canvas"
    brief: "2D drawing."
    platforms: [linux, windows]
    wasm_safe: true
`

@(private)
cleanup_temp_root :: proc(root: string) {
	if len(root) == 0 {
		return
	}
	_ = os.remove_all(root)
	delete(root, context.allocator)
}

@(private)
new_temp_root :: proc(t: ^testing.T, label: string) -> (string, bool) {
	root, derr := os.make_directory_temp("", "onaz-docs-ir-test-*", context.allocator)
	if derr != nil {
		testing.expectf(t, false, "cannot create temp dir for %s: %v", label, derr)
		return "", false
	}
	return root, true
}

@(private)
write_file_under :: proc(root, rel, content: string) -> bool {
	path, jerr := filepath.join({root, rel}, context.allocator)
	if jerr != nil {
		return false
	}
	defer delete(path, context.allocator)
	parent := os.dir(path)
	if len(parent) > 0 && parent != "." && !os.exists(parent) {
		if os.make_directory_all(parent) != nil {
			return false
		}
	}
	return os.write_entire_file(path, content) == nil
}

@(private)
make_full_fixture :: proc(t: ^testing.T) -> (string, bool) {
	root, ok := new_temp_root(t, "full fixture")
	if !ok {
		return "", false
	}
	files_ok := write_file_under(root, "index.yaml", TEST_INDEX_YAML)
	files_ok = files_ok && write_file_under(root, "pages/all_blocks.yaml", TEST_ALL_BLOCKS_YAML)
	files_ok = files_ok && write_file_under(root, "pages/nested.yaml", TEST_NESTED_YAML)
	files_ok = files_ok && write_file_under(root, "pages/api_overview.yaml", TEST_API_OVERVIEW_YAML)
	files_ok = files_ok && write_file_under(root, "packages/ui.yaml", TEST_UI_PACKAGES_YAML)
	if !files_ok {
		testing.expect(t, false, "fixture files could not be written")
		cleanup_temp_root(root)
		return "", false
	}
	return root, true
}

@(private)
free_issues :: proc(issues: []string) {
	for issue in issues {
		delete(issue, context.allocator)
	}
	delete(issues, context.allocator)
}

@(private)
expect_valid_catalog :: proc(t: ^testing.T, cat: ^Catalog) {
	issues, ok := validate_catalog(cat, context.allocator)
	defer free_issues(issues)
	testing.expect(t, ok, "expected catalog to validate")
}

@(private)
expect_invalid_catalog :: proc(t: ^testing.T, cat: ^Catalog, needle: string) {
	issues, ok := validate_catalog(cat, context.allocator)
	defer free_issues(issues)
	testing.expect(t, !ok, "expected catalog validation failure")
	found := false
	for issue in issues {
		if strings.contains(issue, needle) {
			found = true
		}
	}
	testing.expectf(t, found, "expected validation issue containing %q", needle)
}

@(private)
jstr :: proc(value: json.Value) -> string {
	s, ok := value.(json.String)
	return string(s) if ok else ""
}

@(private)
jint :: proc(value: json.Value) -> i64 {
	n, ok := value.(json.Integer)
	return i64(n) if ok else 0
}

@(private)
jobj :: proc(value: json.Value) -> json.Object {
	o, ok := value.(json.Object)
	return o if ok else nil
}

@(private)
jarr :: proc(value: json.Value) -> json.Array {
	a, ok := value.(json.Array)
	return a if ok else nil
}

@(test)
test_load_and_validate :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s", err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog
	testing.expect_value(t, cat.site.name, "Onaz Docs")
	testing.expect_value(t, cat.site.docs_base_path, "/docs")
	testing.expect_value(t, len(cat.sections), 2)
	testing.expect_value(t, cat.sections[0].folder, "guide")
	testing.expect_value(t, len(cat.sections[0].pages), 2)
	all_blocks := &cat.sections[0].pages[0]
	testing.expect_value(t, all_blocks.key, "all_blocks")
	testing.expect_value(t, all_blocks.slug, "all-blocks")
	testing.expect_value(t, len(all_blocks.blocks), 16)
	api_page := &cat.sections[1].pages[0]
	testing.expect_value(t, api_page.slug, "api_overview")
	blocks_page, blocks_page_ok := find_page(cat, "blocks")
	testing.expect(t, blocks_page_ok && blocks_page.key == "all_blocks")
	nested_page, nested_ok := find_page(cat, "nested-alias")
	testing.expect(t, nested_ok && nested_page.key == "nested")
	doc_path := page_doc_path(&cat.site, all_blocks, context.allocator)
	testing.expect_value(t, doc_path, "/docs/guide/all-blocks")
	delete(doc_path, context.allocator)
	expect_valid_catalog(t, cat)
	testing.expect_value(t, len(cat.package_groups), 1)
	testing.expect_value(t, cat.package_groups[0].packages[0].guide, "nested")
	testing.expect_value(t, cat.package_groups[0].packages[1].status, "stable")
	ui_pkg, ui_group, found := find_package(cat, "ONAZ:UI")
	testing.expect(t, found && ui_pkg.name == "ui" && ui_group.id == "ui")
	group, group_ok := find_package_group(cat, "ui")
	testing.expect(t, group_ok && group.id == "ui")
	_ = ui_group
	_ = group
}

@(test)
test_loader_errors :: proc(t: ^testing.T) {
	bad_root, ok := new_temp_root(t, "bad yaml")
	if !ok {
		return
	}
	testing.expect(t, write_file_under(bad_root, "index.yaml", "site: [unclosed"))
	lc, perr := load_catalog(bad_root, context.allocator)
	testing.expect(t, len(perr.message) > 0)
	testing.expect(t, strings.has_suffix(perr.file, "index.yaml"))
	load_error_destroy(&perr, context.allocator)
	_ = lc
	cleanup_temp_root(bad_root)

	missing_root, mok := new_temp_root(t, "missing page")
	if !mok {
		return
	}
	defer cleanup_temp_root(missing_root)
	testing.expect(
		t,
		write_file_under(
			missing_root,
			"index.yaml",
			`
site:
  name: x
sections:
  - id: guide
    title: Guide
    pages: [missing]
`,
		),
	)
	lc2, merr := load_catalog(missing_root, context.allocator)
	testing.expect(t, len(merr.message) > 0)
	testing.expect(t, strings.has_suffix(merr.file, "missing.yaml"))
	load_error_destroy(&merr, context.allocator)
	_ = lc2

	block_root, bok := new_temp_root(t, "bad block")
	if !bok {
		return
	}
	defer cleanup_temp_root(block_root)
	testing.expect(
		t,
		write_file_under(
			block_root,
			"index.yaml",
			`
site:
  name: x
sections:
  - id: guide
    title: Guide
    pages: [bad]
`,
		),
	)
	testing.expect(
		t,
		write_file_under(
			block_root,
			"pages/bad.yaml",
			`
key: bad
title: Bad
brief: Bad page.
blocks:
  - unknown_block: value
`,
		),
	)
	lc3, berr := load_catalog(block_root, context.allocator)
	testing.expect(t, len(berr.message) > 0 && strings.contains(berr.message, "unknown block type"))
	load_error_destroy(&berr, context.allocator)
	_ = lc3
}

@(test)
test_validation_errors :: proc(t: ^testing.T) {
	blocks := [1]Block{Heading_Block{level = 2, text = "Heading"}}
	pages := [2]Page{
		{key = "p1", slug = "p1", title = "Page", brief = "Brief", blocks = blocks[:]},
		{key = "p2", slug = "p2", title = "Page 2", brief = "Brief 2", blocks = blocks[:]},
	}
	sections := [1]Section{
		{id = "guide", folder = "guide", title = "Guide", pages = pages[:1]},
	}
	platforms := [1]string{"linux"}
	pkgs := [1]Package_Spec{
		{
			import_path = "onaz:ui",
			name = "ui",
			path = "lib/ui",
			brief = "UI",
			status = "stable",
			platforms = platforms[:],
			wasm_safe = true,
		},
	}
	groups := [1]Package_Group{
		{id = "ui", title = "UI", description = "Widgets", packages = pkgs[:]},
	}
	cat := Catalog{
		site = Site_Config{
			name = "Onaz",
			tagline = "Tagline",
			base_url = "https://example.test",
			docs_base_path = "/docs",
			repo_url = "https://example.test/repo",
			license = "MIT",
		},
		sections = sections[:],
		package_groups = groups[:],
	}
	expect_valid_catalog(t, &cat)

	pages[1].key = "p1"
	sections[0].pages = pages[:2]
	expect_invalid_catalog(t, &cat, "duplicate page key")
	pages[1].key = "p2"
	pages[1].slug = "p1"
	expect_invalid_catalog(t, &cat, "duplicate page slug")
	pages[1].slug = "p2"
	alias_arr := [1]string{"shared"}
	pages[0].aliases = alias_arr[:]
	pages[1].aliases = alias_arr[:]
	expect_invalid_catalog(t, &cat, "duplicate page alias")
	pages[0].aliases = nil
	pages[1].aliases = nil
	sections[0].pages = pages[:1]

	see_arr := [1]string{"ghost"}
	pages[0].see = see_arr[:]
	expect_invalid_catalog(t, &cat, "broken see reference")
	pages[0].see = nil
	pages[0].title = ""
	expect_invalid_catalog(t, &cat, "is missing title")
	pages[0].title = "Page"

	cards_arr := [1]Card_Item{{key = "ghost", title = "Ghost", description = "Missing"}}
	blocks[0] = Cards_Block{items = cards_arr[:]}
	expect_invalid_catalog(t, &cat, "broken page reference")
	blocks[0] = Heading_Block{level = 6, text = "Bad"}
	expect_invalid_catalog(t, &cat, "invalid heading level")
	blocks[0] = Package_Group_Block{group_id = "missing"}
	expect_invalid_catalog(t, &cat, "broken group reference")
	headers := [2]string{"A", "B"}
	bad_row := [1]string{"x"}
	rows_arr := [1][]string{bad_row[:]}
	blocks[0] = Table_Block{headers = headers[:], rows = rows_arr[:]}
	expect_invalid_catalog(t, &cat, "columns, want 2")
	blocks[0] = Heading_Block{level = 2, text = "Heading"}

	pkgs[0].guide = "ghost"
	expect_invalid_catalog(t, &cat, "guide references unknown page")
	pkgs[0].guide = ""
	pkgs[0].name = ""
	expect_invalid_catalog(t, &cat, "is missing name")
	pkgs[0].name = "ui"
	expect_valid_catalog(t, &cat)
}

@(test)
test_cli_rendering_and_llms :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s", err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog

	index_text := render_index(cat, context.allocator)
	defer delete(index_text, context.allocator)
	testing.expect(t, strings.contains(index_text, "Onaz Docs"))
	testing.expect(t, strings.contains(index_text, "Pure Odin manuals"))

	page_text := render_page(cat, &cat.sections[0].pages[0], context.allocator)
	defer delete(page_text, context.allocator)
	checks := []string{
		"## Getting Started",
		"### Deeper",
		"#### Deepest",
		"- First bullet",
		"```odin [hello.odin]",
		"[WARN] Careful",
		"[Tab: Odin]",
		"1. Step one",
		"Name | Value",
		"- src",
		"- [Nested Page] (nested): Go to nested.",
		"[Accordion] FAQ",
		"Prefer tabs (odin)",
		"[Packages: ui]",
		"[TIP]",
		"https://example.test/docs/guide/all-blocks",
	}
	for needle in checks {
		if !strings.contains(page_text, needle) {
			testing.expectf(t, false, "render_page missing %q", needle)
		}
	}

	packages_text := render_packages(cat, "", context.allocator)
	defer delete(packages_text, context.allocator)
	testing.expect(t, strings.contains(packages_text, "onaz:ui"))
	testing.expect(t, strings.contains(packages_text, "onaz:gfx/canvas"))
	filtered := render_packages(cat, "missing-group", context.allocator)
	defer delete(filtered, context.allocator)
	testing.expect(t, strings.contains(filtered, "No package group found"))

	pkg, group, found := find_package(cat, "lib/ui")
	testing.expect(t, found)
	detail := render_package_detail(cat, pkg, group, context.allocator)
	defer delete(detail, context.allocator)
	testing.expect(t, strings.contains(detail, "Core UI widgets."))
	testing.expect(t, strings.contains(detail, "ui.init()"))
	testing.expect(t, strings.contains(detail, "## API"))

	search_page := render_search(cat, "NESTED", context.allocator)
	defer delete(search_page, context.allocator)
	testing.expect(t, strings.contains(search_page, "page nested"))
	search_pkg := render_search(cat, "CANVAS", context.allocator)
	defer delete(search_pkg, context.allocator)
	testing.expect(t, strings.contains(search_pkg, "package onaz:gfx/canvas"))

	llms := render_llms_txt(cat, context.allocator)
	defer delete(llms, context.allocator)
	testing.expect(t, strings.contains(llms, "# Onaz Docs"))
	testing.expect(t, strings.contains(llms, "https://example.test/docs/guide/all-blocks"))
	testing.expect(t, strings.contains(llms, "**ui**"))
	full := render_llms_full_txt(cat, context.allocator)
	defer delete(full, context.allocator)
	testing.expect(t, strings.contains(full, "# Guide"))
	testing.expect(t, strings.contains(full, "package main"))
	testing.expect(t, strings.contains(full, "### canvas"))
}

@(private)
verify_site_json_blocks :: proc(t: ^testing.T, root_obj: json.Object, page_obj: json.Object) {
	blocks := jarr(page_obj["blocks"])
	testing.expect_value(t, len(blocks), 16)
	all_types := [13]string{
		"heading",
		"paragraph",
		"bullets",
		"code",
		"callout",
		"tabs",
		"steps",
		"table",
		"file_tree",
		"cards",
		"accordions",
		"do_dont",
		"package_group",
	}
	seen: [13]bool
	callout_kind := ""
	card_href := ""
	for block_value in blocks {
		block_obj := jobj(block_value)
		btype := jstr(block_obj["type"])
		for candidate, idx in all_types {
			if btype == candidate {
				seen[idx] = true
			}
		}
		if btype == "callout" {
			callout_kind = jstr(block_obj["kind"])
		}
		if btype == "cards" {
			cards := jarr(block_obj["items"])
			card_href = jstr(jobj(cards[0])["href"])
		}
		if btype == "heading" {
			testing.expect(t, len(jstr(block_obj["id"])) > 0)
		}
	}
	for was_seen, idx in seen {
		if !was_seen {
			testing.expectf(t, false, "missing JSON block type %q", all_types[idx])
		}
	}
	testing.expect_value(t, callout_kind, "warn")
	testing.expect_value(t, card_href, "/docs/guide/nested")
	paragraph_obj := jobj(blocks[3])
	testing.expect_value(t, jstr(paragraph_obj["text"]), `A paragraph with "quotes" and a backslash \ for JSON.`)
	testing.expect_value(t, jint(jobj(blocks[0])["level"]), i64(2))

	groups := jarr(root_obj["package_groups"])
	testing.expect_value(t, len(groups), 1)
	group_obj := jobj(groups[0])
	group_pkgs := jarr(group_obj["packages"])
	testing.expect_value(t, len(group_pkgs), 2)
	testing.expect_value(t, jstr(jobj(group_pkgs[1])["status"]), "stable")
	testing.expect_value(t, len(jarr(jobj(group_pkgs[0])["api"])), 1)

	search := jarr(root_obj["search"])
	found_page := false
	found_package := false
	for entry_value in search {
		entry := jobj(entry_value)
		if jstr(entry["kind"]) == "page" && jstr(entry["id"]) == "all_blocks" {
			found_page = strings.has_suffix(jstr(entry["path"]), "/docs/guide/all-blocks")
		}
		if jstr(entry["kind"]) == "package" && jstr(entry["id"]) == "onaz:ui" {
			found_package = true
		}
	}
	testing.expect(t, found_page)
	testing.expect(t, found_package)
}

@(test)
test_site_json :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s", err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	text := render_site_json(&lc.catalog, context.allocator)
	defer delete(text, context.allocator)
	root_value, jerr := json.parse_string(text, .JSON, true, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "site JSON did not parse: %v", jerr)
		return
	}
	defer json.destroy_value(root_value, context.allocator)
	root_obj := jobj(root_value)
	testing.expect(t, root_obj != nil)
	testing.expect_value(t, jstr(root_obj["site"].(json.Object)["name"]), "Onaz Docs")
	section_array := jarr(root_obj["sections"])
	testing.expect_value(t, len(section_array), 2)
	section_obj := jobj(section_array[0])
	page_array := jarr(section_obj["pages"])
	testing.expect_value(t, len(page_array), 2)
	page_obj := jobj(page_array[0])
	testing.expect_value(t, jstr(page_obj["key"]), "all_blocks")
	testing.expect_value(t, jstr(page_obj["doc_path"]), "/docs/guide/all-blocks")
	testing.expect_value(t, jstr(page_obj["url"]), "https://example.test/docs/guide/all-blocks")
	toc := jarr(page_obj["toc"])
	testing.expect_value(t, len(toc), 4)
	testing.expect_value(t, jstr(jobj(toc[0])["id"]), "getting-started")
	verify_site_json_blocks(t, root_obj, page_obj)

}

@(private)
verify_codegen_output :: proc(t: ^testing.T, cat: ^Catalog, root: string) {
	gen_text := render_odin_embedded(cat, "demopkg", "TEST_CATALOG", context.allocator)
	defer delete(gen_text, context.allocator)
	gen_checks := []string{
		"package demopkg",
		"import docs_ir \"../docs_ir\"",
		"TEST_CATALOG := docs_ir.Catalog{",
		"@(private)\n",
		"_docs_ir_arr_",
		"docs_ir.Heading_Block",
		"docs_ir.Paragraph_Block",
		"docs_ir.Bullets_Block",
		"docs_ir.Code_Block",
		"docs_ir.Callout_Block",
		"docs_ir.Tabs_Block",
		"docs_ir.Steps_Block",
		"docs_ir.Table_Block",
		"docs_ir.File_Tree_Block",
		"docs_ir.Cards_Block",
		"docs_ir.Accordions_Block",
		"docs_ir.Do_Dont_Block",
		"docs_ir.Package_Group_Block",
	}
	for needle in gen_checks {
		if !strings.contains(gen_text, needle) {
			testing.expectf(t, false, "codegen missing %q", needle)
		}
	}
	testing.expect(t, strings.contains(gen_text, "\t"))
	gen_path, gerr := filepath.join({root, "generated", "catalog.odin"}, context.allocator)
	if gerr != nil {
		testing.expect(t, false, "join generated path failed")
		return
	}
	defer delete(gen_path, context.allocator)
	write_err := write_odin_embedded(cat, gen_path, "demopkg", "TEST_CATALOG", context.allocator)
	if len(write_err.message) > 0 {
		testing.expectf(t, false, "write_odin_embedded failed: %s", write_err.message)
		load_error_destroy(&write_err, context.allocator)
		return
	}
	written, wjerr := os.read_entire_file(gen_path, context.allocator)
	testing.expect(t, wjerr == nil)
	testing.expect_value(t, string(written), gen_text)
	delete(written, context.allocator)
}

@(test)
test_export_site_and_codegen :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s", err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog
	json_path, jerr := filepath.join({root, "dist", "site.json"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "join json path failed")
		return
	}
	defer delete(json_path, context.allocator)
	llms_dir, lerr := filepath.join({root, "site-docs"}, context.allocator)
	if lerr != nil {
		testing.expect(t, false, "join llms path failed")
		return
	}
	defer delete(llms_dir, context.allocator)
	root_llms, rerr := filepath.join({root, "public"}, context.allocator)
	if rerr != nil {
		testing.expect(t, false, "join root llms path failed")
		return
	}
	defer delete(root_llms, context.allocator)
	export_err := export_site(cat, json_path, llms_dir, root_llms, context.allocator)
	if len(export_err.message) > 0 {
		testing.expectf(t, false, "export_site failed: %s", export_err.message)
		load_error_destroy(&export_err, context.allocator)
		return
	}
	testing.expect(t, os.exists(json_path))
	llms_file := fmt_join(llms_dir, "llms.txt")
	defer delete(llms_file, context.allocator)
	full_file := fmt_join(llms_dir, "llms-full.txt")
	defer delete(full_file, context.allocator)
	root_llms_file := fmt_join(root_llms, "llms.txt")
	defer delete(root_llms_file, context.allocator)
	testing.expect(t, os.exists(llms_file))
	testing.expect(t, os.exists(full_file))
	testing.expect(t, os.exists(root_llms_file))
	json_data, read_jerr := os.read_entire_file(json_path, context.allocator)
	testing.expect(t, read_jerr == nil && strings.contains(string(json_data), "\"package_groups\""))
	delete(json_data, context.allocator)
	llms_data, read_lerr := os.read_entire_file(llms_file, context.allocator)
	testing.expect(t, read_lerr == nil && strings.contains(string(llms_data), "# Onaz Docs"))
	delete(llms_data, context.allocator)

	verify_codegen_output(t, cat, root)

}

@(private)
fmt_join :: proc(dir, name: string) -> string {
	out, jerr := filepath.join({dir, name}, context.allocator)
	if jerr != nil {
		return ""
	}
	return out
}
