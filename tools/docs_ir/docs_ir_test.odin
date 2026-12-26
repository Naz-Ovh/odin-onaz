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

TEST_UI_GROUP_YAML :: `
id: ui
title: "UI"
description: "Desktop widgets."
packages:
  - "onaz:ui"
  - "onaz:gfx/canvas"
`

TEST_UI_PACKAGE_YAML :: `
import: "onaz:ui"
name: "ui"
path: "lib/ui"
brief: "Core UI widgets."
details: "Retained-tree widgets with one layout, hit-test and paint pass per frame."
status: "stable"
platforms: [linux, windows, darwin]
wasm_safe: false
depends: ["onaz:gfx/canvas"]
guide: nested
highlights:
  - "Low memory"
  - "Fast"
api:
  - name: "button"
    sig: "button :: proc(ctx: ^Context, id, text: string) -> (bool, Error)"
    brief: "Draws a button."
    details: "Call during a frame build before frame_end."
    example: "ui.button()"
ai:
  purpose: "Example UI package."
  use_when: "When testing documentation fixtures."
  not_when: "Never for production code."
  memory: "Caller owns the storage passed to context_init."
  errors: "Errors are returned by value."
  example_runs: false
  example: |
    package main

    main :: proc() {}
  mistakes:
    - "Applying effects before commit -> stage them and apply after frame_end."
    - "Using hidden allocation -> pass caller-owned storage."
example: "ui.button()"
`

TEST_CANVAS_PACKAGE_YAML :: `
import: "onaz:gfx/canvas"
name: "canvas"
path: "lib/gfx/canvas"
brief: "2D drawing."
platforms: [linux, windows]
wasm_safe: true
ai:
  purpose: "Example canvas package."
  use_when: "When testing documentation fixtures."
  not_when: "Never for production code."
  memory: "Caller owns the pixel buffer."
  errors: "No proc returns an error value."
  example_runs: false
  example: |
    package main

    main :: proc() {}
  mistakes:
    - "Wrong habit -> right way."
    - "Other wrong habit -> other right way."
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
VALID_TEST_AI_MISTAKES := [2]string{"Wrong habit -> right way.", "Other wrong habit -> other right way."}

@(private)
valid_test_ai_guide :: proc() -> Ai_Guide {
	return Ai_Guide{
		purpose = "Example package.",
		use_when = "When testing documentation fixtures.",
		not_when = "Never for production code.",
		memory = "Caller owns storage.",
		errors = "Errors are returned by value.",
		example_runs = false,
		example = "package main\n\nmain :: proc() {}\n",
		mistakes = VALID_TEST_AI_MISTAKES[:],
	}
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
	files_ok = files_ok && write_file_under(root, "packages/groups/ui.yaml", TEST_UI_GROUP_YAML)
	files_ok = files_ok && write_file_under(root, "packages/ui.yaml", TEST_UI_PACKAGE_YAML)
	files_ok = files_ok && write_file_under(root, "packages/gfx/canvas.yaml", TEST_CANVAS_PACKAGE_YAML)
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
			ai = valid_test_ai_guide(),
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
	testing.expect(t, strings.contains(detail, "ui.button()"))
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

@(test)
test_nested_validation :: proc(t: ^testing.T) {
	blocks := [1]Block{Heading_Block{level = 2, text = "Heading"}}
	child_pages := [1]Page{
		{
			key = "child",
			slug = "child",
			title = "Child",
			brief = "Child brief",
			parent = "parent",
			blocks = blocks[:],
		},
	}
	parent_pages := [1]Page{
		{
			key = "parent",
			slug = "parent",
			title = "Parent",
			brief = "Parent brief",
			blocks = blocks[:],
			children = child_pages[:],
		},
	}
	sections := [1]Section{
		{id = "guide", folder = "guide", title = "Guide", pages = parent_pages[:]},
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
			guide = "child",
			ai = valid_test_ai_guide(),
		},
	}
	groups := [1]Package_Group{
		{id = "ui", title = "UI", description = "Widgets", packages = pkgs[:]},
	}
	cat := Catalog{
		site = valid_test_site(),
		sections = sections[:],
		package_groups = groups[:],
	}
	expect_valid_catalog(t, &cat)

	parent_see := [1]string{"child"}
	child_see := [1]string{"parent"}
	parent_pages[0].see = parent_see[:]
	child_pages[0].see = child_see[:]
	expect_valid_catalog(t, &cat)
	child_see[0] = "ghost"
	expect_invalid_catalog(t, &cat, "broken see reference \"ghost\"")
	parent_pages[0].see = nil
	child_pages[0].see = nil

	child_pages[0].key = "parent"
	expect_invalid_catalog(t, &cat, "duplicate page key")
	child_pages[0].key = "child"
	pkgs[0].guide = "ghost"
	expect_invalid_catalog(t, &cat, "guide references unknown page")
	pkgs[0].guide = "child"
	expect_valid_catalog(t, &cat)
}

@(test)
test_details_and_example_exports :: proc(t: ^testing.T) {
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
	pkg, group, found := find_package(cat, "onaz:ui")
	testing.expect(t, found)
	if !found {
		return
	}
	testing.expect_value(t, pkg.details, "Retained-tree widgets with one layout, hit-test and paint pass per frame.")
	testing.expect_value(t, len(pkg.api), 1)
	api := pkg.api[0]
	testing.expect_value(t, api.details, "Call during a frame build before frame_end.")
	testing.expect_value(t, api.example, "ui.button()")

	json_text := render_site_json(cat, context.allocator)
	defer delete(json_text, context.allocator)
	root_value, jerr := json.parse_string(json_text, .JSON, true, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "site JSON did not parse: %v", jerr)
		return
	}
	defer json.destroy_value(root_value, context.allocator)
	root_obj := jobj(root_value)
	groups := jarr(root_obj["package_groups"])
	pkg_obj := jobj(jarr(jobj(groups[0])["packages"])[0])
	testing.expect_value(t, jstr(pkg_obj["details"]), pkg.details)
	api_obj := jobj(jarr(pkg_obj["api"])[0])
	testing.expect_value(t, jstr(api_obj["details"]), api.details)
	testing.expect_value(t, jstr(api_obj["example"]), api.example)

	detail_text := render_package_detail(cat, pkg, group, context.allocator)
	defer delete(detail_text, context.allocator)
	testing.expect(t, strings.contains(detail_text, pkg.details))
	testing.expect(t, strings.contains(detail_text, api.details))
	testing.expect(t, strings.contains(detail_text, api.example))

	full_text := render_llms_full_txt(cat, context.allocator)
	defer delete(full_text, context.allocator)
	testing.expect(t, strings.contains(full_text, pkg.details))
	testing.expect(t, strings.contains(full_text, api.details))
	testing.expect(t, strings.contains(full_text, api.example))

	gen_text := render_odin_embedded(cat, "demopkg", "TEST_CATALOG", context.allocator)
	defer delete(gen_text, context.allocator)
	testing.expect(t, strings.contains(gen_text, "details = "))
	testing.expect(t, strings.contains(gen_text, "example = "))
	testing.expect(t, strings.contains(gen_text, pkg.details))
	testing.expect(t, strings.contains(gen_text, api.details))
	testing.expect(t, strings.contains(gen_text, api.example))
}
