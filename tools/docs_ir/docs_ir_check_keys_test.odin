// Tests for the hidden setup and check keys of code and do_dont blocks.
package docs_ir

import "core:strings"
import "core:testing"

TEST_CHECK_KEYS_INDEX_YAML :: `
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
    pages: [checked_page]
package_groups: []
`

TEST_CHECK_KEYS_PAGE_YAML :: `
key: checked_page
slug: checked-page
title: "Checked Page"
brief: "Exercises setup and check keys."
setup: |
  import "core:fmt"

  Page_Type :: struct { n: int }
blocks:
  - code:
      lang: odin
      title: "Fragment"
      setup: |
        Block_Type :: struct { n: int }
      code: "x := 1"
  - code:
      lang: odin
      title: "Skipped"
      check: false
      check_reason: "needs a live socket"
      code: "undefined_thing()"
  - do_dont:
      - title: "Right way"
        lang: odin
        check: false
        check_reason: "schematic snippet"
        do: "use_tabs()"
        dont: "use_spaces()"
        note: "Tabs."
`

@(test)
test_check_keys_load_and_stay_hidden :: proc(t: ^testing.T) {
	root, ok := new_temp_root(t, "check keys fixture")
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	files_ok := write_file_under(root, "index.yaml", TEST_CHECK_KEYS_INDEX_YAML)
	files_ok = files_ok && write_file_under(root, "pages/checked_page.yaml", TEST_CHECK_KEYS_PAGE_YAML)
	testing.expect(t, files_ok)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s", err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog
	page := &cat.sections[0].pages[0]
	testing.expect_value(t, page.setup, "import \"core:fmt\"\n\nPage_Type :: struct { n: int }\n")
	code, is_code := page.blocks[0].(Code_Block)
	testing.expect(t, is_code)
	if is_code {
		testing.expect_value(t, code.setup, "Block_Type :: struct { n: int }\n")
	}
	skipped, is_skipped := page.blocks[1].(Code_Block)
	testing.expect(t, is_skipped)
	if is_skipped {
		value, has := skipped.check.?
		testing.expect(t, has && !value)
		testing.expect_value(t, skipped.check_reason, "needs a live socket")
	}
	do_block, is_do := page.blocks[2].(Do_Dont_Block)
	testing.expect(t, is_do)
	if is_do {
		item := do_block.items[0]
		value, has := item.check.?
		testing.expect(t, has && !value)
		testing.expect_value(t, item.check_reason, "schematic snippet")
	}
	cli_text := render_page(cat, page, context.allocator)
	defer delete(cli_text, context.allocator)
	testing.expect(t, !strings.contains(cli_text, "Page_Type"))
	testing.expect(t, !strings.contains(cli_text, "Block_Type"))
	testing.expect(t, !strings.contains(cli_text, "needs a live socket"))
	testing.expect(t, !strings.contains(cli_text, "schematic snippet"))
	full_text := render_llms_full_txt(cat, context.allocator)
	defer delete(full_text, context.allocator)
	testing.expect(t, !strings.contains(full_text, "Page_Type"))
	testing.expect(t, !strings.contains(full_text, "needs a live socket"))
	json_text := render_page_json(cat, page, nil, 0, context.allocator)
	defer delete(json_text, context.allocator)
	testing.expect(t, !strings.contains(json_text, "Page_Type"))
	testing.expect(t, !strings.contains(json_text, "Block_Type"))
	testing.expect(t, !strings.contains(json_text, "check_reason"))
}

@(private)
check_keys_catalog :: proc(
	page: ^Page,
	groups: ^[1]Package_Group,
	sections: ^[1]Section,
	pages: ^[1]Page,
	pkgs: ^[1]Package_Spec,
	platforms: ^[1]string,
) -> Catalog {
	platforms^ = [1]string{"linux"}
	pkgs^ = [1]Package_Spec{
		{
			import_path = "onaz:ui",
			name        = "ui",
			path        = "lib/ui",
			brief       = "UI",
			status      = "stable",
			platforms   = platforms[:],
			wasm_safe   = true,
			ai          = valid_test_ai_guide(),
		},
	}
	groups^ = [1]Package_Group{
		{id = "ui", title = "UI", description = "Widgets", packages = pkgs[:]},
	}
	pages^ = [1]Page{page^}
	sections^ = [1]Section{{id = "guide", folder = "guide", title = "Guide", pages = pages[:]}}
	return Catalog{
		site = Site_Config{
			name           = "Onaz",
			tagline        = "Tagline",
			base_url       = "https://example.test",
			docs_base_path = "/docs",
			repo_url       = "https://example.test/repo",
			license        = "MIT",
		},
		sections       = sections[:],
		package_groups = groups[:],
	}
}

@(test)
test_check_keys_validate_rules :: proc(t: ^testing.T) {
	groups: [1]Package_Group
	sections: [1]Section
	pages: [1]Page
	pkgs: [1]Package_Spec
	platforms: [1]string
	long_reason := strings.repeat("x", 121, context.allocator)
	defer delete(long_reason, context.allocator)

	blocks := [1]Block{Code_Block{lang = "odin", title = "B", code = "x := 1", check = false}}
	page := Page{key = "p1", slug = "p1", title = "Page", brief = "Brief", blocks = blocks[:]}
	cat := check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "check: false needs a check_reason")

	blocks[0] = Code_Block{lang = "odin", title = "B", code = "x := 1", check = false, check_reason = long_reason}
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "check_reason is too long")

	blocks[0] = Code_Block{lang = "odin", title = "B", code = "x := 1", check = false, check_reason = "needs a socket", setup = "T :: struct {}"}
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "has setup but check: false")

	blocks[0] = Code_Block{lang = "odin", title = "B", code = "x := 1", check_reason = "needs a socket"}
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "check_reason needs check: false")

	blocks[0] = Code_Block{lang = "text", title = "B", code = "hi", setup = "T :: struct {}"}
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "setup is only for lang odin")

	blocks[0] = Code_Block{lang = "odin", title = "B", code = "x := 1", setup = "package main\n"}
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "setup must not have a package line")

	blocks[0] = Code_Block{lang = "odin", title = "B", code = "x := 1", check = false, check_reason = "needs a socket"}
	page.setup = "package main\n"
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "setup must not have a package line")
	page.setup = ""

	items := [1]Do_Dont_Item{{title = "D", lang = "odin", do_code = "a()", dont_code = "b()", check = false}}
	blocks[0] = Do_Dont_Block{items = items[:]}
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_invalid_catalog(t, &cat, "check: false needs a check_reason")

	items[0].check_reason = "schematic"
	items[0].check = false
	blocks[0] = Do_Dont_Block{items = items[:]}
	cat = check_keys_catalog(&page, &groups, &sections, &pages, &pkgs, &platforms)
	expect_valid_catalog(t, &cat)
}
