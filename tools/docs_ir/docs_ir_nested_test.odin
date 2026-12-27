// Nested page loading, lookup, rendering, JSON, and validation tests.
package docs_ir

import json "core:encoding/json"
import "core:strings"
import "core:testing"

TEST_NESTED_INDEX_YAML :: `
site:
  name: "Onaz Docs"
  tagline: "Pure Odin manuals"
  base_url: "https://example.test"
  docs_base_path: "/docs"
  repo_url: "https://example.test/repo"
  license: "MIT"
sections:
  - id: guides
    folder: guides
    title: "Core Guides"
    pages:
      - overview
      - key: ui
        children:
          - ui-frame
          - key: ui/buttons
            children:
              - ui/button-states
      - key: aliased
        file: custom/aliased_page
        children: [aliased-child]
package_groups: []
`

TEST_NESTED_OVERVIEW_YAML :: `
key: overview
title: "Overview"
brief: "Top level overview."
blocks:
  - p: "Overview body."
`

TEST_NESTED_UI_YAML :: `
key: ui
title: "UI Guide"
brief: "Parent UI guide."
blocks:
  - p: "UI parent body."
`

TEST_NESTED_FRAME_YAML :: `
key: ui-frame
title: "UI Frame"
brief: "Frame lifecycle child."
aliases: [frame-alias]
see: [ui/buttons]
blocks:
  - p: "Frame child body."
`

TEST_NESTED_BUTTONS_YAML :: `
key: ui/buttons
title: "UI Buttons"
brief: "Button controls child."
see: [ui-frame]
blocks:
  - p: "Buttons child body."
`

TEST_NESTED_STATES_YAML :: `
key: ui/button-states
slug: "/ui/states/"
title: "Button States"
brief: "Grandchild states."
aliases: [states]
blocks:
  - p: "States body."
`

TEST_NESTED_ALIASED_YAML :: `
key: aliased
title: "Aliased File Page"
brief: "Loaded via file override."
`

TEST_NESTED_ALIASED_CHILD_YAML :: `
key: aliased-child
title: "Aliased Child"
brief: "Child of aliased file page."
aliases: [aliased-alias]
`

@(private)
valid_test_site :: proc() -> Site_Config {
	return Site_Config{
		name           = "Onaz",
		tagline        = "Tagline",
		base_url       = "https://example.test",
		docs_base_path = "/docs",
		repo_url       = "https://example.test/repo",
		license        = "MIT",
	}
}

@(private)
make_nested_fixture :: proc(t: ^testing.T) -> (string, bool) {
	root, ok := new_temp_root(t, "nested fixture")
	if !ok {
		return "", false
	}
	files_ok := write_file_under(root, "index.yaml", TEST_NESTED_INDEX_YAML)
	files_ok = files_ok && write_file_under(root, "pages/overview.yaml", TEST_NESTED_OVERVIEW_YAML)
	files_ok = files_ok && write_file_under(root, "pages/ui.yaml", TEST_NESTED_UI_YAML)
	files_ok = files_ok && write_file_under(root, "pages/ui-frame.yaml", TEST_NESTED_FRAME_YAML)
	files_ok = files_ok && write_file_under(root, "pages/ui/buttons.yaml", TEST_NESTED_BUTTONS_YAML)
	files_ok = files_ok && write_file_under(root, "pages/ui/button-states.yaml", TEST_NESTED_STATES_YAML)
	files_ok = files_ok && write_file_under(root, "pages/custom/aliased_page.yaml", TEST_NESTED_ALIASED_YAML)
	files_ok = files_ok && write_file_under(root, "pages/aliased-child.yaml", TEST_NESTED_ALIASED_CHILD_YAML)
	if !files_ok {
		testing.expect(t, false, "nested fixture files could not be written")
		cleanup_temp_root(root)
		return "", false
	}
	return root, true
}

@(test)
test_nested_pages_loading_and_lookup :: proc(t: ^testing.T) {
	root, ok := make_nested_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s: %s", err.file, err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog
	testing.expect_value(t, len(cat.sections), 1)
	top := cat.sections[0].pages
	testing.expect_value(t, len(top), 3)
	testing.expect_value(t, top[0].key, "overview")
	ui := &top[1]
	testing.expect_value(t, ui.key, "ui")
	testing.expect_value(t, ui.parent, "")
	testing.expect_value(t, ui.folder, "guides")
	testing.expect_value(t, len(ui.children), 2)
	frame := &ui.children[0]
	testing.expect_value(t, frame.key, "ui-frame")
	testing.expect_value(t, frame.parent, "ui")
	testing.expect_value(t, frame.folder, "guides")
	buttons := &ui.children[1]
	testing.expect_value(t, buttons.key, "ui/buttons")
	testing.expect_value(t, buttons.parent, "ui")
	testing.expect_value(t, len(buttons.children), 1)
	states := &buttons.children[0]
	testing.expect_value(t, states.key, "ui/button-states")
	testing.expect_value(t, states.parent, "ui/buttons")
	testing.expect_value(t, states.slug, "/ui/states/")

	found_frame, frame_ok := find_page(cat, "frame-alias")
	testing.expect(t, frame_ok && found_frame == frame)
	found_buttons, buttons_ok := find_page(cat, "ui/buttons")
	testing.expect(t, buttons_ok && found_buttons == buttons)
	found_states, states_ok := find_page(cat, "states")
	testing.expect(t, states_ok && found_states == states)
	aliased, aliased_ok := find_page(cat, "aliased")
	testing.expect(t, aliased_ok && aliased.key == "aliased")
	testing.expect_value(t, len(aliased.children), 1)
	aliased_child, child_ok := find_page(cat, "aliased-alias")
	testing.expect(t, child_ok && aliased_child.parent == "aliased")

	buttons_path := page_doc_path(&cat.site, buttons, context.allocator)
	testing.expect_value(t, buttons_path, "/docs/guides/ui/buttons")
	delete(buttons_path, context.allocator)
	states_path := page_doc_path(&cat.site, states, context.allocator)
	testing.expect_value(t, states_path, "/docs/guides/ui/states")
	delete(states_path, context.allocator)
	expect_valid_catalog(t, cat)
}

@(test)
test_nested_pages_cli_and_llms :: proc(t: ^testing.T) {
	root, ok := make_nested_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s: %s", err.file, err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog
	index_text := render_index(cat, context.allocator)
	defer delete(index_text, context.allocator)
	testing.expect(t, strings.contains(index_text, "- UI Guide [ui]: Parent UI guide."))
	testing.expect(t, strings.contains(index_text, "  - UI Frame [ui-frame]: Frame lifecycle child."))
	testing.expect(t, strings.contains(index_text, "    - Button States [ui/button-states]: Grandchild states."))

	ui_page := &cat.sections[0].pages[1]
	page_text := render_page(cat, ui_page, context.allocator)
	defer delete(page_text, context.allocator)
	testing.expect(t, strings.contains(page_text, "- Children:"))
	testing.expect(t, strings.contains(page_text, "- UI Frame [ui-frame]"))
	buttons_page, buttons_ok := find_page(cat, "ui/buttons")
	testing.expect(t, buttons_ok)
	child_text := render_page(cat, buttons_page, context.allocator)
	defer delete(child_text, context.allocator)
	testing.expect(t, strings.contains(child_text, "- Parent: ui"))
	testing.expect(t, strings.contains(child_text, "/docs/guides/ui/buttons"))

	search_text := render_search(cat, "BUTTON", context.allocator)
	defer delete(search_text, context.allocator)
	testing.expect(t, strings.contains(search_text, "page ui/buttons"))
	testing.expect(t, strings.contains(search_text, "page ui/button-states"))

	llms := render_llms_txt(cat, context.allocator)
	defer delete(llms, context.allocator)
	testing.expect(t, strings.contains(llms, "  - [UI Frame](https://example.test/docs/guides/ui-frame): Frame lifecycle child."))
	testing.expect(t, strings.contains(llms, "https://example.test/docs/guides/ui/buttons"))
	testing.expect(t, strings.contains(llms, "    - [Button States](https://example.test/docs/guides/ui/states): Grandchild states."))
	full := render_llms_full_txt(cat, context.allocator)
	defer delete(full, context.allocator)
	testing.expect(t, strings.contains(full, "## UI Frame"))
	testing.expect(t, strings.contains(full, "## UI Buttons"))
	testing.expect(t, strings.contains(full, "### Button States"))
	testing.expect(t, strings.contains(full, "States body."))
}

@(test)
test_nested_pages_json :: proc(t: ^testing.T) {
	root, ok := make_nested_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s: %s", err.file, err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog

	menu_text := render_menu_json(cat, "docs", context.allocator)
	defer delete(menu_text, context.allocator)
	menu_value, merr := json.parse_string(menu_text, .JSON, true, context.allocator)
	if merr != nil {
		testing.expectf(t, false, "menu JSON did not parse: %v", merr)
		return
	}
	defer json.destroy_value(menu_value, context.allocator)
	menu_sections := jarr(jobj(menu_value)["menu"])
	top_items := jarr(jobj(menu_sections[0])["items"])
	testing.expect_value(t, len(top_items), 3)
	ui_item := jobj(top_items[1])
	ui_children := jarr(ui_item["items"])
	testing.expect_value(t, len(ui_children), 2)
	frame_item := jobj(ui_children[0])
	testing.expect_value(t, jstr(frame_item["path"]), "/docs/guides/ui-frame")
	buttons_item := jobj(ui_children[1])
	testing.expect_value(t, jstr(buttons_item["path"]), "/docs/guides/ui/buttons")
	state_items := jarr(buttons_item["items"])
	testing.expect_value(t, len(state_items), 1)
	testing.expect_value(t, jstr(jobj(state_items[0])["path"]), "/docs/guides/ui/states")

	flat := flat_pages_of_part(cat, "docs", context.allocator)
	defer delete(flat, context.allocator)
	buttons_page, buttons_ok := find_page(cat, "ui/buttons")
	testing.expect(t, buttons_ok)
	buttons_index := -1
	for page, idx in flat {
		if page == buttons_page {
			buttons_index = idx
		}
	}
	testing.expect(t, buttons_index >= 0)
	page_text := render_page_json(cat, buttons_page, flat, buttons_index, context.allocator)
	defer delete(page_text, context.allocator)
	page_value, perr := json.parse_string(page_text, .JSON, true, context.allocator)
	if perr != nil {
		testing.expectf(t, false, "page JSON did not parse: %v", perr)
		return
	}
	defer json.destroy_value(page_value, context.allocator)
	page_obj := jobj(page_value)
	testing.expect_value(t, jstr(page_obj["path"]), "/docs/guides/ui/buttons")
	testing.expect_value(t, jstr(page_obj["title"]), "UI Buttons")
	testing.expect_value(t, jstr(jobj(page_obj["prev"])["title"]), "UI Frame")
	testing.expect_value(t, jstr(jobj(page_obj["next"])["title"]), "Button States")
	see_items := jarr(page_obj["see"])
	testing.expect_value(t, len(see_items), 1)
	testing.expect_value(t, jstr(jobj(see_items[0])["path"]), "/docs/guides/ui-frame")

	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	search_first := true
	json_write_part_search(&b, cat, "docs", nil, false, &search_first, context.allocator)
	strings.write_byte(&b, ']')
	search_text := strings.to_string(b)
	search_value, serr := json.parse_string(search_text, .JSON, true, context.allocator)
	if serr != nil {
		testing.expectf(t, false, "search JSON did not parse: %v", serr)
		return
	}
	defer json.destroy_value(search_value, context.allocator)
	found_child := false
	for entry_value in jarr(search_value) {
		entry := jobj(entry_value)
		if jstr(entry["k"]) == "page" && jstr(entry["t"]) == "UI Buttons" {
			found_child = strings.has_suffix(jstr(entry["p"]), "/docs/guides/ui/buttons")
		}
	}
	testing.expect(t, found_child)
}
